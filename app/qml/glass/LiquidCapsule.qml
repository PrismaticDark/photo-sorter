import QtQuick
import glass

// 只采样独立的内容层。前景图标、文字不经过离屏纹理或折射。
Item {
    id: root
    required property Item backdrop
    // 照片中的细节保持清晰，只减弱位于按钮下方的文件名。
    property real legibility: 0
    property real captionPitch: 0
    property real captionOffset: 0
    property real captionHeight: 0
    property real hoverAmount: hover.hovered ? 1 : 0
    property real pressAmount: press.pressed ? 1 : 0
    property real lightX: hover.hovered ? hover.point.position.x : width / 2
    readonly property bool useShader: GraphicsInfo.api !== GraphicsInfo.Software
                                      && glass.status !== ShaderEffect.Error
    Behavior on hoverAmount { NumberAnimation { duration: 180 } }
    Behavior on pressAmount { NumberAnimation { duration: 100 } }
    Behavior on lightX { SmoothedAnimation { velocity: 2400; duration: 110 } }

    HoverHandler { id: hover }
    TapHandler { id: press }
    // 挡住按钮之间空隙的点击，避免误选下层照片。
    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

    ShaderEffectSource {
        id: capture
        visible: false
        sourceItem: root.visible && root.useShader ? root.backdrop : null
        sourceRect: {
            if (!sourceItem) return Qt.rect(0, 0, 1, 1)
            // mapToItem 本身不订阅位置变化，显式跟踪两端的几何。
            return (root.x, root.y, root.scale, sourceItem.x, sourceItem.y, sourceItem.width, sourceItem.height,
                    root.mapToItem(sourceItem, 0, 0, root.width, root.height))
        }
        smooth: true
    }
    ShaderEffect {
        id: glass
        visible: root.useShader
        anchors.fill: parent
        anchors.margins: -18
        fragmentShader: "shaders/LiquidCapsule.frag.qsb"
        property var source: capture
        property vector2d size: Qt.vector2d(width, height)
        property vector2d body: Qt.vector2d(root.width, root.height)
        property color base: Tokens.bg
        property real dark: Tokens.dark ? 1 : 0
        property real lightX: root.lightX
        property real hover: root.hoverAmount
        property real press: root.pressAmount
        property real legibility: root.legibility
        property vector3d captions: Qt.vector3d(root.captionPitch, root.captionOffset, root.captionHeight)
        onStatusChanged: if (status === ShaderEffect.Error) console.warn(log)
    }
    Rectangle {
        visible: !root.useShader
        anchors.fill: parent
        radius: height / 2
        border.color: Tokens.dark ? "#65ffffff" : "#f5ffffff"
        gradient: Gradient {
            GradientStop { position: 0; color: Tokens.dark ? "#d9434955" : "#eaffffff" }
            GradientStop { position: 0.55; color: Tokens.dark ? "#c51b1f27" : "#cdeef3fb" }
            GradientStop { position: 1; color: Tokens.dark ? "#d12c333d" : "#ddffffff" }
        }
    }
}
