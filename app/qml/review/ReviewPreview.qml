import QtQuick
import glass
import viewer

Rectangle {
    id: panel
    required property var bridge
    required property var entries
    property int mediaId: 0
    property bool temporary: false
    property int revision: 0
    readonly property int position: entries.findIndex(e => Number(e.mediaId) === mediaId)
    readonly property var entry: entries[position] || ({})
    readonly property int row: mediaId ? appBridge.mediaModel.indexOfMediaId(mediaId) : -1
    readonly property var photo: (revision, row < 0 ? ({}) : appBridge.mediaModel.get(row))
    visible: mediaId > 0 && position >= 0
    color: Tokens.bg

    function show(mid, hold) {
        temporary = hold;
        mediaId = mid;
        pane.changeView(1, false, 0.5, 0.5);
    }
    function close() { mediaId = 0; temporary = false; }
    function step(direction) {
        if (visible && position + direction >= 0 && position + direction < entries.length)
            show(entries[position + direction].mediaId, temporary);
    }
    function mark(state) {
        if (!visible || bridge.processing || row < 0 || photo.path !== entry.path) return;
        if (!state) {
            var path = entry.path;
            close();
            bridge.unmark(path);
            return;
        }
        appBridge.mediaModel.setMark(row, state);
        bridge.refresh();
    }
    Connections {
        target: appBridge ? appBridge.mediaModel : null
        function onMetadataReady(index) { if (index === panel.row) panel.revision++; }
        function onModelReset() { panel.close(); }
    }
    MouseArea { anchors.fill: parent; onWheel: event => event.accepted = true }
    Row {
        id: header
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.topMargin: 12
        spacing: 10
        GlassButton { text: "← 上一张"; enabled: panel.position > 0; onClicked: panel.step(-1) }
        Text {
            text: (panel.position + 1) + " / " + panel.entries.length
            color: Tokens.textPrimary
            anchors.verticalCenter: parent.verticalCenter
        }
        GlassButton { text: "下一张 →"; enabled: panel.position + 1 < panel.entries.length; onClicked: panel.step(1) }
        GlassButton {
            enabled: panel.photo.kind !== "video"
            text: pane.detailed ? "适应窗口" : "100% 原图"
            onClicked: pane.changeView(1, !pane.detailed, 0.5, 0.5)
        }
        GlassButton { text: "返回清单  Esc"; onClicked: panel.close() }
    }
    PixelPane {
        id: pane
        token: "review"
        anchors.top: header.bottom
        anchors.bottom: actions.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: 10
        photo: panel.photo
        caption: panel.photo.kind === "video" ? "视频封面" : ""
        onChangeView: (factor, nativeMode, x, y) => {
            zoom = factor; nativePixels = nativeMode;
            focusX = x; focusY = y;
        }
    }
    Column {
        id: actions
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 20
        spacing: 6
        Text {
            width: parent.width
            wrapMode: Text.WrapAnywhere
            color: Tokens.textPrimary
            text: "原文件　" + (panel.entry.path || "")
        }
        Text {
            width: parent.width
            wrapMode: Text.WrapAnywhere
            color: panel.entry.markState === "delete" ? Tokens.danger : Tokens.accent
            text: panel.entry.markState === "delete" ? (panel.entry.isLarge ? "待永久删除" : "待移入回收站")
                : (panel.entry.mode === "move" ? "移动到　" : "复制到　") + (panel.entry.destDir || "未设置归档目录")
        }
        Row {
            width: parent.width
            spacing: 10
            GlassButton { id: clearButton; text: "取消标记"; onClicked: panel.mark("") }
            GlassButton { id: removeButton; text: "标记删除"; onClicked: panel.mark("delete") }
            ListView {
                height: clearButton.height
                width: parent.width - clearButton.width - removeButton.width - 20
                orientation: ListView.Horizontal
                spacing: 8
                clip: true
                model: panel.visible ? viewerBridge.categoryList : []
                delegate: GlassButton {
                    required property var modelData
                    text: modelData.name + (modelData.mode === "move" ? " · 移动" : " · 复制")
                    primary: panel.entry.markState === "fav:" + modelData.id
                    onClicked: panel.mark("fav:" + modelData.id)
                }
                WheelHandler { onWheel: event => parent.contentX = Math.max(0, Math.min(parent.contentWidth - parent.width, parent.contentX - event.angleDelta.y)) }
            }
        }
    }
}
