import QtQuick
import QtQuick.Effects

Item {
    id: frame
    property real radius: 7
    default property alias images: holder.data

    Rectangle {
        id: mask
        anchors.fill: parent
        radius: frame.radius
        visible: false
        layer.enabled: holder.layer.enabled
    }
    Item {
        id: holder
        anchors.fill: parent
        layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software && width > 0 && height > 0
        layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: mask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 0.2
        }
    }
}
