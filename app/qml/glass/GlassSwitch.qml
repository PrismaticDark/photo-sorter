import QtQuick
import glass

/*
 * GlassSwitch —— Apple 风格开关。
 *
 * 轨道 44x26，滑块 22。关闭态用中性填充，开启态用强调色。
 * 点击区域（52x32）比视觉略大，方便点。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property bool checked: false
    property Item backdrop: null

    signal toggled(bool checked)

    readonly property real trackWidth: 44
    readonly property real trackHeight: 26
    readonly property real knobSize: 22

    implicitWidth: 52
    implicitHeight: 32

    opacity: enabled ? 1 : 0.4

    // ------------------------------------------------------------------
    // 轨道
    // ------------------------------------------------------------------
    Rectangle {
        id: track
        anchors.centerIn: parent
        width: root.trackWidth
        height: root.trackHeight
        radius: root.trackHeight / 2
        color: root.checked ? Tokens.accent : Tokens.fill
        border.width: root.checked ? 0 : 1
        border.color: Tokens.separatorStrong
        Behavior on color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.InOutCubic }
        }
    }

    // ------------------------------------------------------------------
    // 滑块
    // ------------------------------------------------------------------
    Rectangle {
        id: knob
        parent: track
        width: root.knobSize
        height: root.knobSize
        radius: root.knobSize / 2
        color: "#FFFFFF"
        border.width: root.checked ? 0 : 1
        border.color: Tokens.separatorStrong
        anchors.verticalCenter: parent.verticalCenter
        x: root.checked ? (root.trackWidth - root.knobSize - 2) : 2
        Behavior on x {
            NumberAnimation {
                duration: Tokens.durMed
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Tokens.easeOut
            }
        }
    }

    // ------------------------------------------------------------------
    // 交互
    // ------------------------------------------------------------------
    TapHandler {
        id: tap
        enabled: root.enabled
        // 只发信号，不写 checked：checked 由外部数据源（绑定）驱动，
        // 直接赋值会销毁绑定，导致之后 resetAll / refresh 再也同步不回来。
        onTapped: root.toggled(!root.checked)
    }
}
