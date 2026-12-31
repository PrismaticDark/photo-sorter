import QtQuick
import glass
import settings

/*
 * SettingsDialog —— 设置独立弹窗。
 * 通过工具栏/工具坞打开，支持直接定位到指定分栏。
 * 先展开面板，再引入设置内容；关闭反向收起。
 */
Item {
    id: root

    anchors.fill: parent
    visible: false

    signal closed()

    property bool _open: false
    property bool _closing: false
    // 0 = 完全关闭，1 = 完全打开
    property real reveal: 0.0

    function open(sectionId) {
        if (sectionId && typeof sectionId === "string" && sectionId.length > 0)
            settingsView.activeSection = sectionId;
        root._open = true;
        root._closing = false;
        root.visible = true;
        revealAnim.stop();
        revealAnim.duration = Tokens.durReveal;
        revealAnim.easing.type = Easing.BezierSpline;
        revealAnim.easing.bezierCurve = Tokens.easeEmphasized;
        revealAnim.from = root.reveal;
        revealAnim.to = 1.0;
        revealAnim.start();
    }

    function close() {
        if (!root._open && !root.visible)
            return;
        root._open = false;
        root._closing = true;
        revealAnim.stop();
        revealAnim.duration = Tokens.durExit;
        revealAnim.easing.type = Easing.BezierSpline;
        revealAnim.easing.bezierCurve = Tokens.easeExit;
        revealAnim.from = root.reveal;
        revealAnim.to = 0.0;
        revealAnim.start();
    }

    function _finishClose() {
        root.visible = false;
        root._closing = false;
        root.closed();
    }

    onVisibleChanged: {
        // 外部直接置 visible=false 时同步状态并播放收起动画
        if (!root.visible && root._open) {
            root._open = false;
            root._closing = true;
            revealAnim.stop();
            revealAnim.duration = Tokens.durExit;
            revealAnim.easing.type = Easing.BezierSpline;
            revealAnim.easing.bezierCurve = Tokens.easeExit;
            revealAnim.from = root.reveal;
            revealAnim.to = 0.0;
            revealAnim.start();
        }
    }

    Item {
        id: scrim
        anchors.fill: parent
        opacity: root.reveal

        Rectangle {
            anchors.fill: parent
            color: Tokens.scrim
        }
        TapHandler { onTapped: {} }
    }

    Item {
        id: card
        anchors.centerIn: parent
        width: Math.min(1040, parent.width - Tokens.spaceXL * 2)
        height: Math.min(720, parent.height - Tokens.spaceXL * 2)
        opacity: root.reveal
        scale: 0.86 + 0.14 * root.reveal + .035 * Math.sin(root.reveal * Math.PI)
        transformOrigin: Item.Center
        property real lift: (1.0 - root.reveal) * 48

        transform: Translate { y: card.lift }

        GlassSurface {
            anchors.fill: parent
            radius: Tokens.radiusL
            backdrop: null
            blurEnabled: false
            flatColor: Tokens.bg
            rimColor: Tokens.separator
            elevation: 14
        }

        SettingsView {
            id: settingsView
            opacity: root.reveal * root.reveal
            transform: Translate { y: card.lift * .4 }
            anchors.fill: parent
            anchors.margins: Tokens.spaceS
            bridge: settingsBridge
            onCloseRequested: root.close()
        }
    }

    NumberAnimation {
        id: revealAnim
        target: root
        property: "reveal"
        duration: Tokens.durEnter
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Tokens.easeEmphasized
        onFinished: {
            if (root._closing)
                root._finishClose();
        }
    }
}
