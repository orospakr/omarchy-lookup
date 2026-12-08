import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import { createRequire } from "node:module"
import { fileURLToPath } from "node:url"

const require = createRequire(import.meta.url)
const __dirname = path.dirname(fileURLToPath(import.meta.url))
const pluginRoot = path.resolve(__dirname, "..")
const LookupModel = require(path.join(pluginRoot, "LookupModel.js"))

let passed = 0
function test(name, fn) {
  fn()
  passed += 1
  console.log(`ok - ${name}`)
}

test("parsePluginSettings returns safe defaults when missing or malformed", () => {
  const def1 = LookupModel.parsePluginSettings("", "ca.orospakr.lookup")
  assert.deepEqual(def1, LookupModel.DEFAULT_SETTINGS)

  const def2 = LookupModel.parsePluginSettings("{not json", "ca.orospakr.lookup")
  assert.deepEqual(def2, LookupModel.DEFAULT_SETTINGS)
})

test("parsePluginSettings reads, validates, and clamps user overrides", () => {
  const raw = JSON.stringify({
    plugins: [
      { id: "other.plugin" },
      {
        id: "ca.orospakr.lookup",
        longClick: false,
        holdDurationMs: 50,
        dragTolerancePx: 999,
        threeFingerTap: true,
        hotkey: "SUPER CTRL, D",
        ocrLang: "eng+deu"
      }
    ]
  })
  const parsed = LookupModel.parsePluginSettings(raw, "ca.orospakr.lookup")
  assert.equal(parsed.longClick, false)
  assert.equal(parsed.holdDurationMs, 150)
  assert.equal(parsed.dragTolerancePx, 100)
  assert.equal(parsed.threeFingerTap, true)
  assert.equal(parsed.hotkey, "SUPER + CTRL + D")
  assert.equal(parsed.ocrLang, "eng+deu")
})

test("parsePluginSettings rejects hostile hotkey and ocrLang values", () => {
  const raw = JSON.stringify({
    plugins: [
      {
        id: "ca.orospakr.lookup",
        hotkey: "SUPER + D'; os.execute('id')",
        ocrLang: "eng $(whoami)"
      }
    ]
  })
  const parsed = LookupModel.parsePluginSettings(raw, "ca.orospakr.lookup")
  assert.equal(parsed.hotkey, "")
  assert.equal(parsed.ocrLang, "eng")
})

test("normalizeHotkey supports Lua and legacy formats", () => {
  assert.deepEqual(LookupModel.normalizeHotkey("SUPER + CTRL + D"), {
    lua: "SUPER + CTRL + D",
    legacy: "SUPER CTRL, D"
  })
  assert.deepEqual(LookupModel.normalizeHotkey(", F8"), {
    lua: "F8",
    legacy: ", F8"
  })
  assert.deepEqual(LookupModel.normalizeHotkey("bad\nkey"), { lua: "", legacy: "" })
})

test("isWithinDragTolerance accurately cancels drags and allows tiny jitter", () => {
  assert.equal(LookupModel.isWithinDragTolerance(500, 400, 500, 400, 8), true)
  assert.equal(LookupModel.isWithinDragTolerance(500, 400, 505, 404, 8), true)
  assert.equal(LookupModel.isWithinDragTolerance(500, 400, 508, 400, 8), true)
  assert.equal(LookupModel.isWithinDragTolerance(500, 400, 506, 406, 8), false)
  assert.equal(LookupModel.isWithinDragTolerance(500, 400, 620, 400, 8), false)
})

test("computeCardPosition anchors below cursor, flips above near bottom, and clamps edges", () => {
  const center = LookupModel.computeCardPosition(800, 300, 1920, 1080, 420, 280, 12, 18)
  assert.equal(center.placement, "below")
  assert.equal(center.y, 318)
  assert.ok(center.x >= 12 && center.x + 420 <= 1908)

  const bottom = LookupModel.computeCardPosition(800, 950, 1920, 1080, 420, 280, 12, 18)
  assert.equal(bottom.placement, "above")
  assert.equal(bottom.y, 950 - 18 - 280)

  const rightEdge = LookupModel.computeCardPosition(1910, 200, 1920, 1080, 420, 280, 12, 18)
  assert.equal(rightEdge.x, 1920 - 420 - 12)
  assert.equal(rightEdge.placement, "below")

  const leftEdge = LookupModel.computeCardPosition(5, 200, 1920, 1080, 420, 280, 12, 18)
  assert.equal(leftEdge.x, 12)

  const tiny = LookupModel.computeCardPosition(100, 150, 320, 300, 420, 280, 12, 18)
  assert.equal(tiny.placement, "clamped")
  assert.ok(tiny.y >= 12)
})

