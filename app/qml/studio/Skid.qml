import QtQuick
import QtQuick.Controls
Slider {
    id: s
    implicitHeight: 26
    background: Rectangle {
        x: s.leftPadding; width: s.availableWidth
        y: (s.height-height)/2; height: 3; radius: 1.5
        color: ui.dark ? "#48484d" : "#dcdde4"
        Rectangle { width: s.visualPosition*parent.width; height: 3; radius: 1.5; color: ui.blue }
    }
    handle: Rectangle {
        x: s.leftPadding+s.visualPosition*(s.availableWidth-width)
        y: (s.height-height)/2
        scale: s.pressed ? 1.24 : s.hovered ? 1.09 : 1
        Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack } }
        width: 16; height: width; radius: 8; color: "white"; border.color: "#36000000"
    }
}
