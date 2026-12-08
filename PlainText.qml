import QtQuick
import qs.Commons
import qs.Commons as Commons

// Local PlainText wrapper so every OCR and API text sink is guaranteed
// Text.PlainText and never falls back to Qt's Text.AutoText.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.popups.text
  font.family: Style.font.family
  font.pixelSize: Style.font.body
}
