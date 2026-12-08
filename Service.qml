import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import "LookupModel.js" as LookupModel

Item {
  id: root

  // Injected by omarchy-shell's service loader.
  property var shell: null
  property var manifest: null
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")

  // Reactive state read by LookupOverlay.qml via its injected `service`.
  property var currentPayload: null
  property bool overlayOpen: false
  property bool audioPlaying: false
  property var wordHistory: []

  // Internal lifecycle state.
  property int requestToken: 0
  property int activeToken: 0
  property var lastCursor: null
  property var lastMonitor: null
  property double dismissedAtMs: 0
  property bool useLegacyKeywordBinds: false
  property string bindMode: "pending"
  property var legacyRegisteredKeys: []
  property string appliedBindSignature: ""
  property bool rebindPending: false

  // Legacy bindn/bindnr press-hold state (only used if Hyprland lacks `hyprctl eval`).
  property bool legacyHoldActive: false
  property var legacyHoldStart: null
  property string legacyCursorPhase: ""

  readonly property string bindOwner: Date.now().toString() + "-" + Math.random().toString(36).slice(2)
  readonly property string lookupScriptPath: LookupModel.urlToLocalPath(Qt.resolvedUrl("scripts/lookup.py"))

  WatchedFile {
    id: shellConfigFile
    path: Quickshell.env("HOME") + "/.config/omarchy/shell.json"
  }

  readonly property var settings: LookupModel.parsePluginSettings(shellConfigFile.text, LookupModel.PLUGIN_ID)
  readonly property string bindSignature: JSON.stringify({
    longClick: settings.longClick,
    holdDurationMs: settings.holdDurationMs,
    dragTolerancePx: settings.dragTolerancePx,
    threeFingerTap: settings.threeFingerTap,
    hotkey: settings.hotkey
  })

  onBindSignatureChanged: {
    if (appliedBindSignature !== "" && appliedBindSignature !== bindSignature) {
      rebindTimer.restart()
    }
  }

  function isSessionLocked() {
    var result = IpcRegistry.call("lock", "isLocked", [])
    return !!(result && result.ran && String(result.output || "").trim() === "true")
  }

  function openOverlayWith(payload) {
    root.currentPayload = payload
    root.overlayOpen = true
    if (root.shell && typeof root.shell.summon === "function") {
      root.shell.summon(LookupModel.PLUGIN_ID, JSON.stringify(payload))
    }
  }

  function closeOverlay() {
    loadingRevealTimer.stop()
    root.requestToken += 1
    root.activeToken = 0
    if (lookupProc.running) lookupProc.running = false
    stopAudio()
    root.overlayOpen = false
    root.dismissedAtMs = Date.now()
    root.wordHistory = []
    if (root.shell && typeof root.shell.hide === "function") {
      root.shell.hide(LookupModel.PLUGIN_ID)
    }
  }

  function notifyOverlayClosed() {
    loadingRevealTimer.stop()
    root.requestToken += 1
    root.activeToken = 0
    if (lookupProc.running) lookupProc.running = false
    stopAudio()
    root.overlayOpen = false
    root.dismissedAtMs = Date.now()
    root.wordHistory = []
  }

  function triggerScreenLookup(cursorX, cursorY, allowWhileOpen) {
    if (isSessionLocked()) return "locked"
    if (!allowWhileOpen && root.overlayOpen) return "busy"
    if (!allowWhileOpen && (Date.now() - root.dismissedAtMs) < 250) return "cooldown"

    stopAudio()
    loadingRevealTimer.stop()
    root.wordHistory = []
    root.requestToken += 1
    var token = root.requestToken
    root.activeToken = token

    var hasCoords = isFinite(Number(cursorX)) && isFinite(Number(cursorY))
    if (hasCoords) {
      root.lastCursor = { x: Math.round(Number(cursorX)), y: Math.round(Number(cursorY)) }
    } else {
      root.lastCursor = null
    }

    var cmd = ["python3", root.lookupScriptPath, "--lang", root.settings.ocrLang]
    if (hasCoords) {
      cmd.push("--x", String(Math.round(Number(cursorX))), "--y", String(Math.round(Number(cursorY))))
    }

    // Delay showing the loading popup past grim's screen-capture window (~25ms)
    // so the overlay never overlaps the captured strip and cached lookups pop
    // straight into the final definition without a loading flicker.
    loadingRevealTimer.pendingWord = ""
    loadingRevealTimer.token = token
    loadingRevealTimer.restart()

    startLookupProcess(cmd, token)
    return "ok"
  }

  function lookupWord(word, pushHistory) {
    var clean = LookupModel.sanitizePlainText(word, 64)
    if (!clean) return "empty"

    if (pushHistory && root.currentPayload && root.currentPayload.word) {
      var prev = root.currentPayload.word
      if (prev.toLowerCase() !== clean.toLowerCase()) {
        var nextHistory = root.wordHistory.slice(-7)
        nextHistory.push(prev)
        root.wordHistory = nextHistory
      }
    }

    stopAudio()
    loadingRevealTimer.stop()
    root.requestToken += 1
    var token = root.requestToken
    root.activeToken = token

    var loadingPayload = LookupModel.normalizeLookupPayload({
      status: "loading",
      word: clean,
      queriedWord: clean,
      cursor: root.lastCursor,
      monitor: root.lastMonitor
    })
    openOverlayWith(loadingPayload)

    var cmd = ["python3", root.lookupScriptPath, "--word", clean]
    if (root.lastCursor) {
      cmd.push("--x", String(root.lastCursor.x), "--y", String(root.lastCursor.y))
    }
    startLookupProcess(cmd, token)
    return "ok"
  }

  function navigateBack() {
    if (!Array.isArray(root.wordHistory) || root.wordHistory.length === 0) return
    var nextHistory = root.wordHistory.slice()
    var previousWord = nextHistory.pop()
    root.wordHistory = nextHistory
    if (previousWord) lookupWord(previousWord, false)
  }

  function startLookupProcess(cmd, token) {
    if (lookupProc.running) {
      lookupProc.running = false
    }
    lookupProc.token = token
    lookupProc.stdoutBuffer = ""
    lookupProc.streamDone = false
    lookupProc.processExited = false
    lookupProc.lastExitCode = 0
    lookupProc.command = cmd
    lookupProc.running = true
  }

  function handleLookupOutput(rawText, token) {
    if (token !== root.requestToken) return
    loadingRevealTimer.stop()
    var payload = LookupModel.normalizeLookupPayload(rawText)
    if (payload.cursor) root.lastCursor = payload.cursor
    else if (root.lastCursor) payload.cursor = root.lastCursor
    if (payload.monitor) root.lastMonitor = payload.monitor
    else if (root.lastMonitor) payload.monitor = root.lastMonitor
    openOverlayWith(payload)
  }

  function copyCurrentDefinition() {
    var text = LookupModel.formatCopyText(root.currentPayload)
    if (!text) return false
    if (copyProc.running) copyProc.running = false
    copyProc.payload = text
    copyProc.stdinEnabled = true
    copyProc.command = ["wl-copy"]
    copyProc.running = true
    return true
  }

  function stopAudio() {
    if (audioProc.running) audioProc.running = false
    root.audioPlaying = false
  }

  function playPronunciation() {
    var url = root.currentPayload ? LookupModel.sanitizeHttpsUrl(root.currentPayload.audioUrl, 300) : ""
    if (!url) return false
    stopAudio()
    root.audioPlaying = true
    audioProc.command = ["mpv", "--no-video", "--really-quiet", "--", url]
    audioProc.running = true
    return true
  }

  // --------------------------------------------------- Hyprland bind lifecycle

  function applyHyprlandBinds() {
    if (bindProc.running) {
      root.rebindPending = true
      return
    }
    root.rebindPending = false
    root.appliedBindSignature = root.bindSignature

    if (root.useLegacyKeywordBinds) {
      applyLegacyKeywordBinds()
      return
    }

    var lua = LookupModel.buildHyprlandLuaBindScript(root.bindOwner, root.settings)
    bindProc.mode = "lua"
    bindProc.outputBuffer = ""
    bindProc.streamDone = false
    bindProc.processExited = false
    bindProc.lastExitCode = 0
    bindProc.command = ["hyprctl", "eval", lua]
    bindProc.running = true
  }

  function buildLegacyBatchArgs(unbindOnly) {
    var ops = []
    var prev = root.legacyRegisteredKeys || []
    for (var i = 0; i < prev.length; i++) {
      ops.push("keyword unbind " + prev[i])
    }
    var nextKeys = []
    if (!unbindOnly) {
      if (root.settings.longClick) {
        nextKeys.push(", mouse:272")
        ops.push("keyword bindn , mouse:272, exec, omarchy-shell -q " + LookupModel.PLUGIN_ID + " press")
        ops.push("keyword bindnr , mouse:272, exec, omarchy-shell -q " + LookupModel.PLUGIN_ID + " release")
      }
      if (root.settings.threeFingerTap) {
        nextKeys.push(", mouse:274")
        ops.push("keyword bind , mouse:274, exec, omarchy-shell -q " + LookupModel.PLUGIN_ID + " trigger")
      }
      var hotkeyLegacy = LookupModel.normalizeHotkey(root.settings.hotkey).legacy
      if (hotkeyLegacy) {
        nextKeys.push(hotkeyLegacy)
        ops.push("keyword bind " + hotkeyLegacy + ", exec, omarchy-shell -q " + LookupModel.PLUGIN_ID + " trigger")
      }
    }
    root.legacyRegisteredKeys = nextKeys
    return ops.join(" ; ")
  }

  function applyLegacyKeywordBinds() {
    var batch = buildLegacyBatchArgs(false)
    if (!batch) {
      root.bindMode = "legacy-none"
      return
    }
    bindProc.mode = "legacy"
    bindProc.outputBuffer = ""
    bindProc.streamDone = false
    bindProc.processExited = false
    bindProc.lastExitCode = 0
    bindProc.command = ["hyprctl", "--batch", batch]
    bindProc.running = true
  }

  function cleanupHyprlandBinds() {
    if (root.useLegacyKeywordBinds) {
      var batch = buildLegacyBatchArgs(true)
      if (batch) Quickshell.execDetached(["hyprctl", "--batch", batch])
      return
    }
    var lua = LookupModel.buildHyprlandLuaUnbindScript(root.bindOwner)
    Quickshell.execDetached(["hyprctl", "eval", lua])
  }

  // Legacy bindn/bindnr press/release flow (fallback when `hyprctl eval` is absent).
  function handleLegacyPress() {
    if (isSessionLocked() || root.overlayOpen) return "ignored"
    root.legacyHoldActive = true
    root.legacyHoldStart = null
    root.legacyCursorPhase = "start"
    legacyHoldTimer.stop()
    if (legacyCursorProc.running) legacyCursorProc.running = false
    legacyCursorProc.running = true
    return "ok"
  }

  function handleLegacyRelease() {
    root.legacyHoldActive = false
    root.legacyHoldStart = null
    root.legacyCursorPhase = ""
    legacyHoldTimer.stop()
    return "ok"
  }

  Component.onCompleted: {
    applyHyprlandBinds()
  }

  Component.onDestruction: {
    cleanupHyprlandBinds()
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event && String(event.name) === "configreloaded") {
        rebindTimer.restart()
      }
    }
  }

  Timer {
    id: rebindTimer
    interval: 150
    repeat: false
    onTriggered: root.applyHyprlandBinds()
  }

  Timer {
    id: loadingRevealTimer
    interval: 180
    repeat: false
    property int token: 0
    property string pendingWord: ""
    onTriggered: {
      if (token !== root.requestToken || !lookupProc.running) return
      var payload = LookupModel.normalizeLookupPayload({
        status: "loading",
        word: pendingWord,
        queriedWord: pendingWord,
        cursor: root.lastCursor,
        monitor: root.lastMonitor
      })
      root.openOverlayWith(payload)
    }
  }

  Timer {
    id: legacyHoldTimer
    interval: root.settings.holdDurationMs
    repeat: false
    onTriggered: {
      if (!root.legacyHoldActive || !root.legacyHoldStart) return
      root.legacyCursorPhase = "end"
      if (legacyCursorProc.running) legacyCursorProc.running = false
      legacyCursorProc.running = true
    }
  }

  Process {
    id: bindProc
    property string mode: "lua"
    property string outputBuffer: ""
    property bool streamDone: false
    property bool processExited: false
    property int lastExitCode: 0

    function maybeFinish() {
      if (!streamDone || !processExited) return
      var out = outputBuffer.trim()
      outputBuffer = ""
      streamDone = false
      processExited = false
      if (mode === "lua") {
        if (lastExitCode !== 0 || out.indexOf("unknown request") !== -1) {
          root.useLegacyKeywordBinds = true
          root.bindMode = "legacy-fallback"
          root.applyLegacyKeywordBinds()
          return
        }
        root.bindMode = "lua"
      } else {
        root.bindMode = lastExitCode === 0 ? "legacy" : "error"
      }
      if (root.rebindPending) Qt.callLater(root.applyHyprlandBinds)
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        bindProc.outputBuffer = String(text || "")
        bindProc.streamDone = true
        bindProc.maybeFinish()
      }
    }
    onExited: function(exitCode) {
      bindProc.lastExitCode = exitCode
      bindProc.processExited = true
      bindProc.maybeFinish()
    }
  }

  Process {
    id: legacyCursorProc
    command: ["hyprctl", "cursorpos"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var pos = LookupModel.parseCursorPos(text)
        if (!pos) return
        if (root.legacyCursorPhase === "start" && root.legacyHoldActive) {
          root.legacyHoldStart = pos
          legacyHoldTimer.interval = root.settings.holdDurationMs
          legacyHoldTimer.restart()
        } else if (root.legacyCursorPhase === "end" && root.legacyHoldActive && root.legacyHoldStart) {
          var start = root.legacyHoldStart
          root.legacyHoldActive = false
          root.legacyHoldStart = null
          if (LookupModel.isWithinDragTolerance(start.x, start.y, pos.x, pos.y, root.settings.dragTolerancePx)) {
            root.triggerScreenLookup(pos.x, pos.y, false)
          }
        }
      }
    }
  }

  Process {
    id: lookupProc
    property int token: 0
    property string stdoutBuffer: ""
    property bool streamDone: false
    property bool processExited: false
    property int lastExitCode: 0

    function maybeFinish() {
      if (!streamDone || !processExited) return
      var raw = stdoutBuffer
      var finishedToken = token
      stdoutBuffer = ""
      streamDone = false
      processExited = false
      if (finishedToken !== root.requestToken) return
      if (!raw.trim() && lastExitCode !== 0) {
        root.handleLookupOutput(JSON.stringify({
          status: "error",
          error: "Lookup backend exited with code " + lastExitCode
        }), finishedToken)
        return
      }
      root.handleLookupOutput(raw, finishedToken)
    }

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        lookupProc.stdoutBuffer = String(text || "")
        lookupProc.streamDone = true
        lookupProc.maybeFinish()
      }
    }
    onExited: function(exitCode) {
      lookupProc.lastExitCode = exitCode
      lookupProc.processExited = true
      lookupProc.maybeFinish()
    }
  }

  Process {
    id: copyProc
    property string payload: ""
    onStarted: {
      if (stdinEnabled) {
        write(payload)
        payload = ""
        stdinEnabled = false
      }
    }
  }

  Process {
    id: audioProc
    onExited: root.audioPlaying = false
  }

  // ------------------------------------------------------------- Shell IPC

  ShellIpc {
    target: "ca.orospakr.lookup"

    function press(): string {
      return root.handleLegacyPress()
    }

    function release(): string {
      return root.handleLegacyRelease()
    }

    function trigger(): string {
      return root.triggerScreenLookup(NaN, NaN, true)
    }

    function triggerAt(x: string, y: string): string {
      var nx = Number(x)
      var ny = Number(y)
      if (!isFinite(nx) || !isFinite(ny)) return root.triggerScreenLookup(NaN, NaN, false)
      return root.triggerScreenLookup(nx, ny, false)
    }

    function lookupWord(word: string): string {
      return root.lookupWord(word, false)
    }

    function close(): string {
      root.closeOverlay()
      return "ok"
    }

    function status(): string {
      return JSON.stringify({
        bindMode: root.bindMode,
        overlayOpen: root.overlayOpen,
        settings: root.settings,
        lastWord: root.currentPayload ? (root.currentPayload.word || "") : ""
      })
    }
  }
}
