// Pure helpers for Omarchy Look Up (ca.orospakr.lookup).
// Shared by Service.qml, LookupOverlay.qml, LookupCard.qml, and unit tests.

var PLUGIN_ID = "ca.orospakr.lookup"

var DEFAULT_SETTINGS = {
  longClick: true,
  holdDurationMs: 1000,
  dragTolerancePx: 8,
  threeFingerTap: false,
  hotkey: "",
  ocrLang: "eng"
}

var VALID_STATUSES = {
  loading: true,
  ok: true,
  not_found: true,
  no_word: true,
  error: true
}

var MAX_WORD_LEN = 64
var MAX_MEANINGS = 8
var MAX_DEFINITIONS = 6
var MAX_SYNONYMS = 8

function clampInt(value, min, max, fallback) {
  var n = Number(value)
  if (!isFinite(n)) return fallback
  n = Math.round(n)
  if (n < min) return min
  if (n > max) return max
  return n
}

function sanitizePlainText(value, maxLen) {
  if (value === undefined || value === null) return ""
  var limit = maxLen > 0 ? maxLen : 400
  var s = String(value)
    .replace(/[\x00-\x1f\x7f]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
  if (s.length > limit) {
    s = s.slice(0, Math.max(1, limit - 1)).replace(/\s+$/, "") + "…"
  }
  return s
}

// Neutralizes markup-shaped characters before passing dynamic text to any
// shared component whose Text.textFormat the plugin does not control.
function neutralizeMarkup(value, maxLen) {
  var s = sanitizePlainText(value, maxLen)
  if (!s) return ""
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "\u2039")
    .replace(/>/g, "\u203a")
}

