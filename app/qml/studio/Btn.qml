import QtQuick
import QtQuick.Controls
import glass
Rectangle {
    id: b
    property Item capsule: null
    property bool gold: false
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
    readonly property bool keyboardButton: true
    activeFocusOnTab: enabled && visible
    Keys.onPressed: e=>{
        if([Qt.Key_Space,Qt.Key_Return,Qt.Key_Enter].includes(e.key)){
            e.accepted=true
            if(!e.isAutoRepeat){ press.pulse(); b.hit() }
        }
    }
    signal hit()
    readonly property real implicitLabelWidth: label ? caption.implicitWidth+(icon?glyph+6:0)+22 : 32
    width: implicitLabelWidth
    height: 32
    radius: Math.min(height/2,chip ? 12 : 8)
    color: solid ? ui.solidBlue : active ? (capsule ? Qt.alpha(ui.blue,.17) : ui.tint) : mouse.containsMouse ? (capsule ? Qt.alpha(ui.blue,.09) : ui.hover) : "transparent"
    opacity: enabled ? 1 : 0.49
    Behavior on opacity { NumberAnimation { duration: 135; easing.type: Easing.OutCubic } }
    PressMotion {
        id: press
        down: mouse.pressed
        strength: Math.min(.105, 4.8 / Math.max(1, b.width))
    }
    scale: press.scale
    Rectangle {
        anchors.fill:parent;radius:b.radius;color:"transparent";border.color:ui.blue;border.width:2
        visible:b.activeFocus
    }
    // 主题切换时文字颜色立即变化，背景若再做 115ms 颜色动画会出现「白字压浅底」的过渡帧，
    // 因此按钮底色改为即时切换；悬停/按下的反馈由下方高光层负责。
    Rectangle {
        anchors.fill:parent
        radius:b.radius
        color:ui.dark ? "#20ffffff" : "#1206346b"
        property real glow: mouse.containsMouse ? .48 : 0
        Behavior on glow { NumberAnimation {duration:145; easing.type:Easing.OutCubic} }
        opacity: Math.max(glow, press.depth)
        scale: .86 + .14 * Math.min(1, opacity * 2.1)
    }
    Row {
        id: line
        layer.enabled: !!(b.capsule && b.capsule.liquidTexture && !b.solid)
        layer.effect: LiquidInk {
            subject: line
            host: b.capsule
            role: b.gold ? 4 : Qt.colorEqual(b.tone,ui.success) ? 1
                : Qt.colorEqual(b.tone,ui.danger) ? 2 : b.active ? 3 : 0
        }
        scale: 1 - press.depth * .035
        spacing: 6
        anchors.centerIn: parent
        Ico { visible: !!b.icon; icon: b.icon; tint: b.tone; width: b.glyph; anchors.verticalCenter: parent.verticalCenter }
        Txt { id:caption; text: b.label; width: Math.min(implicitWidth, Math.max(0,b.width-8-(b.icon?b.glyph+5:0))); visible: !!text; font.pixelSize: b.px; font.bold: b.bold; color: b.tone; anchors.verticalCenter: parent.verticalCenter }
    }
    MouseArea { id: mouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
        scale: 1 / b.scale
        onClicked:{ if(!ui.modal)ui.focusStage(); b.hit() } }
    ToolTip.visible: !!tip && mouse.containsMouse && !mouse.pressed
    ToolTip.text: tip
    ToolTip.delay: 450
    Accessible.name: label || tip
    Accessible.role: Accessible.Button
    Accessible.onPressAction: if(enabled){ press.pulse(); hit() }
}
