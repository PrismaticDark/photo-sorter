import QtQuick
import QtQuick.Controls
TextField {
    id: input
    property bool search: false
    color: ui.ink
    font.family: "Microsoft YaHei UI"
    font.pixelSize: 13
    placeholderTextColor: ui.muted
    leftPadding: search ? 32 : 10
    height: 30
    selectByMouse: true
    background: Rectangle {
        color: ui.tile
        radius: input.search ? 15 : 9
        border.color: input.activeFocus ? ui.blue : "transparent"
        border.width: 1.5
    }
    Ico { x: 10; anchors.verticalCenter: parent.verticalCenter; visible: input.search; icon: "search"; tint: ui.muted; width: 14 }
}
