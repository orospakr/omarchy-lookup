#!/usr/bin/env python3
"""Screen-word OCR and dictionary lookup backend for Omarchy Look Up."""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable

try:
    from PIL import Image, ImageOps, ImageStat

    HAS_PIL = True
except ImportError:
    HAS_PIL = False

API_HOST = "api.dictionaryapi.dev"
API_BASE = f"https://{API_HOST}/api/v2/entries/en/"
USER_AGENT = "omarchy-lookup/0.1.0"
HTTP_TIMEOUT_S = 3.0
MAX_RESPONSE_BYTES = 512 * 1024
CACHE_TTL_S = 30 * 24 * 60 * 60
GRIM_TIMEOUT_S = 3.0
TESSERACT_TIMEOUT_S = 5.0
HYPRCTL_TIMEOUT_S = 2.0

STRIP_W_LOGICAL = 360
STRIP_H_LOGICAL = 64
UPSCALE_FACTOR = 2
CROP_PADDING_PX = 12
HIT_TOLERANCE_LOGICAL_PX = 12.0

MAX_WORD_LEN = 64
MAX_MEANINGS = 8
MAX_DEFINITIONS_PER_MEANING = 6
MAX_SYNONYMS_PER_MEANING = 8
MAX_NETWORK_STEM_ATTEMPTS = 3

VALID_LANG_RE = re.compile(r"^[A-Za-z0-9_+.-]{1,32}$")
CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]+")
WHITESPACE_RE = re.compile(r"\s+")
EDGE_PUNCT_RE = re.compile(r"^[^A-Za-zÀ-ÖØ-öø-ÿ]+|[^A-Za-zÀ-ÖØ-öø-ÿ]+$")
HAS_LETTER_RE = re.compile(r"[A-Za-zÀ-ÖØ-öø-ÿ]")


class LookupError(Exception):
    """Structured operational failure."""


def sanitize_text(value: Any, max_len: int = 400) -> str:
    if value is None:
        return ""
    text = CONTROL_CHARS_RE.sub(" ", str(value))
    text = WHITESPACE_RE.sub(" ", text).strip()
    if len(text) > max_len:
        text = text[: max_len - 1].rstrip() + "…"
    return text


def sanitize_https_url(value: Any, max_len: int = 300) -> str:
    if not isinstance(value, str):
        return ""
    raw = CONTROL_CHARS_RE.sub("", value).strip()
    if not raw or len(raw) > max_len:
        return ""
    if raw.startswith("//"):
        raw = "https:" + raw
    parsed = urllib.parse.urlsplit(raw)
    if parsed.scheme != "https" or not parsed.netloc:
        return ""
    if any(ch.isspace() for ch in raw):
        return ""
    return raw


def validate_ocr_lang(lang: str) -> str:
    candidate = (lang or "eng").strip()
    if VALID_LANG_RE.fullmatch(candidate):
        return candidate
    return "eng"


def parse_cursorpos(raw: str) -> tuple[float, float]:
    parts = [p.strip() for p in (raw or "").strip().split(",")]
    if len(parts) != 2:
        raise LookupError(f"Unexpected hyprctl cursorpos output: {raw!r}")
    try:
        return float(parts[0]), float(parts[1])
    except ValueError as exc:
        raise LookupError(f"Invalid cursor coordinates: {raw!r}") from exc


def monitor_logical_rect(mon: dict[str, Any]) -> dict[str, Any]:
    scale = float(mon.get("scale") or 1.0)
    if not math.isfinite(scale) or scale <= 0:
        scale = 1.0
    phys_w = float(mon.get("width") or 0)
    phys_h = float(mon.get("height") or 0)
    transform = int(mon.get("transform") or 0) % 8
    if transform in (1, 3, 5, 7):
        phys_w, phys_h = phys_h, phys_w
    logical_w = max(1, int(round(phys_w / scale))) if phys_w > 0 else 1920
    logical_h = max(1, int(round(phys_h / scale))) if phys_h > 0 else 1080
    return {
        "name": str(mon.get("name") or ""),
        "x": int(round(float(mon.get("x") or 0))),
        "y": int(round(float(mon.get("y") or 0))),
        "width": logical_w,
        "height": logical_h,
        "scale": scale,
        "focused": bool(mon.get("focused")),
    }


