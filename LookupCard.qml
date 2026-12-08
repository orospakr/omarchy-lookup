import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "LookupModel.js" as LookupModel

BorderSurface {
  id: root

  property var payload: null
  property bool audioPlaying: false
  property var wordHistory: []
  property int maxCardHeight: Style.space(420)

  signal closeRequested()
  signal copyRequested()
  signal pronounceRequested()
  signal synonymClicked(string word)
  signal backRequested()

  property bool copiedFeedback: false

  readonly property var entry: root.payload || LookupModel.normalizeLookupPayload({ status: "loading" })
  readonly property string status: entry.status || "loading"
  readonly property bool canCopy: status === "ok" && entry.word !== ""
  readonly property bool canPronounce: status === "ok" && entry.audioUrl !== ""
  readonly property bool canGoBack: !!(root.wordHistory && root.wordHistory.length > 0)
  readonly property string previousWord: canGoBack ? String(root.wordHistory[root.wordHistory.length - 1] || "") : ""

  readonly property color textColor: Commons.Color.popups.text
  readonly property color mutedText: Util.alpha(textColor, 0.65)
  readonly property color subtleText: Util.alpha(textColor, 0.45)
  readonly property color dividerColor: Util.alpha(textColor, 0.12)
  readonly property color accentColor: Commons.Color.accent
  readonly property color accentTint: Util.alpha(accentColor, 0.14)
  readonly property color pillFill: Util.alpha(textColor, 0.06)
  readonly property color pillHoverFill: Util.alpha(accentColor, 0.18)
  readonly property color pillBorder: Util.alpha(textColor, 0.14)

  readonly property int bodyMaxHeight: Math.max(
    Style.space(120),
    root.maxCardHeight
      - root.contentTopInset
      - root.contentBottomInset
      - headerRow.implicitHeight
      - footerRow.implicitHeight
      - dividerTop.height
      - dividerBottom.height
      - mainColumn.spacing * 4
  )

  readonly property int bodyNaturalHeight: status === "ok"
    ? Math.max(Style.space(84), meaningsColumn.implicitHeight)
    : Math.max(Style.space(84), statusBox.implicitHeight)

  readonly property int bodyHeight: Math.min(bodyNaturalHeight, bodyMaxHeight)

  implicitWidth: Style.space(420)
  implicitHeight: root.contentTopInset
    + root.contentBottomInset
    + headerRow.implicitHeight
    + dividerTop.height
    + bodyHeight
    + dividerBottom.height
    + footerRow.implicitHeight
    + mainColumn.spacing * 4

  radius: Style.cornerRadius
  color: Commons.Color.popups.background
  borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(2)))
  padding: Style.spacing.popupPadding

  onPayloadChanged: {
    copiedFeedback = false
    copiedResetTimer.stop()
    if (definitionsFlick) definitionsFlick.contentY = 0
  }

  function triggerCopy() {
    if (!canCopy) return
    root.copiedFeedback = true
    copiedResetTimer.restart()
    root.copyRequested()
  }

  function scrollBy(deltaY) {
    if (status !== "ok" || !definitionsFlick) return
    Util.clampContentY(definitionsFlick, definitionsFlick.contentY + deltaY)
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Timer {
    id: copiedResetTimer
    interval: 1400
    repeat: false
    onTriggered: root.copiedFeedback = false
  }

  // Swallow clicks inside the card so the backdrop MouseArea does not dismiss it.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.AllButtons
    onPressed: function(mouse) { mouse.accepted = true }
  }

  Column {
    id: mainColumn
    anchors.fill: parent
    anchors.topMargin: root.contentTopInset
    anchors.rightMargin: root.contentRightInset
    anchors.bottomMargin: root.contentBottomInset
    anchors.leftMargin: root.contentLeftInset
    spacing: Style.spacing.md

    // -------------------------------------------------------------- Header
    Item {
      id: headerRow
      width: parent.width
      implicitHeight: Math.max(wordMeta.implicitHeight, actionsRow.implicitHeight)
      height: implicitHeight

      Row {
        id: actionsRow
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.spacing.xs

        Button {
          visible: root.canPronounce
          iconText: "󰕾"
          iconSize: Style.font.iconSmall
          active: root.audioPlaying
          foreground: root.audioPlaying ? root.accentColor : root.textColor
          accent: root.accentColor
          horizontalPadding: Style.spacing.md
          verticalPadding: Style.spacing.sm
          tooltipText: strings.t("pronounceTooltip")
          onClicked: root.pronounceRequested()
        }

        Button {
          visible: root.canCopy
          iconText: root.copiedFeedback ? "󰄬" : "󰆏"
          iconSize: Style.font.iconSmall
          foreground: root.copiedFeedback ? root.accentColor : root.textColor
          accent: root.accentColor
          horizontalPadding: Style.spacing.md
          verticalPadding: Style.spacing.sm
          tooltipText: root.copiedFeedback ? strings.t("copied") : strings.t("copyTooltip")
          onClicked: root.triggerCopy()
        }

        Button {
          iconText: "✕"
          iconSize: Style.font.bodySmall
          foreground: root.mutedText
          accent: root.accentColor
          horizontalPadding: Style.spacing.md
          verticalPadding: Style.spacing.sm
          tooltipText: strings.t("closeTooltip")
          onClicked: root.closeRequested()
        }
      }

      Row {
        id: titleLeadRow
        anchors.left: parent.left
        anchors.right: actionsRow.left
        anchors.rightMargin: Style.spacing.md
        anchors.top: parent.top
        spacing: Style.spacing.sm

        Button {
          visible: root.canGoBack
          anchors.verticalCenter: wordMeta.verticalCenter
          iconText: Commons.I18n.rightToLeft ? "→" : "←"
          iconSize: Style.font.bodySmall
          foreground: root.mutedText
          accent: root.accentColor
          horizontalPadding: Style.spacing.sm
          verticalPadding: Style.spacing.xs
          tooltipText: strings.t("backTooltip").arg(LookupModel.neutralizeMarkup(root.previousWord, 40))
          onClicked: root.backRequested()
        }

        Column {
          id: wordMeta
          width: Math.max(0, titleLeadRow.width - (root.canGoBack ? Style.space(34) : 0))
          spacing: Style.spacing.xxs

          Flow {
            width: parent.width
            spacing: Style.spacing.md

            PlainText {
              text: root.entry.word || strings.t("title")
              color: root.textColor
              font.pixelSize: Style.font.heading
              font.bold: true
              elide: Text.ElideRight
              width: Math.min(implicitWidth, parent.width)
            }

            Rectangle {
              visible: root.entry.stemChanged
              color: root.pillFill
              border.width: 1
              border.color: root.pillBorder
              radius: Math.min(Style.cornerRadius, Style.space(6))
              implicitWidth: stemLabel.implicitWidth + Style.spacing.md * 2
              implicitHeight: stemLabel.implicitHeight + Style.spacing.xs * 2

              PlainText {
                id: stemLabel
                anchors.centerIn: parent
                text: strings.t("stemHint").arg(root.entry.queriedWord)
                color: root.mutedText
                font.pixelSize: Style.font.caption
              }
            }
          }

          PlainText {
            visible: root.status === "ok" && root.entry.phonetic !== ""
            width: parent.width
            text: root.entry.phonetic
            color: root.accentColor
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }
        }
      }
    }

    Rectangle {
      id: dividerTop
      width: parent.width
      height: 1
      color: root.dividerColor
    }

    // -------------------------------------------------------------- Body
    Item {
      width: parent.width
      height: root.bodyHeight
      clip: true

      // Loading / Empty / Error states
      Item {
        id: statusBox
        visible: root.status !== "ok"
        width: parent.width
        implicitHeight: statusColumn.implicitHeight + Style.spacing.xxl * 2
        height: Math.max(parent.height, implicitHeight)

        Column {
          id: statusColumn
          anchors.centerIn: parent
          width: Math.max(0, parent.width - Style.spacing.xxl * 2)
          spacing: Style.spacing.sm

          Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.spacing.md

            PlainText {
              visible: root.status === "loading"
              text: "󰑐"
              color: root.accentColor
              font.pixelSize: Style.font.title
              anchors.verticalCenter: parent.verticalCenter
              transformOrigin: Item.Center

              RotationAnimation on rotation {
                from: 0
                to: 360
                duration: Style.duration(900)
                loops: Animation.Infinite
                running: root.status === "loading" && !Style.reduceMotion
              }
            }

            PlainText {
              text: {
                if (root.status === "loading") {
                  return root.entry.word
                    ? strings.t("loadingWord").arg(root.entry.word)
                    : strings.t("loading")
                }
                if (root.status === "not_found") return strings.t("notFoundTitle")
                if (root.status === "no_word") return strings.t("noWordTitle")
                return strings.t("errorTitle")
              }
              color: root.status === "error" ? Commons.Color.urgent : root.textColor
              font.pixelSize: Style.font.subtitle
              font.bold: root.status !== "loading"
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          PlainText {
            visible: root.status !== "loading"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            color: root.mutedText
            font.pixelSize: Style.font.bodySmall
            text: {
              if (root.status === "not_found") return strings.t("notFoundBody").arg(root.entry.queriedWord || root.entry.word)
              if (root.status === "no_word") return strings.t("noWordBody")
              return root.entry.error || strings.t("errorFallback")
            }
          }
        }
      }

      // Definitions view
      Flickable {
        id: definitionsFlick
        visible: root.status === "ok"
        anchors.fill: parent
        contentWidth: width
        contentHeight: meaningsColumn.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        clip: true

        WheelScroll {
          flickable: definitionsFlick
          stepHeight: Style.spacing.popupRowHeight
        }

        Column {
          id: meaningsColumn
          width: definitionsFlick.width - (definitionsFlick.contentHeight > definitionsFlick.height ? Style.space(8) : 0)
          spacing: Style.spacing.xl

          Repeater {
            model: root.entry.meanings || []

            delegate: Column {
              id: meaningBlock
              required property var modelData
              width: meaningsColumn.width
              spacing: Style.spacing.md

              // Part of speech badge
              Rectangle {
                color: root.accentTint
                radius: Math.min(Style.cornerRadius, Style.space(6))
                implicitWidth: posText.implicitWidth + Style.spacing.lg * 2
                implicitHeight: posText.implicitHeight + Style.spacing.xs * 2

                PlainText {
                  id: posText
                  anchors.centerIn: parent
                  text: String(meaningBlock.modelData.partOfSpeech || "")
                  color: root.accentColor
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              // Numbered definitions
              Repeater {
                model: meaningBlock.modelData.definitions || []

                delegate: Row {
                  id: defRow
                  required property var modelData
                  required property int index
                  width: meaningBlock.width
                  spacing: Style.spacing.md

                  PlainText {
                    id: defNum
                    text: Commons.I18n.formatNumber(defRow.index + 1) + "."
                    color: root.subtleText
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                    width: Style.space(20)
                  }

                  Column {
                    width: Math.max(0, defRow.width - defNum.width - defRow.spacing)
                    spacing: Style.spacing.xs

                    PlainText {
                      width: parent.width
                      text: String(defRow.modelData.definition || "")
                      color: root.textColor
                      font.pixelSize: Style.font.body
                      wrapMode: Text.Wrap
                      lineHeight: 1.25
                    }

                    Row {
                      visible: String(defRow.modelData.example || "") !== ""
                      width: parent.width
                      spacing: Style.spacing.md

                      Rectangle {
                        width: Style.space(2)
                        height: exampleText.implicitHeight
                        radius: 1
                        color: Util.alpha(root.accentColor, 0.45)
                      }

                      PlainText {
                        id: exampleText
                        width: Math.max(0, parent.width - Style.space(2) - parent.spacing)
                        text: "“" + String(defRow.modelData.example || "") + "”"
                        color: root.mutedText
                        font.pixelSize: Style.font.bodySmall
                        font.italic: true
                        wrapMode: Text.Wrap
                        lineHeight: 1.2
                      }
                    }
                  }
                }
              }

              // Clickable synonym pills
              Column {
                visible: !!(meaningBlock.modelData && meaningBlock.modelData.synonyms && meaningBlock.modelData.synonyms.length > 0)
                width: meaningBlock.width
                spacing: Style.spacing.xs

                PlainText {
                  text: strings.t("synonyms")
                  color: root.subtleText
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }

                Flow {
                  width: parent.width
                  spacing: Style.spacing.sm

                  Repeater {
                    model: meaningBlock.modelData.synonyms || []

                    delegate: Rectangle {
                      id: synPill
                      required property string modelData
                      radius: Math.min(Style.cornerRadius, Style.space(6))
                      color: synMouse.containsMouse ? root.pillHoverFill : root.pillFill
                      border.width: 1
                      border.color: synMouse.containsMouse ? Util.alpha(root.accentColor, 0.5) : root.pillBorder
                      implicitWidth: synLabel.implicitWidth + Style.spacing.lg * 2
                      implicitHeight: synLabel.implicitHeight + Style.spacing.xs * 2

                      Behavior on color { ColorAnimation { duration: Style.duration(120) } }

                      PlainText {
                        id: synLabel
                        anchors.centerIn: parent
                        text: synPill.modelData
                        color: synMouse.containsMouse ? root.accentColor : root.textColor
                        font.pixelSize: Style.font.bodySmall
                      }

                      MouseArea {
                        id: synMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.synonymClicked(synPill.modelData)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }

      // Minimal scrollbar indicator when definitions overflow
      Rectangle {
        visible: root.status === "ok" && definitionsFlick.contentHeight > definitionsFlick.height + 2
        anchors.right: parent.right
        width: Style.space(3)
        radius: width / 2
        color: Util.alpha(root.textColor, 0.25)
        y: definitionsFlick.visibleArea.yPosition * definitionsFlick.height
        height: Math.max(Style.space(24), definitionsFlick.visibleArea.heightRatio * definitionsFlick.height)
      }
    }

    Rectangle {
      id: dividerBottom
      width: parent.width
      height: 1
      color: root.dividerColor
    }

    // -------------------------------------------------------------- Footer
    Item {
      id: footerRow
      width: parent.width
      implicitHeight: Math.max(footerHint.implicitHeight, cachedPill.visible ? cachedPill.implicitHeight : 0)
      height: implicitHeight

      PlainText {
        id: footerHint
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: strings.t("footerHint")
        color: root.subtleText
        font.pixelSize: Style.font.caption
      }

      Rectangle {
        id: cachedPill
        visible: root.status === "ok" && root.entry.cached === true
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        color: root.pillFill
        border.width: 1
        border.color: root.pillBorder
        radius: Math.min(Style.cornerRadius, Style.space(4))
        implicitWidth: cachedText.implicitWidth + Style.spacing.md * 2
        implicitHeight: cachedText.implicitHeight + Style.spacing.xxs * 2

        PlainText {
          id: cachedText
          anchors.centerIn: parent
          text: strings.t("cached")
          color: root.mutedText
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
