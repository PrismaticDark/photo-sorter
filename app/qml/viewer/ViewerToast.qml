import QtQuick
import glass

/*
 * ViewerToast —— 轻提示条。
 *
 * 使用主题感知的表面色与高对比度边框，在浅色与深色主题下都清晰可读。
 * 每次 seq 递增都会重新触发显示并重置 1.6 秒自动隐藏计时器；
 * 出现时从下方 14px 滑入并淡入，消失时反向滑出，不再硬切。
 */
Item {
    id: root

    property string message: ""
    property int seq: 0
    property Item backdrop: null
    readonly property real textWidth: label.implicitWidth

    property bool showing: false

    function _trigger() {
        if (root.message === "") {
            root.showing = false;
            hideTimer.stop();
            return;
        }
        root.showing = true;
        hideTimer.restart();
    }

    onMessageChanged: _trigger()
    onSeqChanged: _trigger()

    visible: showing || opacity > 0.01
    opacity: showing ? 1.0 : 0.0
    scale: showing ? 1.0 : 0.96
    transformOrigin: Item.Bottom

    Behavior on opacity {
        NumberAnimation {
            duration: root.showing ? Tokens.durEnter : Tokens.durExit
            easing.type: Easing.BezierSpline
            easing.bezierCurve: root.showing ? Tokens.easeOut : Tokens.easeExit
        }
    }
    Behavior on scale {
        NumberAnimation {
            duration: root.showing ? Tokens.durEnter : Tokens.durExit
            easing.type: Easing.BezierSpline
            easing.bezierCurve: root.showing ? Tokens.easeSettle : Tokens.easeExit
        }
    }

    transform: Translate {
        y: root.showing ? 0 : 16
        Behavior on y {
            NumberAnimation {
                duration: root.showing ? Tokens.durEnter : Tokens.durExit
                easing.type: Easing.BezierSpline
                easing.bezierCurve: root.showing ? Tokens.easeSettle : Tokens.easeExit
            }
        }
    }

    Timer {
        id: hideTimer
        interval: 1600
        onTriggered: root.showing = false
    }

    Rectangle {
        anchors.fill: parent
        radius: Tokens.radiusL
        color: Tokens.surface
        border.width: 1
        border.color: Tokens.separatorStrong
        opacity: 0.96
    }

    Text {
        id: label
        anchors.centerIn: parent
        text: root.message
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontBody
        font.weight: Font.Medium
        color: Tokens.textPrimary
    }
}