def find_monitor_for_point(
    monitors: list[dict[str, Any]], cx: float, cy: float
) -> dict[str, Any] | None:
    rects = [monitor_logical_rect(m) for m in monitors if isinstance(m, dict)]
    if not rects:
        return None
    for rect in rects:
        if (
            rect["x"] <= cx < rect["x"] + rect["width"]
            and rect["y"] <= cy < rect["y"] + rect["height"]
        ):
            return rect
    for rect in rects:
        if rect["focused"]:
            return rect
    return rects[0]


def compute_capture_geometry(
    cx: float,
    cy: float,
    monitor: dict[str, Any] | None,
    strip_w: int = STRIP_W_LOGICAL,
    strip_h: int = STRIP_H_LOGICAL,
) -> dict[str, Any]:
    half_w = strip_w / 2.0
    half_h = strip_h / 2.0
    x1 = int(math.floor(cx - half_w))
    y1 = int(math.floor(cy - half_h))
    x2 = int(math.ceil(cx + half_w))
    y2 = int(math.ceil(cy + half_h))

    if monitor is not None:
        mx = int(monitor["x"])
        my = int(monitor["y"])
        mw = max(1, int(monitor["width"]))
        mh = max(1, int(monitor["height"]))
        mx2 = mx + mw
        my2 = my + mh

        x1 = max(mx, min(x1, mx2 - 1))
        y1 = max(my, min(y1, my2 - 1))
        x2 = max(x1 + 1, min(x2, mx2))
        y2 = max(y1 + 1, min(y2, my2))

        # Keep a minimum readable strip near monitor corners when space exists.
        min_w = min(32, mw)
        min_h = min(24, mh)
        if x2 - x1 < min_w:
            if x1 == mx:
                x2 = min(mx2, mx + min_w)
            else:
                x1 = max(mx, mx2 - min_w)
        if y2 - y1 < min_h:
            if y1 == my:
                y2 = min(my2, my + min_h)
            else:
                y1 = max(my, my2 - min_h)

    width = max(1, x2 - x1)
    height = max(1, y2 - y1)
    return {
        "x": x1,
        "y": y1,
        "width": width,
        "height": height,
        "grim_geometry": f"{x1},{y1} {width}x{height}",
    }


def query_hyprland_cursor() -> tuple[float, float]:
    try:
        proc = subprocess.run(
            ["hyprctl", "cursorpos"],
            capture_output=True,
            text=True,
            timeout=HYPRCTL_TIMEOUT_S,
            check=True,
        )
    except (subprocess.SubprocessError, OSError) as exc:
        raise LookupError(f"Failed to query cursor position: {exc}") from exc
    return parse_cursorpos(proc.stdout)


def query_hyprland_monitors() -> list[dict[str, Any]]:
    try:
        proc = subprocess.run(
            ["hyprctl", "monitors", "-j"],
            capture_output=True,
            text=True,
            timeout=HYPRCTL_TIMEOUT_S,
            check=True,
        )
        parsed = json.loads(proc.stdout or "[]")
        return parsed if isinstance(parsed, list) else []
    except (subprocess.SubprocessError, OSError, json.JSONDecodeError):
        return []


def capture_strip(grim_geometry: str) -> bytes:
    try:
        proc = subprocess.run(
            ["grim", "-g", grim_geometry, "-t", "ppm", "-"],
            capture_output=True,
            timeout=GRIM_TIMEOUT_S,
            check=True,
        )
    except subprocess.TimeoutExpired as exc:
        raise LookupError("Screen capture timed out (display may be asleep or locked)") from exc
    except (subprocess.SubprocessError, OSError) as exc:
        raise LookupError(f"Screen capture failed: {exc}") from exc
    if not proc.stdout:
        raise LookupError("Screen capture returned empty image")
    return proc.stdout


def parse_ppm_dimensions(ppm_bytes: bytes) -> tuple[int, int]:
    """Read width and height from a binary P5/P6 PPM header without Pillow."""
    tokens: list[bytes] = []
    idx = 0
    length = len(ppm_bytes)
    while len(tokens) < 4 and idx < length:
        byte = ppm_bytes[idx : idx + 1]
        if byte in b" \t\r\n":
            idx += 1
            continue
        if byte == b"#":
            newline = ppm_bytes.find(b"\n", idx)
            if newline == -1:
                break
            idx = newline + 1
            continue
        start = idx
        while idx < length and ppm_bytes[idx : idx + 1] not in b" \t\r\n#":
            idx += 1
        tokens.append(ppm_bytes[start:idx])
    if len(tokens) < 3:
        raise LookupError("Malformed PPM header")
    return int(tokens[1]), int(tokens[2])


