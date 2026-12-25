import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import glass

/*
 * 应用主窗口（唯一使用 Window 的地方）。
 *
 * 真正的界面内容在 MainContent.qml（根是 Item），
 * 这样同一份界面既能放进 Window，也能被 QQuickWidget 直接加载做离屏渲染。
 *
 * 这里只负责：窗口属性、几何信息恢复 / 保存、主题与外观初始化。
 */
ApplicationWindow {
    id: window

    title: "图片查看器"
    width: 1440
    height: 900
    minimumWidth: 1000
    minimumHeight: 640
    visible: true
    color: Tokens.bg

    // ---------------------------------------------------------------- 主界面
    MainContent {
        id: mainContent
        anchors.fill: parent
    }

    // ---------------------------------------------------------------- 拖放文件夹
    // 从资源管理器把文件夹直接拖进窗口即可打开
    Rectangle {
        id: dropHint
        anchors.fill: parent
        visible: folderDrop.containsDrag
        color: Qt.rgba(0, 0, 0, 0.25)
        z: 90

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(420, parent.width - 80)
            height: 104
            radius: Tokens.radiusL
            color: Tokens.surface
            border.width: 2
            border.color: Tokens.accent

            Column {
                anchors.centerIn: parent
                spacing: Tokens.spaceS

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "松开以打开文件夹或媒体文件"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontTitle
                    font.weight: Font.DemiBold
                    color: Tokens.textPrimary
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "把文件夹或图片/视频拖到窗口任意位置即可"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontFootnote
                    color: Tokens.textSecondary
                }
            }
        }
    }

    // DropArea 放在最后，保证处在最上层接收拖放
    DropArea {
        id: folderDrop
        enabled: mainContent.acceptsDrop && !exitDialog.visible
        anchors.fill: parent
        keys: ["text/uri-list"]

        onEntered: (drag) => {
            drag.accepted = drag.hasUrls;
        }
        onDropped: (drop) => {
            if (!drop.hasUrls)
                return;
            for (var i = 0; i < drop.urls.length; i++) {
                var raw = String(drop.urls[i] || "");
                if (raw === "")
                    continue;
                if (mainContent.openDroppedPath(raw)) {
                    break;
                } else if (App) {
                    App.hint("无法打开：" + raw);
                }
            }
        }
    }

    Component.onCompleted: {
        // App 是主上下文属性；万一它还没就绪，这里直接跳过，
        // 不要让整个界面因为取属性失败而停摆
        if (!App)
            return;
        Tokens.themeName = App.theme;
        Tokens.systemDark = App.systemDark;
        Tokens.qualityScale = App.qualityScale;
        var g = App.windowGeometry();
        if (g && g.width > 0 && g.height > 0) {
            // 坐标合法性由 App.windowGeometry() 按屏幕交集校正过；
            // 这里不能再要求 x/y >= 0 —— 主屏位于副屏右侧时，左上角合法为负。
            window.x = g.x;
            window.y = g.y;
            window.width = g.width;
            window.height = g.height;
        }
    }

    // 正在处理文件时允许强制关闭（确认后不再重复拦截）
    property bool forceClose: false

    onClosing: function (close) {
        if (!App)
            return;
        App.setWindowGeometry(window.x, window.y, window.width, window.height);
        App.saveConfig();
        // 复制 / 校验 / 删除中：先确认，避免删到一半退出留下 .part
        if (!forceClose && processBridge && processBridge.processing) {
            close.accepted = false;
            exitDialog.visible = true;
        }
    }

    GlassDialog {
        id: exitDialog
        title: "正在处理文件"
        message: "正在复制 / 校验 / 删除文件，确定退出吗？会先取消处理。"
        confirmText: "退出"
        cancelText: "继续处理"
        danger: true
        onConfirmed: {
            if (processBridge)
                processBridge.cancel();
            forceClose = true;
            window.close();
        }
    }
}