function sanitizeHttpsUrl(value, maxLen) {
  if (typeof value !== "string") return ""
  var limit = maxLen > 0 ? maxLen : 300
  var s = value.replace(/[\x00-\x1f\x7f]+/g, "").trim()
  if (!s || s.length > limit) return ""
  if (s.indexOf("//") === 0) s = "https:" + s
  if (!/^https:\/\/[A-Za-z0-9.-]+(?::\d+)?(?:\/[^\s"'<>]*)?$/.test(s)) return ""
  return s
}

function validateOcrLang(value) {
  var s = typeof value === "string" ? value.trim() : ""
  if (/^[A-Za-z0-9_+.-]{1,32}$/.test(s)) return s
  return DEFAULT_SETTINGS.ocrLang
}

function normalizeHotkey(raw) {
  if (typeof raw !== "string") return { lua: "", legacy: "" }
  var trimmed = raw.trim()
  if (!trimmed || trimmed.length > 80) return { lua: "", legacy: "" }

  var mods = []
  var key = ""

  if (trimmed.indexOf(",") !== -1) {
    var commaParts = trimmed.split(",")
    if (commaParts.length !== 2) return { lua: "", legacy: "" }
    var modRaw = commaParts[0].trim()
    key = commaParts[1].trim()
    if (modRaw) {
      mods = modRaw.split(/[\s+]+/).filter(function(p) { return p.length > 0 })
    }
  } else {
    var tokens = trimmed.split(/\s*\+\s*/).filter(function(p) { return p.length > 0 })
    if (tokens.length === 0) return { lua: "", legacy: "" }
    key = tokens[tokens.length - 1].trim()
    mods = tokens.slice(0, -1)
  }

  var tokenRe = /^[A-Za-z0-9_:-]{1,32}$/
  if (!key || !tokenRe.test(key)) return { lua: "", legacy: "" }
  for (var i = 0; i < mods.length; i++) {
    if (!tokenRe.test(mods[i])) return { lua: "", legacy: "" }
  }

  var luaKey = mods.length > 0 ? mods.join(" + ") + " + " + key : key
  var legacyKey = mods.join(" ") + ", " + key
  return { lua: luaKey, legacy: legacyKey }
}

function parsePluginSettings(rawJson, pluginId) {
  var id = String(pluginId || PLUGIN_ID)
  var out = {
    longClick: DEFAULT_SETTINGS.longClick,
    holdDurationMs: DEFAULT_SETTINGS.holdDurationMs,
    dragTolerancePx: DEFAULT_SETTINGS.dragTolerancePx,
    threeFingerTap: DEFAULT_SETTINGS.threeFingerTap,
    hotkey: DEFAULT_SETTINGS.hotkey,
    ocrLang: DEFAULT_SETTINGS.ocrLang
  }
  if (!rawJson || typeof rawJson !== "string") return out

  var parsed
  try {
    parsed = JSON.parse(rawJson)
  } catch (e) {
    return out
  }
  if (!parsed || typeof parsed !== "object" || !Array.isArray(parsed.plugins)) {
    return out
  }

  var entry = null
  for (var i = 0; i < parsed.plugins.length; i++) {
    var item = parsed.plugins[i]
    if (item && typeof item === "object" && String(item.id || "") === id) {
      entry = item
      break
    }
  }
  if (!entry) return out

  if (typeof entry.longClick === "boolean") out.longClick = entry.longClick
  out.holdDurationMs = clampInt(entry.holdDurationMs, 150, 5000, DEFAULT_SETTINGS.holdDurationMs)
  out.dragTolerancePx = clampInt(entry.dragTolerancePx, 0, 100, DEFAULT_SETTINGS.dragTolerancePx)
  if (typeof entry.threeFingerTap === "boolean") out.threeFingerTap = entry.threeFingerTap
  out.hotkey = normalizeHotkey(entry.hotkey).lua
  out.ocrLang = validateOcrLang(entry.ocrLang)
  return out
}

function urlToLocalPath(url) {
  var s = String(url || "")
  if (s.indexOf("file://") === 0) {
    s = s.slice(7)
    try {
      s = decodeURIComponent(s)
    } catch (e) {
      // Keep raw path if decoding fails.
    }
  }
  return s
}

function parseCursorPos(raw) {
  var parts = String(raw || "").trim().split(",")
  if (parts.length !== 2) return null
  var x = Number(parts[0].trim())
  var y = Number(parts[1].trim())
  if (!isFinite(x) || !isFinite(y)) return null
  return { x: x, y: y }
}

function isWithinDragTolerance(startX, startY, endX, endY, tolerancePx) {
  var sx = Number(startX)
  var sy = Number(startY)
  var ex = Number(endX)
  var ey = Number(endY)
  var tol = Math.max(0, Number(tolerancePx))
  if (!isFinite(sx) || !isFinite(sy) || !isFinite(ex) || !isFinite(ey) || !isFinite(tol)) {
    return false
  }
  var dx = ex - sx
  var dy = ey - sy
  return (dx * dx + dy * dy) <= (tol * tol)
}

function normalizeCursor(cursor) {
  if (!cursor || typeof cursor !== "object") return null
  var x = Number(cursor.x)
  var y = Number(cursor.y)
  if (!isFinite(x) || !isFinite(y)) return null
  return { x: Math.round(x), y: Math.round(y) }
}

function normalizeMonitor(monitor) {
  if (!monitor || typeof monitor !== "object") return null
  var x = Number(monitor.x)
  var y = Number(monitor.y)
  var w = Number(monitor.width)
  var h = Number(monitor.height)
  var scale = Number(monitor.scale)
  if (!isFinite(x) || !isFinite(y) || !isFinite(w) || !isFinite(h) || w <= 0 || h <= 0) {
    return null
  }
  return {
    name: sanitizePlainText(monitor.name, 64),
    x: Math.round(x),
    y: Math.round(y),
    width: Math.round(w),
    height: Math.round(h),
    scale: isFinite(scale) && scale > 0 ? scale : 1.0
  }
}

function normalizeLookupPayload(rawOrObj) {
  var obj = rawOrObj
  if (typeof rawOrObj === "string") {
    var trimmed = rawOrObj.trim()
    if (!trimmed) {
      obj = { status: "error", error: "Empty response" }
    } else {
      try {
        obj = JSON.parse(trimmed)
      } catch (e) {
        obj = { status: "error", error: "Malformed lookup response" }
      }
    }
  }
  if (!obj || typeof obj !== "object") {
    obj = { status: "error", error: "Invalid lookup payload" }
  }

  var status = String(obj.status || "error")
  if (!VALID_STATUSES[status]) status = "error"

  var word = sanitizePlainText(obj.word, MAX_WORD_LEN)
  var queriedWord = sanitizePlainText(obj.queriedWord, MAX_WORD_LEN) || word
  var matchedWord = sanitizePlainText(obj.matchedWord, MAX_WORD_LEN) || (status === "ok" ? word : "")
  var phonetic = sanitizePlainText(obj.phonetic, 80)
  var audioUrl = sanitizeHttpsUrl(obj.audioUrl, 300)
  var sourceUrl = sanitizeHttpsUrl(obj.sourceUrl, 300)
  var error = sanitizePlainText(obj.error, 240)
  var cached = obj.cached === true

  var meanings = []
  if (Array.isArray(obj.meanings)) {
    for (var i = 0; i < obj.meanings.length && meanings.length < MAX_MEANINGS; i++) {
      var m = obj.meanings[i]
      if (!m || typeof m !== "object") continue
      var pos = sanitizePlainText(m.partOfSpeech, 40) || "definition"
      var defs = []
      if (Array.isArray(m.definitions)) {
        for (var j = 0; j < m.definitions.length && defs.length < MAX_DEFINITIONS; j++) {
          var d = m.definitions[j]
          if (!d || typeof d !== "object") continue
          var text = sanitizePlainText(d.definition, 500)
          if (!text) continue
          var ex = sanitizePlainText(d.example, 300)
          defs.push({ definition: text, example: ex })
        }
      }
      if (defs.length === 0) continue

      var syns = []
      var seenSyns = Object.create(null)
      if (Array.isArray(m.synonyms)) {
        for (var k = 0; k < m.synonyms.length && syns.length < MAX_SYNONYMS; k++) {
          var syn = sanitizePlainText(m.synonyms[k], 48)
          var synKey = syn.toLowerCase()
          if (syn && !seenSyns[synKey]) {
            seenSyns[synKey] = true
            syns.push(syn)
          }
        }
      }

      meanings.push({
        partOfSpeech: pos,
        definitions: defs,
        synonyms: syns
      })
    }
  }

  if (status === "ok" && meanings.length === 0) {
    status = "not_found"
  }

  var stemChanged = !!(
    status === "ok" &&
    queriedWord &&
    matchedWord &&
    queriedWord.toLowerCase() !== matchedWord.toLowerCase()
  )

  return {
    status: status,
    word: word || matchedWord || queriedWord,
    queriedWord: queriedWord,
    matchedWord: matchedWord,
    stemChanged: stemChanged,
    phonetic: phonetic,
    audioUrl: audioUrl,
    sourceUrl: sourceUrl,
    meanings: meanings,
    cached: cached,
    error: error,
    cursor: normalizeCursor(obj.cursor),
    monitor: normalizeMonitor(obj.monitor)
  }
}

function formatCopyText(entry) {
  if (!entry || !entry.word) return ""
  var head = entry.word
  if (entry.phonetic) head += " (" + entry.phonetic + ")"
  if (!Array.isArray(entry.meanings) || entry.meanings.length === 0) return head
  var firstMeaning = entry.meanings[0]
  if (!firstMeaning || !Array.isArray(firstMeaning.definitions) || firstMeaning.definitions.length === 0) {
    return head
  }
  var firstDef = firstMeaning.definitions[0].definition
  var pos = firstMeaning.partOfSpeech ? firstMeaning.partOfSpeech + ": " : ""
  return head + " — " + pos + firstDef
}

function computeCardPosition(cursorLocalX, cursorLocalY, surfaceW, surfaceH, cardW, cardH, margin, cursorOffset) {
  var m = Math.max(0, Number(margin) || 12)
  var offset = Math.max(0, Number(cursorOffset) || 18)
  var sw = Math.max(1, Number(surfaceW) || 1920)
  var sh = Math.max(1, Number(surfaceH) || 1080)
  var cw = Math.max(1, Math.min(Number(cardW) || 400, sw - m * 2))
  var ch = Math.max(1, Math.min(Number(cardH) || 260, sh - m * 2))

  var hasCursor = isFinite(Number(cursorLocalX)) && isFinite(Number(cursorLocalY))
  var cx = hasCursor ? Number(cursorLocalX) : sw / 2
  var cy = hasCursor ? Number(cursorLocalY) : sh / 2

  var x = Math.round(cx - cw * 0.35)
  var maxX = Math.max(m, sw - cw - m)
  x = Math.max(m, Math.min(maxX, x))

  var yBelow = Math.round(cy + offset)
  var yAbove = Math.round(cy - offset - ch)
  var maxY = Math.max(m, sh - ch - m)

  var y
  var placement
  if (yBelow + ch <= sh - m) {
    y = Math.max(m, yBelow)
    placement = "below"
  } else if (yAbove >= m) {
    y = Math.min(maxY, yAbove)
    placement = "above"
  } else {
    y = Math.max(m, Math.min(maxY, yBelow))
    placement = "clamped"
  }

  var caretX = Math.max(20, Math.min(cw - 20, Math.round(cx - x)))
  return {
    x: x,
    y: y,
    placement: placement,
    caretX: caretX
  }
}

function luaQuote(str) {
  return JSON.stringify(String(str || ""))
}

function buildHyprlandLuaUnbindScript(ownerId) {
  var owner = luaQuote(ownerId)
  return [
    "local st = _G.__omarchy_lookup",
    "if st and st.owner == " + owner + " then",
    "  st.enabled = false",
    "  st.down = false",
    "  st.seq = (st.seq or 0) + 1",
    "  if type(st.keys) == 'table' then",
    "    for _, k in ipairs(st.keys) do pcall(hl.unbind, k) end",
    "  end",
    "  _G.__omarchy_lookup = nil",
    "end"
  ].join("\n")
}

function buildHyprlandLuaBindScript(ownerId, settings) {
  var cfg = settings || DEFAULT_SETTINGS
  var owner = luaQuote(ownerId)
  var holdMs = clampInt(cfg.holdDurationMs, 150, 5000, DEFAULT_SETTINGS.holdDurationMs)
  var tolPx = clampInt(cfg.dragTolerancePx, 0, 100, DEFAULT_SETTINGS.dragTolerancePx)
  var longClick = cfg.longClick !== false
  var threeFingerTap = cfg.threeFingerTap === true
  var hotkeyLua = normalizeHotkey(cfg.hotkey || "").lua

  var lines = [
    "local prev = _G.__omarchy_lookup",
    "if prev then",
    "  prev.enabled = false",
    "  prev.down = false",
    "  prev.seq = (prev.seq or 0) + 1",
    "  if type(prev.keys) == 'table' then",
    "    for _, k in ipairs(prev.keys) do pcall(hl.unbind, k) end",
    "  end",
    "end",
    "local st = { owner = " + owner + ", enabled = true, down = false, seq = 0, start_x = 0, start_y = 0, hold_ms = " + holdMs + ", tol = " + tolPx + ", keys = {} }",
    "_G.__omarchy_lookup = st"
  ]

  if (longClick) {
    lines.push(
      "table.insert(st.keys, 'mouse:272')",
      "hl.bind('mouse:272', function()",
      "  local cur_st = _G.__omarchy_lookup",
      "  if not cur_st or cur_st.owner ~= " + owner + " or not cur_st.enabled then return end",
      "  local p = hl.get_cursor_pos()",
      "  if not p then return end",
      "  cur_st.seq = cur_st.seq + 1",
      "  local my_seq = cur_st.seq",
      "  cur_st.down = true",
      "  cur_st.start_x = p.x",
      "  cur_st.start_y = p.y",
      "  local poll_ms = 100",
      "  local elapsed = 0",
      "  local function tick()",
      "    if _G.__omarchy_lookup ~= cur_st or not cur_st.enabled or not cur_st.down or cur_st.seq ~= my_seq then return end",
      "    local cur = hl.get_cursor_pos()",
      "    if not cur then cur_st.down = false; return end",
      "    local dx = cur.x - cur_st.start_x",
      "    local dy = cur.y - cur_st.start_y",
      "    if (dx * dx + dy * dy) > (cur_st.tol * cur_st.tol) then",
      "      cur_st.down = false",
      "      return",
      "    end",
      "    elapsed = elapsed + poll_ms",
      "    if elapsed >= cur_st.hold_ms then",
      "      cur_st.down = false",
      "      hl.exec_cmd('omarchy-shell -q " + PLUGIN_ID + " triggerAt ' .. math.floor(cur.x + 0.5) .. ' ' .. math.floor(cur.y + 0.5))",
      "      return",
      "    end",
      "    local next_step = math.min(poll_ms, cur_st.hold_ms - elapsed)",
      "    hl.timer(tick, { timeout = next_step, type = 'oneshot' })",
      "  end",
      "  local first_step = math.min(poll_ms, cur_st.hold_ms)",
      "  hl.timer(tick, { timeout = first_step, type = 'oneshot' })",
      "end, { non_consuming = true, description = 'Look Up word under cursor (hold)' })",
      "hl.bind('mouse:272', function()",
      "  local cur_st = _G.__omarchy_lookup",
      "  if not cur_st or cur_st.owner ~= " + owner + " then return end",
      "  if cur_st.down then",
      "    cur_st.down = false",
      "    cur_st.seq = cur_st.seq + 1",
      "  end",
      "end, { non_consuming = true, release = true, transparent = true, ignore_mods = true, description = 'Look Up cancel hold' })"
    )
  }

  if (threeFingerTap) {
    lines.push(
      "table.insert(st.keys, 'mouse:274')",
      "hl.bind('mouse:274', function()",
      "  local cur_st = _G.__omarchy_lookup",
      "  if not cur_st or cur_st.owner ~= " + owner + " or not cur_st.enabled then return end",
      "  local p = hl.get_cursor_pos()",
      "  if p then",
      "    hl.exec_cmd('omarchy-shell -q " + PLUGIN_ID + " triggerAt ' .. math.floor(p.x + 0.5) .. ' ' .. math.floor(p.y + 0.5))",
      "  else",
      "    hl.exec_cmd('omarchy-shell -q " + PLUGIN_ID + " trigger')",
      "  end",
      "end, { description = 'Look Up word under cursor (three-finger tap)' })"
    )
  }

  if (hotkeyLua) {
    var quotedHotkey = luaQuote(hotkeyLua)
    lines.push(
      "table.insert(st.keys, " + quotedHotkey + ")",
      "hl.bind(" + quotedHotkey + ", function()",
      "  local cur_st = _G.__omarchy_lookup",
      "  if not cur_st or cur_st.owner ~= " + owner + " or not cur_st.enabled then return end",
      "  local p = hl.get_cursor_pos()",
      "  if p then",
      "    hl.exec_cmd('omarchy-shell -q " + PLUGIN_ID + " triggerAt ' .. math.floor(p.x + 0.5) .. ' ' .. math.floor(p.y + 0.5))",
      "  else",
      "    hl.exec_cmd('omarchy-shell -q " + PLUGIN_ID + " trigger')",
      "  end",
      "end, { description = 'Look Up word under cursor' })"
    )
  }

  return lines.join("\n")
}

if (typeof module !== "undefined") {
  module.exports = {
    PLUGIN_ID: PLUGIN_ID,
    DEFAULT_SETTINGS: DEFAULT_SETTINGS,
    clampInt: clampInt,
    sanitizePlainText: sanitizePlainText,
    neutralizeMarkup: neutralizeMarkup,
    sanitizeHttpsUrl: sanitizeHttpsUrl,
    validateOcrLang: validateOcrLang,
    normalizeHotkey: normalizeHotkey,
    parsePluginSettings: parsePluginSettings,
    urlToLocalPath: urlToLocalPath,
    parseCursorPos: parseCursorPos,
    isWithinDragTolerance: isWithinDragTolerance,
    normalizeLookupPayload: normalizeLookupPayload,
    formatCopyText: formatCopyText,
    computeCardPosition: computeCardPosition,
    buildHyprlandLuaBindScript: buildHyprlandLuaBindScript,
    buildHyprlandLuaUnbindScript: buildHyprlandLuaUnbindScript
  }
}
