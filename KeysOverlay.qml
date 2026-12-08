import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Ui
import "Model.js" as Model

// The Keys overlay (#352): every key the panel answers to, over the page the
// user is on, so a key can be tried on the page while the list stays in reach.
// It reads as Omarchy's own shortcut sheets: a title with how it closes, then
// each line's description on the left and its keys as caps on the right, "/"
// between alternatives (Model.keyTokens). Each group is a folding section
// (FoldToggle, FoldBody) with an Open that goes to the group's place. One
// group is unfolded at a time: the one holding the cursor. Its surface is
// Omarchy's popups background, so it follows the theme's transparency.
//
// Presentation only: Panel.qml owns what is shown, where the cursor is and
// the navigation, and the keys (Shift+J / Shift+K, Shift+O, ? and Esc).
BorderSurface {
  id: card

  property var groups: []
  property bool shown: false
  // The group holding the cursor, and the one unfolded (-1: all folded).
  property int cursor: 0
  property int unfolded: 0
  property real motion: 1
  property bool animate: true
  property color foreground: Color.foreground
  property color panelBackground: Color.background
  property string fontFamily: Style.font.family
  readonly property color dim: Qt.darker(foreground, 1.55)

  signal groupClicked(int index)
  signal openRequested(int index)

  radius: Style.cornerRadius
  color: panelBackground
  borderSpec: Border.controlSpec("focus", foreground, Color.accent)
  opacity: shown ? 1 : 0
  visible: opacity > 0.01
  Behavior on opacity { NumberAnimation { duration: (card.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * card.motion; easing.type: Easing.OutCubic } }

  readonly property real inset: Style.space(10)
  readonly property real headGap: Style.space(6)
  height: Math.min(title.implicitHeight + headGap + list.implicitHeight + 2 * inset, parent ? parent.height * 0.62 : 0)

  // A click on the card is the card's: the page under it takes none.
  MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

  // Keeps the group holding the cursor in view, unfolded: whole when it fits,
  // else from its header (#738). It is found by its index and measured where
  // the folds end, so it works while the card is still fading in (a hidden
  // header holds no cursor) and while the groups fold. Opening, the list is
  // placed at once; after that it glides.
  function follow() {
    if (!flick || !shown) return
    var y = 0, top = -1, bottom = 0
    for (var i = 0; i < groupRepeater.count; i++) {
      var g = groupRepeater.itemAt(i)
      if (!g) return
      if (i === card.cursor) { top = y; bottom = y + g.finalHeight }
      y += g.finalHeight + list.spacing
    }
    if (top < 0) return
    var maxY = Math.max(0, y - list.spacing - flick.height)
    var margin = Style.space(4)
    var to = flick.contentY
    if (bottom - top + 2 * margin > flick.height || top < to) to = top - margin
    else if (bottom > to + flick.height) to = bottom + margin - flick.height
    to = Math.max(0, Math.min(maxY, to))
    if (Math.abs(to - flick.contentY) < 0.5) return
    glideY.stop()
    if (!card.animate) { flick.contentY = to; return }
    glideY.from = flick.contentY
    glideY.to = to
    glideY.start()
  }
  onCursorChanged: Qt.callLater(follow)
  onUnfoldedChanged: Qt.callLater(follow)
  onShownChanged: Qt.callLater(follow)
  onVisibleChanged: Qt.callLater(follow)
  // The card taking its height (it opens, the panel resizes); a fold under
  // way already glides to where it ends.
  onHeightChanged: if (!glideY.running) Qt.callLater(follow)
  NumberAnimation { id: glideY; target: flick; property: "contentY"; duration: Model.MOTION.inMs * card.motion; easing.type: Easing.OutCubic }

  // The title, and how the overlay closes, stay put while the groups scroll.
  Text {
    id: title
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.leftMargin: card.inset
    anchors.topMargin: card.inset
    textFormat: Text.PlainText
    text: "Keyboard shortcuts"
    color: card.foreground
    font.family: card.fontFamily
    font.pixelSize: Style.font.body
    font.bold: true
  }
  Text {
    anchors.right: parent.right
    anchors.rightMargin: card.inset
    anchors.baseline: title.baseline
    textFormat: Text.PlainText
    text: "Esc closes"
    color: card.dim
    font.family: card.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  Flickable {
    id: flick
    anchors.fill: parent
    anchors.margins: card.inset
    anchors.topMargin: card.inset + title.implicitHeight + card.headGap
    contentWidth: width
    contentHeight: list.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    flickableDirection: Flickable.VerticalFlick
    interactive: contentHeight > height
    WheelGlide { flickable: flick; motion: card.motion }
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    // The overlay's own keyboard cursor, drawn once behind its groups.
    CursorGlide {
      id: cursorGlide
      shown: card.shown
      motion: card.motion
      foreground: card.foreground
    }

    Column {
      id: list
      width: flick.width - Style.space(10)
      spacing: Style.space(4)

      Repeater {
        id: groupRepeater
        model: card.groups
        Column {
          id: group
          required property var modelData
          required property int index
          readonly property bool open: card.unfolded === group.index
          // Its height once its fold has ended.
          readonly property real finalHeight: head.height + (open ? spacing + body.fullHeight : 0)
          width: list.width
          spacing: Style.space(2)

          Item {
            id: head
            width: group.width
            height: foldHead.implicitHeight
            CursorStop { here: card.cursor === group.index; glide: cursorGlide }
            RowLayout {
              anchors.fill: parent
              spacing: Style.space(4)
              FoldToggle {
                id: foldHead
                Layout.fillWidth: true
                title: String(group.modelData.group).toUpperCase()
                summary: group.modelData.summary
                folded: !group.open
                foreground: card.foreground
                fontFamily: card.fontFamily
                motion: card.motion
                animate: card.animate
                onToggled: card.groupClicked(group.index)
              }
              Button {
                visible: !!group.modelData.place
                Layout.alignment: Qt.AlignVCenter
                Layout.preferredHeight: foldHead.headerHeight
                verticalPadding: 0
                text: "Open"
                tooltipText: Model.keyTip(Model.keysOpenLabel(group.modelData.group), "keysOpen")
                foreground: card.foreground
                fontFamily: card.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: card.openRequested(group.index)
              }
            }
          }

          FoldBody {
            id: body
            open: group.open
            motion: card.motion
            animate: card.animate
            spacing: Style.space(4)
            Repeater {
              model: group.modelData.items
              RowLayout {
                id: keyLine
                required property var modelData
                width: group.width
                spacing: Style.space(10)
                Text {
                  Layout.fillWidth: true
                  Layout.alignment: Qt.AlignVCenter
                  Layout.leftMargin: Style.space(10)
                  textFormat: Text.PlainText
                  text: keyLine.modelData.label
                  color: card.foreground
                  font.family: card.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                }
                Row {
                  Layout.alignment: Qt.AlignVCenter | Qt.AlignRight
                  spacing: Style.space(3)
                  Repeater {
                    model: keyLine.modelData.tokens
                    Item {
                      id: token
                      required property var modelData
                      width: token.modelData.sep ? sepText.implicitWidth + Style.space(4) : cap.width
                      height: cap.height
                      KeyCap {
                        id: cap
                        visible: !token.modelData.sep
                        label: token.modelData.text
                        foreground: card.foreground
                        fontFamily: card.fontFamily
                      }
                      Text {
                        id: sepText
                        visible: token.modelData.sep
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: "/"
                        color: card.dim
                        font.family: card.fontFamily
                        font.pixelSize: Style.font.caption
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
