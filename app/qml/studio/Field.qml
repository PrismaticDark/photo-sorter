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
        color: input.activeFocus ? ui.panel : ui.subtle
        radius: 8
        border.color: input.activeFocus ? ui.blue : ui.outline
        border.width: input.activeFocus ? 2 : 1
    }
    Ico { x: 10; anchors.verticalCenter: parent.verticalCenter; visible: input.search; icon: "search"; tint: ui.muted; width: 14 }
}
