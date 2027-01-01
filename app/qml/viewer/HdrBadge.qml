import QtQuick

/*
 * HdrBadge —— 视频画面右上角的 HDR 提示标（QML 自绘，不引用外部图片）。
 *
 * 圆角矩形 + 细描边 + 粗体「HDR」字样，半透明深底压在视频画面上不抢眼，
 * 但亮暗画面都清晰可辨。切到 HDR 视频时出现并保持 3 秒，随后淡出；
 * 每次切换当前视频（trigger 变化）都会重新计时。
 *
 * 用法：与 VideoOutput 放在同一父项里，传入 video: videoOut；
 * 位置按 VideoOutput.contentRect（实际画面矩形）右上角对齐，留出 margin。
 */
Item {
    id: root

    property var video: null
    property bool active: false
    //: 切换触发键（如当前媒体 id）：变化时若仍在显示 HDR 视频则重新计时
    property var trigger: null
    property real margin: 16
    property int holdMs: 3000
    property string label: "HDR"

    //: 视频画面实际显示矩形（VideoOutput 本地坐标；未出帧时退回整个控件）
    readonly property rect screenRect: {
        if (!video)
            return Qt.rect(0, 0, 0, 0)
        const cr = video.contentRect
        if (cr && cr.width > 1 && cr.height > 1)
            return Qt.rect(cr.x, cr.y, cr.width, cr.height)
        return Qt.rect(0, 0, video.width, video.height)
    }
    readonly property bool ready: !!active && !!video && video.visible
                                  && screenRect.width > 1 && screenRect.height > 1

    visible: opacity > 0.001
    width: pill.width
    height: pill.height
    x: (video ? video.x : 0) + screenRect.x + screenRect.width - width - margin
    y: (video ? video.y : 0) + screenRect.y + margin
    z: 24
    opacity: 0

    Rectangle {
        id: pill
        width: mark.implicitWidth + 20
        height: 26
        radius: 7
        color: "#59000000"
        border.width: 1
        border.color: "#b8ffffff"

        Text {
            id: mark
            anchors.centerIn: parent
            text: root.label
            color: "#f5ffffff"
            font.pixelSize: 12
            font.bold: true
            font.letterSpacing: 1.4
        }
    }

    Timer {
        id: holdTimer
        interval: root.holdMs
        onTriggered: fadeOut.restart()
    }

    NumberAnimation {
        id: fadeOut
        target: root
        property: "opacity"
        to: 0
        duration: 420
        easing.type: Easing.InOutQuad
    }

    function clear() {
        holdTimer.stop()
        fadeOut.stop()
        root.opacity = 0
    }

    function flash() {
        if (!ready)
            return
        fadeOut.stop()
        root.opacity = 1
        holdTimer.restart()
    }

    onReadyChanged: ready ? flash() : clear()
    onTriggerChanged: if (ready) flash()
    onActiveChanged: if (!active) clear()
}
