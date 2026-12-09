import QtQuick
import qs.Commons

// One key, drawn as a key cap. The Keys overlay and the Screen and apps page
// both draw their keys with this, so a key reads the same everywhere: the
// key in the theme's accent on a cap bordered in it, as Omarchy's own
// shortcut sheets draw it.
Rectangle {
  id: cap
  property string label: ""
  property color foreground: Color.foreground
  property color accent: Color.accent
  property string fontFamily: Style.font.family
  // The Keys sheet draws its caps at the body size, with room to match.
  property int fontSize: Style.font.caption
  property real padX: Style.space(10)
  property real padY: Style.space(4)

  width: Math.max(height, capText.implicitWidth + padX)
  height: capText.implicitHeight + padY
  radius: Style.space(3)
  color: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.05)
  border.width: 1
  border.color: Qt.rgba(accent.r, accent.g, accent.b, 0.6)

  Text {
    id: capText
    anchors.centerIn: parent
    textFormat: Text.PlainText
    text: cap.label
    color: cap.accent
    font.family: cap.fontFamily
    font.pixelSize: cap.fontSize
  }
}