def preprocess_image(image_bytes: bytes) -> tuple[bytes, dict[str, Any]]:
    """Grayscale, auto-invert dark backgrounds, 2x Lanczos upscale, and pad."""
    if not HAS_PIL:
        w, h = parse_ppm_dimensions(image_bytes)
        return image_bytes, {
            "orig_width": w,
            "orig_height": h,
            "up_width": w,
            "up_height": h,
            "pad": 0,
            "inverted": False,
            "used_pil": False,
        }

    with Image.open(io.BytesIO(image_bytes)) as img:
        orig_w, orig_h = img.size
        gray = img.convert("L")

    mean_luma = ImageStat.Stat(gray).mean[0]
    inverted = mean_luma < 128.0
    if inverted:
        gray = ImageOps.invert(gray)

    resample = getattr(Image, "Resampling", Image).LANCZOS
    up_w = max(1, orig_w * UPSCALE_FACTOR)
    up_h = max(1, orig_h * UPSCALE_FACTOR)
    upscaled = gray.resize((up_w, up_h), resample)

    pad = CROP_PADDING_PX
    padded = ImageOps.expand(upscaled, border=pad, fill=255)

    out = io.BytesIO()
    padded.save(out, format="PNG")
    return out.getvalue(), {
        "orig_width": orig_w,
        "orig_height": orig_h,
        "up_width": up_w,
        "up_height": up_h,
        "pad": pad,
        "inverted": inverted,
        "mean_luma": round(mean_luma, 1),
        "used_pil": True,
    }


def run_tesseract_tsv(image_bytes: bytes, ocr_lang: str) -> str:
    lang = validate_ocr_lang(ocr_lang)
    try:
        proc = subprocess.run(
            ["tesseract", "stdin", "stdout", "--oem", "1", "--psm", "6", "-l", lang, "tsv"],
            input=image_bytes,
            capture_output=True,
            timeout=TESSERACT_TIMEOUT_S,
            check=True,
        )
    except subprocess.TimeoutExpired as exc:
        raise LookupError("OCR timed out") from exc
    except (subprocess.SubprocessError, OSError) as exc:
        raise LookupError(f"OCR failed: {exc}") from exc
    return proc.stdout.decode("utf-8", errors="replace")


def clean_word(raw: str) -> str:
    if not raw:
        return ""
    text = CONTROL_CHARS_RE.sub("", str(raw)).strip()
    text = text.replace("’", "'").replace("‘", "'").replace("‐", "-").replace("–", "-")
    text = EDGE_PUNCT_RE.sub("", text)
    if text.lower().endswith("'s") and len(text) > 2:
        text = text[:-2]
    text = EDGE_PUNCT_RE.sub("", text)
    if not text or not HAS_LETTER_RE.search(text):
        return ""
    if len(text) > MAX_WORD_LEN:
        text = text[:MAX_WORD_LEN]
    return text


def parse_tsv_words(tsv_text: str) -> list[dict[str, Any]]:
    words: list[dict[str, Any]] = []
    lines = (tsv_text or "").splitlines()
    if not lines:
        return words
    for line in lines[1:]:
        cols = line.split("\t")
        if len(cols) < 12:
            continue
        try:
            level = int(cols[0])
            left = int(cols[6])
            top = int(cols[7])
            width = int(cols[8])
            height = int(cols[9])
            conf = float(cols[10])
        except ValueError:
            continue
        if level != 5 or width <= 0 or height <= 0 or conf < 0:
            continue
        raw_text = cols[11].strip()
        if not raw_text:
            continue
        cleaned = clean_word(raw_text)
        if not cleaned:
            continue
        words.append(
            {
                "raw": raw_text,
                "word": cleaned,
                "left": left,
                "top": top,
                "width": width,
                "height": height,
                "conf": conf,
            }
        )
    return words


def point_to_box_distance(
    px: float, py: float, left: float, top: float, width: float, height: float
) -> float:
    dx = max(left - px, 0.0, px - (left + width))
    dy = max(top - py, 0.0, py - (top + height))
    return math.hypot(dx, dy)


