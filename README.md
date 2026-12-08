# Look Up — macOS-style popup dictionary for Omarchy

An [Omarchy](https://omarchy.org/) shell plugin (`ca.orospakr.lookup`) that brings macOS Force Touch / Look Up dictionary popups to Hyprland. Hold a stationary left-click on any word anywhere on screen — in terminals, browsers, PDFs, or native apps — and a theme-native definition card opens right beside your cursor.

![Look Up popup showing the definition, IPA phonetic, example quote, and clickable synonyms for "serendipity"](preview.png)

## Features

- **Long-click any word on screen (default on)** — hold a stationary left-click for 1 second to look up the word under the cursor. Normal clicks, double-clicks, and text-selection or scrollbar drags are unaffected: any movement beyond 8 px cancels the hold automatically, with zero subprocesses spawned for ordinary clicks on Hyprland Lua.
- **Self-contained trigger lifecycle** — registers its non-consuming Hyprland mouse bindings dynamically on startup, re-registers automatically after `configreloaded`, and unbinds cleanly on disable or shell unload. No manual `bindings.lua` edits or systemd units required.
- **Works on dark and light UIs, fractional scaling, and multi-monitor setups** — captures a tight `360×64` logical strip with `grim`, converts to grayscale, auto-inverts dark backgrounds, upscales 2× with Lanczos via Pillow, and runs Tesseract TSV bounding-box OCR to pick the exact word under the cursor.
- **Fast dictionary lookup with offline cache & stem fallback** — queries the [Free Dictionary API](https://dictionaryapi.dev/) over HTTPS, caches normalized entries locally in `~/.cache/omarchy-lookup/`, and falls back to common English morphological stems (`-s`, `-es`, `-ed`, `-ing`, `-ly`, `-ies → -y`) when an inflected form misses.
- **Native Omarchy overlay** — built on `OverlayWindow`, `BorderSurface`, `Commons.Color`, `Style`, and `Commons.Translations`. Anchors below the cursor, flips above near the bottom edge, and clamps inside monitor bounds. Includes copy (`Ctrl+C`), audio pronunciation when available, scrollable meanings, clickable synonym navigation with Back (`Backspace`), and instant dismiss (`Esc` or click outside).
- **Opt-in extra triggers** — optionally enable three-finger tap (`mouse:274`, off by default so middle-click tab actions are never hijacked) or a custom keyboard shortcut in `shell.json`.

## Installation

```bash
omarchy plugin add https://github.com/orospakr/omarchy-lookup --enable
```

Or install manually by cloning into `~/.config/omarchy/plugins/ca.orospakr.lookup` and enabling:

```bash
omarchy-shell shell rescanPlugins
omarchy plugin enable ca.orospakr.lookup
```

### Runtime Dependencies

Most are preinstalled on Omarchy:

- `grim` — Wayland region capture
- `tesseract` + `tesseract-data-eng` — word bounding-box OCR
- `python3` + `python-pillow` (optional, graceful fallback without Pillow)
- `wl-copy` — copying word + top definition
- `mpv` — optional audio pronunciation playback

## Configuration

Customize settings under the `ca.orospakr.lookup` entry in `~/.config/omarchy/shell.json` (changes hot-reload live):

```json
{
  "plugins": [
    {
      "id": "ca.orospakr.lookup",
      "longClick": true,
      "holdDurationMs": 1000,
      "dragTolerancePx": 8,
      "threeFingerTap": false,
      "hotkey": "",
      "ocrLang": "eng"
    }
  ]
}
```

| Key | Default | Description |
| --- | --- | --- |
| `longClick` | `true` | Enable stationary left-click hold (`mouse:272`) trigger |
| `holdDurationMs` | `1000` | Stationary hold duration in milliseconds (`150`–`5000`) |
| `dragTolerancePx` | `8` | Maximum cursor drift in logical px before cancelling hold (`0`–`100`) |
| `threeFingerTap` | `false` | Opt-in `mouse:274` (middle click / 3-finger tap) instant trigger |
| `hotkey` | `""` | Optional keyboard shortcut, e.g. `"SUPER + CTRL + D"` |
| `ocrLang` | `"eng"` | Tesseract language code (e.g. `"eng"`, `"eng+fra"`) |

## IPC Commands

```bash
# Trigger screen lookup at current cursor position
omarchy-shell ca.orospakr.lookup trigger

# Look up a specific word directly
omarchy-shell ca.orospakr.lookup lookupWord serendipity

# Inspect active settings and Hyprland bind mode
omarchy-shell ca.orospakr.lookup status

# Dismiss the overlay
omarchy-shell ca.orospakr.lookup close
```

## Development & Tests

```bash
omarchy plugin validate ~/.config/omarchy/plugins/ca.orospakr.lookup
python3 -m unittest discover -s tests -v
node tests/test_lookup_model.mjs
```

## License

MIT — see [LICENSE](LICENSE).
