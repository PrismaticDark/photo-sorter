import QtQuick
import glass

// Foreground uses undistorted coordinates, independently of refraction.
Item {
    id: root
    required property Item backdrop
    // 照片中的细节保持清晰，只减弱位于按钮下方的文件名。
    readonly property real clarity: Tokens.glassClarity / 100
    property real captionPitch: 0
    property real captionOffset: 0
    property real captionHeight: 0
    property real hoverAmount: hover.hovered ? 1 : 0
    property real pressAmount: press.pressed ? 1 : 0
    // Hold the last position during fade-out, including when leaving at a corner.
    property real lightX: width / 2
    property real lightY: height / 2
    readonly property bool useShader: GraphicsInfo.api !== GraphicsInfo.Software
                                      && glass.status !== ShaderEffect.Error
    Behavior on hoverAmount { NumberAnimation { duration: hover.hovered ? 145 : 260; easing.type: Easing.OutCubic } }
    Behavior on pressAmount { NumberAnimation { duration: 100 } }
    Behavior on lightX { enabled: root.hoverAmount > 0; SmoothedAnimation { velocity: 3200; duration: 85 } }
    Behavior on lightY { enabled: root.hoverAmount > 0; SmoothedAnimation { velocity: 1600; duration: 85 } }

    // Only the optical layer is shared. Controls keep their own fills and hit areas.
    readonly property Item liquidTexture: useShader ? glass : null
    HoverHandler {
        id: hover
        function track() {
            if (!hovered) return
            root.lightX = point.position.x
            root.lightY = point.position.y
        }
        onHoveredChanged: track()
        onPointChanged: track()
    }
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
        layer.enabled: root.useShader
        layer.smooth: true
        property vector2d size: Qt.vector2d(width, height)
        property vector2d body: Qt.vector2d(root.width, root.height)
        property color base: Tokens.bg
        property real dark: Tokens.dark ? 1 : 0
        property vector2d light: Qt.vector2d(root.lightX, root.lightY)
        property real hover: root.hoverAmount
        property real press: root.pressAmount
        property real clarity: root.clarity
        property vector3d captions: Qt.vector3d(root.captionPitch, root.captionOffset, root.captionHeight)
        onStatusChanged: if (status === ShaderEffect.Error) console.warn(log)
    }
    // Software renderer: uniform tint without a painted rim.
    Item {
        visible: !root.useShader
        anchors.fill: parent
        Repeater {
            model: root.useShader ? 0 : 4
            Rectangle {
                required property int index
                anchors.fill: parent
                anchors.margins: -1-index*2
                anchors.topMargin: 2-index*2
                anchors.bottomMargin: -4-index*2
                radius: height/2
                color: Tokens.dark ? "#08000000" : "#04213450"
            }
        }
        Rectangle {
            anchors.fill: parent
            radius: height/2
            readonly property real density: Math.pow(1-root.clarity, 1.75)
            color: Qt.alpha(Tokens.dark ? "#485266" : "#d1deec",
                            density+(1-density)*(Tokens.dark ? .84 : .82))
        }
        Canvas {
            anchors.fill: parent
            visible: !root.useShader && root.hoverAmount > 0
            opacity: root.hoverAmount
            readonly property real cx: root.lightX
            readonly property real cy: root.lightY
            onCxChanged: if (visible) requestPaint()
            onCyChanged: if (visible) requestPaint()
            onVisibleChanged: if (visible) requestPaint()
            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                const r = height/2
                const glow = ctx.createRadialGradient(cx, cy, 0, cx, cy, Math.min(128, width*.95))
                glow.addColorStop(0, "#64deefff")
                glow.addColorStop(1, "#00deefff")
                ctx.fillStyle = glow
                ctx.beginPath()
                ctx.roundedRect(0, 0, width, height, r, r)
                ctx.fill()
            }
        }
    }
}