def select_word_at_point(
    words: list[dict[str, Any]],
    rel_x: float,
    rel_y: float,
    tolerance_px: float,
) -> dict[str, Any] | None:
    if not words:
        return None

    containing: list[tuple[float, float, float, dict[str, Any]]] = []
    nearby: list[tuple[float, float, dict[str, Any]]] = []

    for item in words:
        left = float(item["left"])
        top = float(item["top"])
        width = float(item["width"])
        height = float(item["height"])
        dist = point_to_box_distance(rel_x, rel_y, left, top, width, height)
        center_dist = math.hypot(rel_x - (left + width / 2.0), rel_y - (top + height / 2.0))
        if dist == 0.0:
            containing.append((center_dist, width * height, -float(item.get("conf", 0.0)), item))
        elif dist <= tolerance_px:
            nearby.append((dist, center_dist, item))

    if containing:
        containing.sort(key=lambda entry: (entry[0], entry[1], entry[2]))
        return containing[0][3]
    if nearby:
        nearby.sort(key=lambda entry: (entry[0], entry[1]))
        return nearby[0][2]
    return None


def map_cursor_to_ocr_space(
    cx: float,
    cy: float,
    geom: dict[str, Any],
    prep_meta: dict[str, Any],
) -> tuple[float, float, float]:
    scale_x = prep_meta["up_width"] / max(1.0, float(geom["width"]))
    scale_y = prep_meta["up_height"] / max(1.0, float(geom["height"]))
    pad = float(prep_meta.get("pad", 0))
    rel_x = (cx - float(geom["x"])) * scale_x + pad
    rel_y = (cy - float(geom["y"])) * scale_y + pad
    tolerance_px = HIT_TOLERANCE_LOGICAL_PX * ((scale_x + scale_y) / 2.0)
    return rel_x, rel_y, tolerance_px


def candidate_stems(word: str) -> list[str]:
    """Generate ordered morphological fallbacks for an English word."""
    base = clean_word(word).lower()
    if not base:
        return []
    candidates: list[str] = []

    def add(candidate: str) -> None:
        c = candidate.strip("-'")
        if len(c) >= 2 and c != base and c not in candidates:
            candidates.append(c)

    if base.endswith("ies") and len(base) > 4:
        add(base[:-3] + "y")
    if base.endswith("ied") and len(base) > 4:
        add(base[:-3] + "y")
    if base.endswith("ily") and len(base) > 4:
        add(base[:-3] + "y")

    if base.endswith("es") and len(base) > 3:
        add(base[:-2])
        add(base[:-1])
    if base.endswith("s") and len(base) > 3 and not base.endswith(("ss", "us", "is")):
        add(base[:-1])

    if base.endswith("ed") and len(base) > 4:
        stem = base[:-2]
        if len(stem) >= 3 and stem[-1] == stem[-2] and stem[-1].isalpha():
            add(stem[:-1])
        add(stem)
        add(base[:-1])

    if base.endswith("ing") and len(base) > 5:
        stem = base[:-3]
        if len(stem) >= 3 and stem[-1] == stem[-2] and stem[-1].isalpha():
            add(stem[:-1])
        add(stem)
        add(stem + "e")

    if base.endswith("ly") and len(base) > 4:
        stem = base[:-2]
        add(stem)
        if stem.endswith(("b", "c", "d", "f", "g", "k", "p", "t", "z")):
            add(stem + "e")

    if "-" in base:
        parts = [p for p in base.split("-") if len(p) >= 2]
        for part in reversed(parts):
            add(part)

    return candidates


def default_cache_dir() -> Path:
    xdg = os.environ.get("XDG_CACHE_HOME", "").strip()
    base = Path(xdg) if xdg else (Path.home() / ".cache")
    return base / "omarchy-lookup"


def cache_path_for(cache_dir: Path, word: str) -> Path:
    digest = hashlib.sha256(word.lower().encode("utf-8")).hexdigest()[:24]
    return cache_dir / f"{digest}.json"


