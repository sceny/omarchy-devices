import QtQuick
import qs.Commons

// A device's notification count as a bubble on its glyph, like a phone's
// app badge: red with a white count, no outline, "9+" past nine. The bar's
// chip, the bar's tile in edit mode and the device tabs all draw this one,
// so a count never reads as part of a name. The user sets its height and
// place; it hides at 0.
Rectangle {
  id: bubble
  property int count: 0
  property string fontFamily: Style.font.family

  visible: count > 0
  width: Math.max(height, countText.implicitWidth + 4)
  radius: height / 2
  color: Color.urgent

  Text {
    id: countText
    textFormat: Text.PlainText
    anchors.centerIn: parent
    text: bubble.count > 9 ? "9+" : String(bubble.count)
    color: "white"
    font.family: bubble.fontFamily
    font.pixelSize: Math.max(6, parent.height * 0.72)
    font.bold: true
  }
}
