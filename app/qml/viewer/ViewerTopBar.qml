import QtQuick
import glass

/*
 * ViewerTopBar —— 查看器顶部信息条。
 *
 * 左侧：返回按钮 + 文件名 + 序号/元信息；
 * 右侧：缩放复位按钮（放大/缩小时出现）+ 当前标记徽标（点击可取消标记）。
 */
Item {
    id: root

    property var bridge: null
    property Item backdrop: null
    property real zoomScale: 1.0
    property bool detail: false
    property bool nativePixels: false
    property bool comparing: false
    property bool timeline: false
    property bool fullscreen: false
    signal action(string name)

    signal backRequested()
    signal resetZoomRequested()
    signal infoToggleRequested()

    implicitHeight: 54

    readonly property var info: bridge ? bridge.current : ({})
    readonly property string markState: (info && info.markState) ? String(info.markState) : ""
    readonly property int curIndex: bridge ? Number(bridge.currentIndex) : -1
    readonly property int totalCount: bridge ? Number(bridge.count) : 0
    readonly property bool isZoomed: Math.abs(root.zoomScale - 1.0) > 0.05

    function formatSize(bytes) {
        var b = Number(bytes || 0);
        if (b <= 0) return "";
        if (b < 1024) return b + " B";
        if (b < 1024 * 1024) return (b / 1024).toFixed(1) + " KB";
        if (b < 1024 * 1024 * 1024) return (b / (1024 * 1024)).toFixed(1) + " MB";
        return (b / (1024 * 1024 * 1024)).toFixed(2) + " GB";
    }

    function metaLine() {
        var parts = [];
        if (totalCount > 0 && curIndex >= 0)
            parts.push((curIndex + 1) + " / " + totalCount);
        var w = Number(info.width || 0);
        var h = Number(info.height || 0);
        if (w > 0 && h > 0)
            parts.push(w + " × " + h);
        var sz = formatSize(info.size);
        if (sz !== "")
            parts.push(sz);
        if (info.camera && String(info.camera).length > 0)
            parts.push(String(info.camera));
        return parts.join("  ·  ");
    }

    function markLabel() {
        if (markState === "pending") return "待定 · 点击取消";
        if (markState === "delete")
            return "待删除 · 点击取消";
        if (markState.indexOf("fav:") === 0) {
            var cid = markState.slice(4);
            if (bridge && cid !== "") {
                var cname = String(bridge.categoryName(cid) || cid);
                return "已收藏 · " + cname + " · 点击取消";
            }
            return "已收藏 · 点击取消";
        }
        if (markState.indexOf("fav") === 0) {
            var n = parseInt(markState.slice(3), 10);
            if (!isNaN(n) && bridge)
                return "已收藏 · " + bridge.favoriteDirName(n) + " · 点击取消";
            return "已收藏 · 点击取消";
        }
        return "";
    }

    Rectangle {
        anchors.fill: parent
        color: Tokens.surface
        opacity: 0.94

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: Tokens.separator
        }
    }

    // 左侧：返回按钮 + 文件名 + 元信息
    GlassButton {
        id: backBtn
        anchors.left: parent.left
        anchors.leftMargin: Tokens.spaceL
        anchors.verticalCenter: parent.verticalCenter
        text: "返回"
        icon: "arrowLeft"
        fontSize: Tokens.fontCaption
        horizontalPadding: 10
        verticalPadding: 0
        height: 28
        onClicked: root.backRequested()
    }

    Column {
        id: titleCol
        anchors.left: backBtn.right
        anchors.leftMargin: Tokens.spaceM
        anchors.right: markPill.visible ? markPill.left : rightRow.left
        anchors.rightMargin: Tokens.spaceM
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2

        Text {
            width: parent.width
            text: info.name ? String(info.name) : "查看器"
            elide: Text.ElideMiddle
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontBody
            font.weight: Font.DemiBold
            color: Tokens.textPrimary
        }

        Text {
            width: parent.width
            text: root.metaLine()
            elide: Text.ElideRight
            font.family: Tokens.fontMono
            font.pixelSize: Tokens.fontCaption
            color: Tokens.textSecondary
        }
    }

    // 标记只占用标题一侧的空间，工具按钮不随标记内容移动。
    Rectangle {
        id: markPill
        anchors.right: rightRow.left
        anchors.rightMargin: Tokens.spaceM
        visible: root.markState !== ""
        anchors.verticalCenter: parent.verticalCenter
        height: 26
        width: Math.min(root.width < 1160 ? 106 : 180, markText.implicitWidth + 20)
        radius: 13
        color: root.markState === "delete" ? Tokens.dangerSoft : Tokens.accentSoft
        border.width: 1
        border.color: root.markState === "delete" ? Tokens.danger : Tokens.accent

        Text {
            id: markText
            anchors.centerIn: parent
            width: parent.width - 18
            elide: Text.ElideRight
            text: root.markLabel()
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontCaption
            font.weight: Font.DemiBold
            color: root.markState === "delete" ? Tokens.danger : Tokens.accent
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: if (root.bridge) root.bridge.clearMark()
        }
    }
    Row {
        id: rightRow
        anchors.right: parent.right
        anchors.rightMargin: Tokens.spaceL
        anchors.verticalCenter: parent.verticalCenter
        spacing: Tokens.spaceS

        component Tool: GlassButton {
            anchors.verticalCenter: parent.verticalCenter
            fontSize: Tokens.fontData
            horizontalPadding: 6
            width: 48
            height: 30
        }
        Tool { text: "圆环"; primary: !root.detail && !root.comparing; onClicked: root.action("ring") }
        Tool { text: "单张"; primary: root.detail && !root.comparing; onClicked: root.action("detail") }
        Tool {
            width: 72
            text: "实际像素"
            enabled: root.info.kind !== "video"
            primary: root.nativePixels
            onClicked: root.action("pixels")
        }
        Tool {
            width: 72
            text: root.comparing ? "退出对比" : "双图对比"
            primary: root.comparing
            enabled: root.comparing || (root.totalCount > 1 && root.info.kind !== "video")
            onClicked: root.action("compare")
        }
        Tool { width: 58; text: "时间轴"; primary: root.timeline; onClicked: root.action("strip") }
        Tool { width: 72; text: root.fullscreen ? "退出全屏" : "全屏"; onClicked: root.action("full") }

        Tool {
            width: 72
            enabled: root.isZoomed || root.nativePixels
            text: "适合窗口"
            onClicked: root.resetZoomRequested()
        }

        // 详细信息始终放在最右侧，避免缩放或标记后按钮移位。
        GlassButton {
            anchors.verticalCenter: parent.verticalCenter
            width: 32
            height: 30
            text: ""
            icon: "info"
            iconSize: Tokens.iconSM
            horizontalPadding: 0
            verticalPadding: 0
            onClicked: root.infoToggleRequested()
        }
    }
}
