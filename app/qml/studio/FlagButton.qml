import QtQuick

PillButton {
    required property string flag
    readonly property bool pick: flag === "pick"
    icon: pick ? "checkmark" : "dismiss"
    solid: active
    bold: true
    tone: active ? "white" : pick ? ui.success : ui.danger
    color: active ? (pick ? "#00663f" : "#ac2033") : Qt.alpha(tone, .16)
    border.width: active ? 1 : 0
    border.color: "#66ffffff"
    Accessible.checkable: true
    Accessible.checked: active
}