def read_cache(cache_dir: Path, word: str) -> tuple[dict[str, Any] | None, bool]:
    """Return (entry, is_fresh). Stale entries are kept as offline fallback."""
    path = cache_path_for(cache_dir, word)
    if not path.is_file() or path.is_symlink():
        return None, False
    try:
        raw = path.read_bytes()
        if len(raw) > MAX_RESPONSE_BYTES:
            return None, False
        payload = json.loads(raw.decode("utf-8"))
        if not isinstance(payload, dict) or payload.get("word") is None:
            return None, False
        saved_at = float(payload.get("_cachedAt") or 0)
        is_fresh = (time.time() - saved_at) < CACHE_TTL_S
        entry = {k: v for k, v in payload.items() if not k.startswith("_")}
        return entry, is_fresh
    except (OSError, ValueError, TypeError):
        return None, False


def write_cache(cache_dir: Path, word: str, entry: dict[str, Any]) -> None:
    try:
        cache_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(cache_dir, 0o700)
        target = cache_path_for(cache_dir, word)
        payload = dict(entry)
        payload["_cachedAt"] = int(time.time())
        serialized = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        fd, tmp_name = tempfile.mkstemp(prefix=".lookup-", suffix=".tmp", dir=str(cache_dir))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "wb") as handle:
                handle.write(serialized)
            os.replace(tmp_name, target)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    except OSError:
        # Caching is best-effort; never fail a live lookup because of cache I/O.
        pass


def normalize_api_entries(entries: Any, fallback_word: str) -> dict[str, Any] | None:
    if not isinstance(entries, list) or not entries:
        return None

    word = ""
    phonetic = ""
    audio_url = ""
    source_url = ""
    meanings_by_pos: dict[str, dict[str, Any]] = {}
    pos_order: list[str] = []

    for entry in entries[:4]:
        if not isinstance(entry, dict):
            continue
        if not word:
            word = sanitize_text(entry.get("word"), MAX_WORD_LEN)
        if not phonetic:
            phonetic = sanitize_text(entry.get("phonetic"), 80)

        phonetics = entry.get("phonetics")
        if isinstance(phonetics, list):
            for ph in phonetics[:8]:
                if not isinstance(ph, dict):
                    continue
                if not phonetic:
                    phonetic = sanitize_text(ph.get("text"), 80)
                cand_audio = sanitize_https_url(ph.get("audio"))
                if cand_audio:
                    if not audio_url or ("-us." in cand_audio and "-us." not in audio_url):
                        audio_url = cand_audio

        if not source_url:
            sources = entry.get("sourceUrls")
            if isinstance(sources, list) and sources:
                source_url = sanitize_https_url(sources[0])

        raw_meanings = entry.get("meanings")
        if not isinstance(raw_meanings, list):
            continue
        for meaning in raw_meanings[:MAX_MEANINGS]:
            if not isinstance(meaning, dict):
                continue
            pos = sanitize_text(meaning.get("partOfSpeech"), 40).lower() or "definition"
            if pos not in meanings_by_pos:
                if len(pos_order) >= MAX_MEANINGS:
                    continue
                pos_order.append(pos)
                meanings_by_pos[pos] = {
                    "partOfSpeech": pos,
                    "definitions": [],
                    "synonyms": [],
                }
            bucket = meanings_by_pos[pos]

            raw_defs = meaning.get("definitions")
            if isinstance(raw_defs, list):
                for item in raw_defs:
                    if len(bucket["definitions"]) >= MAX_DEFINITIONS_PER_MEANING:
                        break
                    if not isinstance(item, dict):
                        continue
                    defn = sanitize_text(item.get("definition"), 500)
                    if not defn:
                        continue
                    example = sanitize_text(item.get("example"), 300)
                    bucket["definitions"].append({"definition": defn, "example": example})
                    # Also harvest definition-level synonyms if meaning-level is sparse.
                    for syn in (item.get("synonyms") or []):
                        if len(bucket["synonyms"]) >= MAX_SYNONYMS_PER_MEANING:
                            break
                        s_clean = sanitize_text(syn, 48)
                        if s_clean and s_clean.lower() not in {x.lower() for x in bucket["synonyms"]}:
                            bucket["synonyms"].append(s_clean)

            for syn in (meaning.get("synonyms") or []):
                if len(bucket["synonyms"]) >= MAX_SYNONYMS_PER_MEANING:
                    break
                s_clean = sanitize_text(syn, 48)
                if s_clean and s_clean.lower() not in {x.lower() for x in bucket["synonyms"]}:
                    bucket["synonyms"].append(s_clean)

    meanings = [meanings_by_pos[pos] for pos in pos_order if meanings_by_pos[pos]["definitions"]]
    if not meanings:
        return None

    return {
        "word": word or sanitize_text(fallback_word, MAX_WORD_LEN),
        "phonetic": phonetic,
        "audioUrl": audio_url,
        "meanings": meanings,
        "sourceUrl": source_url,
    }


