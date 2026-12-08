import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "LookupModel.js" as LookupModel

Item {
  id: root

  // Injected by omarchy-shell's panel/overlay loader.
  property var shell: null
  property var manifest: null
  property var service: null
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")

  property bool opened: false
  property bool cardRevealed: false
  property var localPayload: null

  readonly property var activePayload: {
    if (root.service && root.service.currentPayload) return root.service.currentPayload
    return root.localPayload
  }

  function open(payloadJson) {
    if (payloadJson && String(payloadJson).trim() !== "" && String(payloadJson).trim() !== "{}") {
      root.localPayload = LookupModel.normalizeLookupPayload(payloadJson)
    } else if (root.service && root.service.currentPayload) {
      root.localPayload = root.service.currentPayload
    } else {
      root.localPayload = LookupModel.normalizeLookupPayload({ status: "loading" })
    }

    var wasOpen = root.opened
    root.opened = true
    if (!wasOpen) {
      root.cardRevealed = false
      Qt.callLater(function() {
        if (root.opened) root.cardRevealed = true
      })
    } else {
      root.cardRevealed = true
    }
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() {
    if (!root.opened) return
    root.cardRevealed = false
    root.opened = false
    if (root.service && typeof root.service.notifyOverlayClosed === "function") {
      root.service.notifyOverlayClosed()
    }
    if (root.shell && typeof root.shell.hide === "function") {
      root.shell.hide(LookupModel.PLUGIN_ID)
    }
  }

  OverlayWindow {
    id: panel
    shown: root.opened
    WlrLayershell.namespace: "omarchy-lookup"

    readonly property int edgeMargin: Math.max(Style.gapsOut, Style.space(12))
    readonly property int cursorOffset: Style.space(18)
    readonly property int effectiveCardWidth: Math.min(Style.space(420), Math.max(Style.space(260), panel.width - edgeMargin * 2))
    readonly property int effectiveMaxHeight: Math.min(Style.space(440), Math.max(Style.space(200), panel.height - edgeMargin * 2))

    readonly property var anchorOrigin: {
      if (panel.targetMonitor) {
        return { x: Number(panel.targetMonitor.x) || 0, y: Number(panel.targetMonitor.y) || 0 }
      }
      var p = root.activePayload
      if (p && p.monitor) {
        return { x: Number(p.monitor.x) || 0, y: Number(p.monitor.y) || 0 }
      }
      return { x: 0, y: 0 }
    }

    readonly property real cursorLocalX: {
      var p = root.activePayload
      if (p && p.cursor) return p.cursor.x - anchorOrigin.x
      return panel.width / 2
    }

    readonly property real cursorLocalY: {
      var p = root.activePayload
      if (p && p.cursor) return p.cursor.y - anchorOrigin.y
      return panel.height / 2
    }

    readonly property var placement: LookupModel.computeCardPosition(
      cursorLocalX,
      cursorLocalY,
      panel.width,
      panel.height,
      card.width,
      card.height,
      edgeMargin,
      cursorOffset
    )

    // Transparent full-surface backdrop: clicking outside immediately dismisses.
    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.AllButtons
      onPressed: root.close()
    }

    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: true

      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          root.close()
          event.accepted = true
        } else if (event.key === Qt.Key_C && (event.modifiers & Qt.ControlModifier)) {
          card.triggerCopy()
          event.accepted = true
        } else if (event.key === Qt.Key_Backspace) {
          if (root.service && typeof root.service.navigateBack === "function") {
            root.service.navigateBack()
          }
          event.accepted = true
        } else if (event.key === Qt.Key_Up) {
          card.scrollBy(-Style.spacing.popupRowHeight * 2)
          event.accepted = true
        } else if (event.key === Qt.Key_Down) {
          card.scrollBy(Style.spacing.popupRowHeight * 2)
          event.accepted = true
        } else if (event.key === Qt.Key_PageUp) {
          card.scrollBy(-Style.space(180))
          event.accepted = true
        } else if (event.key === Qt.Key_PageDown) {
          card.scrollBy(Style.space(180))
          event.accepted = true
        }
      }
    }

    LookupCard {
      id: card
      x: panel.placement.x
      y: panel.placement.y
      width: panel.effectiveCardWidth
      maxCardHeight: panel.effectiveMaxHeight
      payload: root.activePayload
      audioPlaying: !!(root.service && root.service.audioPlaying)
      wordHistory: root.service && root.service.wordHistory ? root.service.wordHistory : []

      transformOrigin: panel.placement.placement === "above" ? Item.Bottom : Item.Top
      opacity: root.cardRevealed ? 1 : 0
      scale: root.cardRevealed ? 1 : 0.96

      Behavior on opacity {
        NumberAnimation {
          duration: Style.duration(root.cardRevealed ? 180 : 120)
          easing.type: Easing.OutCubic
        }
      }

      Behavior on scale {
        NumberAnimation {
          duration: Style.duration(root.cardRevealed ? 180 : 120)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      onCloseRequested: root.close()
      onCopyRequested: {
        if (root.service && typeof root.service.copyCurrentDefinition === "function") {
          root.service.copyCurrentDefinition()
        }
      }
      onPronounceRequested: {
        if (root.service && typeof root.service.playPronunciation === "function") {
          root.service.playPronunciation()
        }
      }
      onSynonymClicked: function(word) {
        if (root.service && typeof root.service.lookupWord === "function") {
          root.service.lookupWord(word, true)
        }
      }
      onBackRequested: {
        if (root.service && typeof root.service.navigateBack === "function") {
          root.service.navigateBack()
        }
      }
    }
  }
}
