import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "Model.js" as Model

// The Keys overlay (#352, #761): every key the panel answers to, as one sheet
// centred on the monitor over the panel, drawn as Omarchy's own shortcut
// sheets: a title with how it closes, then every group open under its name
// in muted capitals, each line's description on the left and its keys as caps
// on the right, "/" between alternatives (Model.keyTokens). The title stays
// put while the groups scroll under it. The sheet is Omarchy's popups surface
// and the monitor dims under it with the theme's scrim, so both follow the
// theme's transparency.
//
// It fills the panel's full-screen layer surface (Panel.qml places it there,
// outside the card). Presentation only: Panel.qml owns what is shown and
// which group the keys are on, and the keys (Shift+J / Shift+K, ? and Esc).
// The page under it keeps the keyboard; a click on the dimmed monitor closes
// the sheet.
Item {
  id: overlay

  property var groups: []
  property bool shown: false
  // The group the keys are on: the sheet scrolls to its name.
  property int cursor: 0
  property real motion: 1
  property bool animate: true
  property color foreground: Color.foreground
  property color surface: Color.popups.background
  property color scrim: Color.menu.scrim
  property string fontFamily: Style.font.family
  // The panel's card: the sheet is never narrower.
  property real minWidth: 0
  readonly property color dim: Qt.darker(foreground, 1.55)

  signal closeRequested()

  opacity: shown ? 1 : 0
  visible: opacity > 0.01
  Behavior on opacity { NumberAnimation { duration: (overlay.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * overlay.motion; easing.type: Easing.OutCubic } }

  readonly property int bodySize: Style.font.body
  readonly property real inset: Math.round(bodySize * 1.9)
  // A cap is as tall as a line of text with a little room, as in Omarchy's sheets.
  readonly property real capPadY: Math.round(bodySize * 0.5)
  readonly property real capPadX: Math.round(bodySize * 0.9)
  readonly property real rowGap: Math.round(bodySize * 0.55)

  // The monitor dims under the sheet; a click on it closes the sheet and the
  // wheel moves nothing under it.
  Rectangle {
    anchors.fill: parent
    color: overlay.scrim
    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.AllButtons
      onClicked: overlay.closeRequested()
      onWheel: function(wheel) { wheel.accepted = true }
    }
  }

  BorderSurface {
    id: sheet
    anchors.centerIn: parent
    width: Math.round(Math.min(overlay.width * 0.6, Math.max(overlay.minWidth, overlay.bodySize * 52)))
    height: Math.round(Math.min(overlay.inset * 2 + header.height + overlay.inset * 0.8 + list.implicitHeight, overlay.height * 0.85))
    radius: Style.cornerRadius
    color: overlay.surface
    borderSpec: Border.surfaceSpec("popups", "border", Color.popups.border, Math.max(1, Style.space(2)))

    // A click on the sheet is the sheet's.
    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

    // The title, and how the sheet closes, stay put while the groups scroll.
    Item {
      id: header
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: overlay.inset
      height: title.implicitHeight
      Text {
        id: title
        anchors.left: parent.left
        textFormat: Text.PlainText
        text: "Keyboard shortcuts"
        color: overlay.foreground
        font.family: overlay.fontFamily
        font.pixelSize: Math.round(overlay.bodySize * 1.3)
        font.bold: true
      }
      Text {
        anchors.right: parent.right
        anchors.baseline: title.baseline
        textFormat: Text.PlainText
        text: "Esc closes"
        color: overlay.dim
        font.family: overlay.fontFamily
        font.pixelSize: overlay.bodySize
      }
    }

    Flickable {
      id: flick
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: header.bottom
      anchors.bottom: parent.bottom
      anchors.leftMargin: overlay.inset
      anchors.rightMargin: overlay.inset * 0.5
      anchors.topMargin: overlay.inset * 0.8
      anchors.bottomMargin: overlay.inset
      contentWidth: width
      contentHeight: list.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      flickableDirection: Flickable.VerticalFlick
      interactive: contentHeight > height
      WheelGlide { flickable: flick; motion: overlay.motion }
      ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

      Column {
        id: list
        // The caps end where the title's right side does; the scroll bar
        // has the margin beyond them.
        width: flick.width - overlay.inset * 0.5
        spacing: Math.round(overlay.bodySize * 1.4)

        Repeater {
          id: groupRepeater
          model: overlay.groups
          Column {
            id: group
            required property var modelData
            required property int index
            width: list.width
            spacing: overlay.rowGap

            Text {
              bottomPadding: Math.round(overlay.bodySize * 0.15)
              textFormat: Text.PlainText
              text: String(group.modelData.group).toUpperCase()
              color: overlay.dim
              font.family: overlay.fontFamily
              font.pixelSize: Style.font.bodySmall
              font.letterSpacing: Math.max(1, Math.round(overlay.bodySize * 0.15))
            }

            Repeater {
              model: group.modelData.items
              RowLayout {
                id: keyLine
                required property var modelData
                width: group.width
                spacing: overlay.inset
                Text {
                  Layout.fillWidth: true
                  Layout.alignment: Qt.AlignVCenter
                  textFormat: Text.PlainText
                  text: keyLine.modelData.label
                  color: overlay.foreground
                  font.family: overlay.fontFamily
                  font.pixelSize: overlay.bodySize
                  wrapMode: Text.WordWrap
                }
                Row {
                  Layout.alignment: Qt.AlignVCenter | Qt.AlignRight
                  spacing: Math.round(overlay.bodySize * 0.4)
                  Repeater {
                    model: keyLine.modelData.tokens
                    Item {
                      id: token
                      required property var modelData
                      width: token.modelData.sep ? sepText.implicitWidth : cap.width
                      height: cap.height
                      KeyCap {
                        id: cap
                        visible: !token.modelData.sep
                        label: token.modelData.text
                        foreground: overlay.foreground
                        fontFamily: overlay.fontFamily
                        fontSize: overlay.bodySize
                        padX: overlay.capPadX
                        padY: overlay.capPadY
                      }
                      Text {
                        id: sepText
                        visible: token.modelData.sep
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: "/"
                        color: overlay.dim
                        font.family: overlay.fontFamily
                        font.pixelSize: overlay.bodySize
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  // Brings the group the keys are on to the top of the scroll, as far as the
  // list goes. Opening, it is placed at once; after that it glides.
  function follow() {
    if (!shown) return
    var g = groupRepeater.itemAt(cursor)
    if (!g) return
    var maxY = Math.max(0, flick.contentHeight - flick.height)
    var to = Math.max(0, Math.min(maxY, g.y))
    if (Math.abs(to - flick.contentY) < 0.5) return
    glideY.stop()
    if (!animate) { flick.contentY = to; return }
    glideY.from = flick.contentY
    glideY.to = to
    glideY.start()
  }
  onCursorChanged: Qt.callLater(follow)
  onShownChanged: Qt.callLater(follow)
  NumberAnimation { id: glideY; target: flick; property: "contentY"; duration: Model.MOTION.inMs * overlay.motion; easing.type: Easing.OutCubic }
}