def fetch_dictionary_api(word: str) -> tuple[str, dict[str, Any] | None, str]:
    """Fetch word from Free Dictionary API. Returns (status, entry, error_msg)."""
    encoded = urllib.parse.quote(word.lower(), safe="")
    url = API_BASE + encoded
    parsed_url = urllib.parse.urlsplit(url)
    if parsed_url.scheme != "https" or parsed_url.netloc != API_HOST:
        return "error", None, "Blocked unexpected dictionary endpoint"

    req = urllib.request.Request(
        url,
        headers={
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        },
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT_S) as resp:
            body = resp.read(MAX_RESPONSE_BYTES + 1)
            if len(body) > MAX_RESPONSE_BYTES:
                return "error", None, "Dictionary response exceeded size limit"
            data = json.loads(body.decode("utf-8"))
            entry = normalize_api_entries(data, word)
            if entry is None:
                return "not_found", None, ""
            return "ok", entry, ""
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return "not_found", None, ""
        return "error", None, f"Dictionary API returned HTTP {exc.code}"
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        return "network_error", None, f"Could not reach dictionary API: {exc}"
    except json.JSONDecodeError:
        return "error", None, "Dictionary API returned malformed JSON"


def lookup_dictionary(
    word: str,
    cache_dir: Path | None = None,
    allow_network: bool = True,
    fetcher: Callable[[str], tuple[str, dict[str, Any] | None, str]] = fetch_dictionary_api,
) -> dict[str, Any]:
    cleaned = clean_word(word)
    if not cleaned:
        return {"status": "no_word", "word": "", "queriedWord": "", "matchedWord": ""}

    cdir = cache_dir if cache_dir is not None else default_cache_dir()
    candidates = [cleaned.lower()] + candidate_stems(cleaned)

    # 1. Check fresh local cache for exact word first.
    cached_exact, fresh_exact = read_cache(cdir, candidates[0])
    if cached_exact is not None and fresh_exact:
        return _build_ok_result(cached_exact, cleaned, cached_exact["word"], cached=True)

    # 2. If offline mode, check any cached candidate (even stale).
    if not allow_network:
        for cand in candidates:
            cached_entry, _ = read_cache(cdir, cand)
            if cached_entry is not None:
                return _build_ok_result(cached_entry, cleaned, cached_entry["word"], cached=True)
        return {
            "status": "not_found",
            "word": cleaned,
            "queriedWord": cleaned,
            "matchedWord": "",
            "cached": False,
        }

    # 3. Try network for exact word, then cache/network for morphological stems.
    last_error = ""
    network_attempts = 0
    for idx, cand in enumerate(candidates):
        if idx > 0:
            cached_stem, fresh_stem = read_cache(cdir, cand)
            if cached_stem is not None and fresh_stem:
                return _build_ok_result(cached_stem, cleaned, cached_stem["word"], cached=True)

        if network_attempts >= MAX_NETWORK_STEM_ATTEMPTS:
            break
        network_attempts += 1
        status, entry, err = fetcher(cand)
        if status == "ok" and entry is not None:
            write_cache(cdir, cand, entry)
            return _build_ok_result(entry, cleaned, entry["word"], cached=False)
        if status == "network_error":
            last_error = err
            # Offline fallback: return stale cache if we have one for any candidate.
            for fallback_cand in candidates:
                stale_entry, _ = read_cache(cdir, fallback_cand)
                if stale_entry is not None:
                    return _build_ok_result(stale_entry, cleaned, stale_entry["word"], cached=True)
            break
        if status == "error":
            last_error = err
            break

    if last_error:
        return {
            "status": "error",
            "word": cleaned,
            "queriedWord": cleaned,
            "matchedWord": "",
            "error": last_error,
            "cached": False,
        }

    return {
        "status": "not_found",
        "word": cleaned,
        "queriedWord": cleaned,
        "matchedWord": "",
        "cached": False,
    }


