import QtQuick
import glass

/*
 * GlassDialog —— Apple 风格模态对话框。
 *
 * 显示/隐藏由 visible 控制：
 *   - visible = true  -> 遮罩淡入 + 对话框从 0.96 缩放并淡入
 *   - visible = false -> 反向播放，动画结束后才真正隐藏
 *
 * 点遮罩空白处 = cancelled。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property string title: ""
    property string message: ""
    property string confirmText: "确定"
    property string cancelText: "取消"
    property bool showCancel: true
    property bool danger: false
    property bool modal: true
    property Item backdrop: null

    signal confirmed()
    signal cancelled()

    visible: false

    anchors.fill: parent

    // ------------------------------------------------------------------
    // 内部状态
    // ------------------------------------------------------------------
    property bool _closing: false
    property bool _ready: false

    function _open() {
        root._closing = false
        overlay.visible = true
        dialog.visible = true
        maskAnim.to = root.modal ? 1 : 0
        dialogFadeAnim.to = 1
        dialogScaleAnim.to = 1
        dialogLiftAnim.to = 0
        maskAnim.restart()
        dialogFadeAnim.restart()
        dialogScaleAnim.restart()
        dialogLiftAnim.restart()
    }

    function cancel() {
        if (!visible || _closing) return
        root.cancelled()
        root._close()
    }

    function _close() {
        root._closing = true
        maskAnim.to = 0
        dialogFadeAnim.to = 0
        dialogScaleAnim.to = 0.91
        dialogLiftAnim.to = 22
        maskAnim.restart()
        dialogFadeAnim.restart()
        dialogScaleAnim.restart()
        dialogLiftAnim.restart()
    }

    function _finishClose() {
        overlay.visible = false
        dialog.visible = false
        root.visible = false      // _closing 仍为 true，避免再次触发关闭流程
        root._closing = false
    }

    onVisibleChanged: {
        if (!root._ready || root._closing)
            return
        if (root.visible)
            root._open()
        else {
            root._closing = true
            root.visible = true     // 先保持可见，动画播完再真正隐藏
            root._close()
        }
    }

    Component.onCompleted: {
        root._ready = true
        if (root.visible)
            root._open()
        else
            root.visible = false
    }

    // ------------------------------------------------------------------
    // 遮罩层
    // ------------------------------------------------------------------
    Item {
        id: overlay
        anchors.fill: parent
        visible: false

        Rectangle {
            id: mask
            anchors.fill: parent
            color: Tokens.dark ? Qt.rgba(0, 0, 0, 0.45) : Qt.rgba(0, 0, 0, 0.22)
            opacity: 0

            MouseArea {
                anchors.fill: parent
                enabled: root.modal
                acceptedButtons: Qt.AllButtons
                onWheel: wheel => wheel.accepted = true
                onClicked: root.cancel()
            }
        }
    }

    // ------------------------------------------------------------------
    // 对话框
    // ------------------------------------------------------------------
    GlassSurface {
        id: dialog
        anchors.centerIn: parent
        width: 420
        height: contentCol.implicitHeight + Tokens.spaceXL * 2
        radius: Tokens.radiusXL
        elevation: 18
        backdrop: root.backdrop
        blurEnabled: root.backdrop !== null
        tintColor: Tokens.surface
        tintStrength: Tokens.tintStrength
        flatColor: Tokens.surface
        rimColor: Tokens.separatorStrong
        visible: false
        opacity: 0
        transformOrigin: Item.Center
        scale: 0.91
        property real lift: 22

        transform: Translate { y: dialog.lift }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onWheel: wheel => wheel.accepted = true
        }
        Column {
            enabled: !root._closing
            id: contentCol
            opacity: Math.min(1, dialog.opacity * dialog.opacity * 1.12)
            transform: Translate { y: dialog.lift * .45 }
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Tokens.spaceXL
            spacing: Tokens.spaceM

            Text {
                text: root.title
                visible: root.title !== ""
                width: parent.width
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontTitle
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
            }

            Text {
                text: root.message
                visible: root.message !== ""
                width: Math.min(380, parent.width)
                wrapMode: Text.WordWrap
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontBody
                lineHeight: 1.35
                color: Tokens.textSecondary
            }

            Item { width: 1; height: Tokens.spaceS }

            Row {
                anchors.right: parent.right
                spacing: Tokens.spaceS

                GlassButton {
                    text: root.cancelText
                    visible: root.showCancel
                    backdrop: root.backdrop
                    onClicked: root.cancel()
                }
                GlassButton {
                    text: root.confirmText
                    primary: !root.danger
                    danger: root.danger
                    backdrop: root.backdrop
                    onClicked: {
                        root.confirmed()
                        root._close()
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------------
    // 动画
    // ------------------------------------------------------------------
    NumberAnimation {
        id: maskAnim
        target: mask
        property: "opacity"
        duration: Tokens.durMed
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Tokens.easeOut
    }
    NumberAnimation {
        id: dialogFadeAnim
        target: dialog
        property: "opacity"
        duration: Tokens.durMed
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Tokens.easeOut
        onFinished: if (root._closing) root._finishClose()
    }
    NumberAnimation {
        id: dialogScaleAnim
        target: dialog
        property: "scale"
        duration: root._closing ? Tokens.durMed : Tokens.durReveal
        easing.type: Easing.BezierSpline
        easing.bezierCurve: root._closing ? Tokens.easeExit : Tokens.easeBack
    }
    NumberAnimation {
        id: dialogLiftAnim
        target: dialog
        property: "lift"
        duration: Tokens.durMed
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Tokens.easeOut
    }
}
