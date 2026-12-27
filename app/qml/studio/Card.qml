import QtQuick
import QtQuick.Controls
import QtQuick.Effects
Rectangle {
    radius: 16
    color: ui.panel
    border.color: ui.line
    border.width: 0.7
    RectangularShadow {
        anchors.fill: parent
        z: -1
        radius: parent.radius
        offset: Qt.vector2d(0,5)
        blur: 19
        spread: 0
        color: ui.dark ? "#45000000" : "#16000000"
    }
}