def _build_ok_result(
    entry: dict[str, Any], queried_word: str, matched_word: str, cached: bool
) -> dict[str, Any]:
    return {
        "status": "ok",
        "word": entry.get("word") or matched_word or queried_word,
        "queriedWord": queried_word,
        "matchedWord": matched_word or entry.get("word") or queried_word,
        "phonetic": entry.get("phonetic") or "",
        "audioUrl": entry.get("audioUrl") or "",
        "meanings": entry.get("meanings") or [],
        "sourceUrl": entry.get("sourceUrl") or "",
        "cached": cached,
        "error": "",
    }


def extract_word_from_image(
    image_bytes: bytes,
    cx: float,
    cy: float,
    geom: dict[str, Any],
    ocr_lang: str = "eng",
) -> tuple[str, dict[str, Any]]:
    processed_bytes, prep_meta = preprocess_image(image_bytes)
    tsv_text = run_tesseract_tsv(processed_bytes, ocr_lang)
    words = parse_tsv_words(tsv_text)
    rel_x, rel_y, tolerance_px = map_cursor_to_ocr_space(cx, cy, geom, prep_meta)
    selected = select_word_at_point(words, rel_x, rel_y, tolerance_px)
    meta = {
        "ocrWordCount": len(words),
        "inverted": prep_meta.get("inverted", False),
        "usedPil": prep_meta.get("used_pil", False),
    }
    if selected is None:
        return "", meta
    return selected["word"], meta


def run_screen_lookup(
    x: float | None,
    y: float | None,
    ocr_lang: str,
    cache_dir: Path,
    allow_network: bool,
) -> dict[str, Any]:
    if x is not None and y is not None:
        cx, cy = float(x), float(y)
    else:
        cx, cy = query_hyprland_cursor()

    monitors = query_hyprland_monitors()
    monitor = find_monitor_for_point(monitors, cx, cy)
    geom = compute_capture_geometry(cx, cy, monitor)
    ppm_bytes = capture_strip(geom["grim_geometry"])
    word, ocr_meta = extract_word_from_image(ppm_bytes, cx, cy, geom, ocr_lang=ocr_lang)

    base_meta: dict[str, Any] = {
        "cursor": {"x": round(cx), "y": round(cy)},
        "monitor": monitor,
        "ocr": ocr_meta,
    }
    if not word:
        return {
            "status": "no_word",
            "word": "",
            "queriedWord": "",
            "matchedWord": "",
            "error": "",
            "cached": False,
            **base_meta,
        }

    result = lookup_dictionary(word, cache_dir=cache_dir, allow_network=allow_network)
    result.update(base_meta)
    return result


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Omarchy Look Up OCR & dictionary backend")
    parser.add_argument("--x", type=float, default=None, help="Cursor logical X coordinate")
    parser.add_argument("--y", type=float, default=None, help="Cursor logical Y coordinate")
    parser.add_argument("--lang", type=str, default="eng", help="Tesseract OCR language")
    parser.add_argument("--word", type=str, default=None, help="Look up a word directly (skip OCR)")
    parser.add_argument("--cache-dir", type=str, default=None, help="Override local JSON cache dir")
    parser.add_argument("--no-network", action="store_true", help="Use local cache only")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    cache_dir = Path(args.cache_dir) if args.cache_dir else default_cache_dir()

    try:
        if args.word is not None:
            result = lookup_dictionary(
                args.word,
                cache_dir=cache_dir,
                allow_network=not args.no_network,
            )
            if args.x is not None and args.y is not None:
                result["cursor"] = {"x": round(args.x), "y": round(args.y)}
                monitors = query_hyprland_monitors()
                result["monitor"] = find_monitor_for_point(monitors, args.x, args.y)
        else:
            result = run_screen_lookup(
                x=args.x,
                y=args.y,
                ocr_lang=args.lang,
                cache_dir=cache_dir,
                allow_network=not args.no_network,
            )
    except LookupError as exc:
        result = {
            "status": "error",
            "word": "",
            "queriedWord": "",
            "matchedWord": "",
            "error": sanitize_text(str(exc), 240),
            "cached": False,
        }
        if args.x is not None and args.y is not None:
            result["cursor"] = {"x": round(args.x), "y": round(args.y)}
    except Exception as exc:  # pragma: no cover - defensive catch-all
        result = {
            "status": "error",
            "word": "",
            "queriedWord": "",
            "matchedWord": "",
            "error": sanitize_text(f"Unexpected error: {exc}", 240),
            "cached": False,
        }

    sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
