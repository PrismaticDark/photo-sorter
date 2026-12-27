import QtQuick
import QtQuick.Controls
Rectangle {
    id: b
    property string label
    property string icon
    property string tip
    property bool active: false
    property bool solid: false
    property bool chip: false
    property color tone: solid ? "white" : active ? ui.blue : ui.ink
    property int px: 13
    property int glyph: 17
    property bool bold: solid
    signal hit()
    width: label ? caption.implicitWidth+(icon?glyph+5:0)+22 : 32
    height: 32
    radius: chip ? height/2 : 9
    color: solid ? ui.solidBlue : active ? ui.tint : mouse.containsMouse ? ui.hover : "transparent"
    opacity: enabled ? 1 : 0.49
    // 主题切换时文字颜色立即变化，背景若再做 115ms 颜色动画会出现「白字压浅底」的过渡帧，
    // 因此按钮底色改为即时切换；悬停/按下的反馈由下方高光层负责。
    Rectangle {
        anchors.fill:parent
        radius:b.radius
        color:ui.dark ? "#20ffffff" : "#1206346b"
        opacity: mouse.pressed ? 1 : mouse.containsMouse ? 0.48 : 0
        Behavior on opacity { NumberAnimation {duration:120} }
    }
    Row {
        id: line
        scale: mouse.pressed ? 0.86 : mouse.containsMouse ? 1.042 : 1
        Behavior on scale {
            NumberAnimation {
                duration: mouse.pressed ? 65 : 315
                easing.type: mouse.pressed ? Easing.OutCubic : Easing.OutBack
                easing.overshoot: 2.4
            }
        }
        spacing: 5
        anchors.centerIn: parent
        Ico { visible: !!b.icon; icon: b.icon; tint: b.tone; width: b.glyph; anchors.verticalCenter: parent.verticalCenter }
        Txt { id:caption; text: b.label; width: Math.min(implicitWidth, Math.max(0,b.width-8-(b.icon?b.glyph+5:0))); visible: !!text; font.pixelSize: b.px; font.bold: b.bold; color: b.tone; anchors.verticalCenter: parent.verticalCenter }
    }
    MouseArea { id: mouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: b.hit() }
    ToolTip.visible: tip && mouse.containsMouse && !mouse.pressed
    ToolTip.text: tip
    ToolTip.delay: 450
    Accessible.name: label || tip
    Accessible.role: Accessible.Button
}
