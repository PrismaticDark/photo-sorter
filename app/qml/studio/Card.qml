import QtQuick
import QtQuick.Controls
import QtQuick.Effects
Rectangle {
    radius: 18
    color: ui.panel
    border.color: ui.outline
    border.width: 1
    RectangularShadow {
        anchors.fill: parent
        z: -1
        radius: parent.radius
        offset: Qt.vector2d(0,10)
        blur: 34
        spread: 0
        color: ui.dark ? "#45000000" : "#21112339"
    }
}
