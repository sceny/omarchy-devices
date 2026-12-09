import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "Model.js" as Model

// The Keys overlay (#352, #761): the keys the panel answers to on the page
// the user is on (Model.KEYS_PAGES), drawn as Omarchy's own shortcut sheets:
// a title with how it closes, then each group's name in muted capitals, each
// line's description on the left and its keys as caps on the right, "/"
// between alternatives (Model.keyTokens). Only the group holding the cursor
// is open (FoldBody); the others are their name alone, and a click on one
// opens it. The title stays put while the groups scroll under it.
//
// It is a card of its own floating over the page, as Omarchy's sheet floats
// over its app: the page stays where it is, dimmed under Omarchy's scrim
// (Panel.qml), and the card is Omarchy's own popup surface, so the theme's
// opaque, see-through or glossy choice shows on it as on Omarchy's sheets.
// Presentation only: Panel.qml owns what is shown, which group the keys are
// on, where the card sits and how big (at most sheetWidth wide and this
// item's implicitHeight tall) and the keys (Shift+J / Shift+K, ? and Esc).
BorderSurface {
  id: overlay

  property var groups: []
  property bool shown: false
  // The group the keys are on: the one open, the others folded to their name.
  property int cursor: 0
  property real motion: 1
  property bool animate: true
  property color foreground: Color.foreground
  property string fontFamily: Style.font.family
  readonly property color dim: Qt.darker(foreground, 1.55)

  signal groupClicked(int index)

  opacity: shown ? 1 : 0
  visible: opacity > 0.01
  Behavior on opacity { NumberAnimation { duration: (overlay.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * overlay.motion; easing.type: Easing.OutCubic } }

  readonly property int bodySize: Style.font.body
  readonly property real inset: Math.round(bodySize * 1.2)
  // A cap is as tall as a line of text with a little room, as in Omarchy's sheets.
  readonly property real capPadY: Math.round(bodySize * 0.5)
  readonly property real capPadX: Math.round(bodySize * 0.9)
  readonly property real rowGap: Math.round(bodySize * 0.55)
  readonly property real groupGap: Math.round(bodySize * 0.5)
  readonly property real labelPad: Math.round(bodySize * 0.35)
  readonly property real headGap: Math.round(bodySize * 1.1)
  // The list's height with its longest group open.
  readonly property real steadyHeight: {
    var h = 0, most = 0, n = groupRepeater.count
    for (var i = 0; i < n; i++) {
      var g = groupRepeater.itemAt(i)
      if (!g) continue
      h += g.labelHeight
      most = Math.max(most, g.bodyHeight)
    }
    return n > 0 ? h + (n - 1) * groupGap + rowGap + most : 0
  }
  // The card fits this: as tall as the list with its longest group open, so
  // it holds still while one group folds and the next opens.
  implicitHeight: Math.round(inset * 2 + header.height + headGap + steadyHeight)
  // As wide as Omarchy's sheets read at the body size, when the panel has it.
  readonly property real sheetWidth: Math.round(bodySize * 52)

  // A click, a hover or the wheel on the card is the card's: the page under
  // it takes none.
  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.AllButtons
    onWheel: function(wheel) { wheel.accepted = true }
  }

  Item {
    id: sheet
    anchors.fill: parent

    // The title, and how the overlay closes, stay put while the groups scroll.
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
      anchors.topMargin: overlay.headGap
      anchors.bottomMargin: overlay.inset
      contentWidth: width
      contentHeight: list.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      flickableDirection: Flickable.VerticalFlick
      interactive: contentHeight > height
      WheelGlide { flickable: flick; motion: overlay.motion }
      ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

      // The sheet's own keyboard cursor, drawn once behind the group names.
      CursorGlide {
        id: cursorGlide
        shown: overlay.shown
        motion: overlay.motion
        foreground: overlay.foreground
      }

      Column {
        id: list
        // The caps end where the title's right side does; the scroll bar
        // has the margin beyond them.
        width: flick.width - overlay.inset * 0.5
        spacing: overlay.groupGap

        Repeater {
          id: groupRepeater
          model: overlay.groups
          Column {
            id: group
            required property var modelData
            required property int index
            readonly property bool open: overlay.cursor === group.index
            readonly property real labelHeight: head.height
            readonly property real bodyHeight: body.fullHeight
            // Its height once its fold has ended.
            readonly property real finalHeight: head.height + (open ? spacing + body.fullHeight : 0)
            width: list.width
            spacing: overlay.rowGap

            // The group's name alone, in muted capitals: a click opens it.
            Item {
              id: head
              width: group.width
              height: label.implicitHeight + 2 * overlay.labelPad
              CursorStop { here: group.open; glide: cursorGlide }
              Text {
                id: label
                anchors.left: parent.left
                anchors.leftMargin: overlay.labelPad
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: String(group.modelData.group).toUpperCase()
                color: overlay.dim
                font.family: overlay.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.letterSpacing: Math.max(1, Math.round(overlay.bodySize * 0.15))
              }
              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: overlay.groupClicked(group.index)
              }
            }

            FoldBody {
              id: body
              open: group.open
              motion: overlay.motion
              animate: overlay.animate
              spacing: overlay.rowGap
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
                    Layout.leftMargin: overlay.labelPad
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
  }

  // Keeps the open group in view: whole when it fits, else from its name. It
  // is measured where the folds end, so it works while one group folds and
  // the next opens. Opening, the list is placed at once; after that it glides.
  function follow() {
    if (!shown) return
    var y = 0, top = -1, bottom = 0
    for (var i = 0; i < groupRepeater.count; i++) {
      var g = groupRepeater.itemAt(i)
      if (!g) return
      if (i === cursor) { top = y; bottom = y + g.finalHeight }
      y += g.finalHeight + list.spacing
    }
    if (top < 0) return
    var maxY = Math.max(0, y - list.spacing - flick.height)
    var to = flick.contentY
    if (bottom - top > flick.height || top < to) to = top
    else if (bottom > to + flick.height) to = bottom - flick.height
    to = Math.max(0, Math.min(maxY, to))
    if (Math.abs(to - flick.contentY) < 0.5) return
    glideY.stop()
    if (!animate) { flick.contentY = to; return }
    glideY.from = flick.contentY
    glideY.to = to
    glideY.start()
  }
  onCursorChanged: Qt.callLater(follow)
  onGroupsChanged: Qt.callLater(follow)
  onShownChanged: Qt.callLater(follow)
  NumberAnimation { id: glideY; target: flick; property: "contentY"; duration: Model.MOTION.inMs * overlay.motion; easing.type: Easing.OutCubic }
}