test("normalizeLookupPayload sanitizes untrusted markup, bounds lengths, and flags stems", () => {
  const payload = LookupModel.normalizeLookupPayload({
    status: "ok",
    word: "study",
    queriedWord: "studies",
    matchedWord: "study",
    phonetic: "<img src=\"https://example.invalid/tracker\"> /ˈstʌdi/",
    audioUrl: "javascript:alert(1)",
    sourceUrl: "http://example.invalid/insecure",
    meanings: [
      {
        partOfSpeech: "noun",
        definitions: [
          {
            definition: "<b>Devotion</b> of time\x00\x07 " + "a".repeat(700),
            example: "<a href=\"https://evil.invalid\">Example</a>"
          }
        ],
        synonyms: ["learning", "Learning", "research", "analysis", "a", "b", "c", "d", "e", "f"]
      }
    ],
    cached: true
  })

  assert.equal(payload.status, "ok")
  assert.equal(payload.stemChanged, true)
  assert.equal(payload.audioUrl, "")
  assert.equal(payload.sourceUrl, "")
  assert.ok(payload.meanings[0].definitions[0].definition.length <= 500)
  assert.ok(!payload.meanings[0].definitions[0].definition.includes("\x00"))
  assert.equal(payload.meanings[0].synonyms.length, 8)
  // Neutralize helper strips raw HTML angle brackets for shared sinks
  const safeTooltip = LookupModel.neutralizeMarkup("<img src=\"https://example.invalid/tracker\">")
  assert.ok(!safeTooltip.includes("<"))
  assert.ok(!safeTooltip.includes(">"))
})

test("formatCopyText and urlToLocalPath behave cleanly", () => {
  const formatted = LookupModel.formatCopyText({
    word: "serendipity",
    phonetic: "/ˌsɛɹənˈdɪpɪti/",
    meanings: [{ partOfSpeech: "noun", definitions: [{ definition: "Fortunate chance." }] }]
  })
  assert.equal(formatted, "serendipity (/ˌsɛɹənˈdɪpɪti/) — noun: Fortunate chance.")
  assert.equal(LookupModel.urlToLocalPath("file:///home/user/my%20plugins/lookup.py"), "/home/user/my plugins/lookup.py")
})

test("Hyprland Lua bind script respects defaults and opt-ins", () => {
  const defaultLua = LookupModel.buildHyprlandLuaBindScript("owner-1", LookupModel.DEFAULT_SETTINGS)
  assert.ok(defaultLua.includes("hl.bind('mouse:272'"))
  assert.ok(!defaultLua.includes("mouse:274"))
  assert.ok(defaultLua.includes("non_consuming = true"))
  assert.ok(defaultLua.includes("release = true"))

  const optInLua = LookupModel.buildHyprlandLuaBindScript("owner-2", {
    longClick: true,
    holdDurationMs: 750,
    dragTolerancePx: 12,
    threeFingerTap: true,
    hotkey: "SUPER + CTRL + D"
  })
  assert.ok(optInLua.includes("hl.bind('mouse:274'"))
  assert.ok(optInLua.includes('hl.bind("SUPER + CTRL + D"'))
  assert.ok(optInLua.includes("hold_ms = 750"))
  assert.ok(optInLua.includes("tol = 12"))

  const unbindLua = LookupModel.buildHyprlandLuaUnbindScript("owner-2")
  assert.ok(unbindLua.includes("hl.unbind"))
})

test("QML UI safety audit: zero bare Text.AutoText sinks and zero bare animation durations", () => {
  const qmlFiles = fs.readdirSync(pluginRoot).filter((f) => f.endsWith(".qml"))
  assert.ok(qmlFiles.length >= 4)

  for (const file of qmlFiles) {
    const content = fs.readFileSync(path.join(pluginRoot, file), "utf8")

    // Any raw Text { ... } block in QML must explicitly specify textFormat: Text.PlainText.
    const textMatches = [...content.matchAll(/\bText\s*\{/g)]
    for (const m of textMatches) {
      const slice = content.slice(m.index, m.index + 240)
      assert.ok(
        slice.includes("textFormat: Text.PlainText"),
        `${file} has a Text {} element without textFormat: Text.PlainText`
      )
    }

    // No bare numeric duration on animations (must use Style.duration(...)).
    const animDurations = [...content.matchAll(/duration:\s*(\d+)/g)]
    assert.equal(
      animDurations.length,
      0,
      `${file} has bare numeric animation duration instead of Style.duration(...)`
    )
  }
})

console.log(`\nAll ${passed} LookupModel & QML safety tests passed.`)
