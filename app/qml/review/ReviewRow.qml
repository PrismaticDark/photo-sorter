import QtQuick
import glass

/*
 * ReviewRow —— 核对清单里的一行。
 *
 * Apple 风格列表行：缩略图 / 文件名 / 副信息 / 类型徽标 / 取消按钮。
 * 行之间靠留白分隔，不画边框。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property var entry: ({})
    property bool highlighted: false
    property bool showDest: false

    signal unmarkRequested(string path)
    signal previewRequested(int mid)
    signal hoverPhoto(int mid)

    implicitHeight: 52

    readonly property bool hasThumb: entry && entry.thumbUrl !== undefined
                                     && entry.thumbUrl !== ""
    readonly property bool isLarge: entry && entry.isLarge === true
    readonly property string sizeText: formatSize(entry ? entry.size : 0)
    readonly property string kindText: kindLabel(entry ? entry.kind : "")
    readonly property string destText: (entry && entry.destFolder)
        ? ("到 " + entry.destFolder
           + (entry.mode === "move" ? "（移动）" : "（复制 · 原文件保留）"))
        : ""

    function formatSize(num) {
        var v = Number(num || 0);
        if (v < 1024)
            return Math.round(v) + " B";
        var units = ["KB", "MB", "GB", "TB"];
        var i = -1;
        do {
            v = v / 1024;
            i++;
        } while (v >= 1024 && i < units.length - 1);
        return v.toFixed(v >= 100 ? 0 : 1) + " " + units[i];
    }

    function kindLabel(kind) {
        if (kind === "video")
            return "视频";
        if (kind === "raw")
            return "RAW";
        return "图片";
    }

    // ------------------------------------------------------------------
    // 底板
    // ------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        anchors.leftMargin: 2
        anchors.rightMargin: 2
        radius: Tokens.radiusS
        color: root.highlighted ? Tokens.warningSoft : Tokens.fill
    }

    // ------------------------------------------------------------------
    // 缩略图
    // ------------------------------------------------------------------
    Rectangle {
        id: thumbBox
        width: 46
        height: 46
        radius: Tokens.radiusXS
        color: Tokens.surfaceSunken
        clip: true
        anchors.left: parent.left
        anchors.leftMargin: 10
        anchors.verticalCenter: parent.verticalCenter

        // 骨架占位（没有缩略图时）
        Rectangle {
            id: skeleton
            anchors.fill: parent
            anchors.margins: 5
            radius: Tokens.radiusXS
            color: Tokens.separator
            visible: !root.hasThumb

            SequentialAnimation on opacity {
                running: !root.hasThumb && root.visible
                loops: Animation.Infinite
                NumberAnimation { from: 0.25; to: 0.7; duration: 900
                                  easing.type: Easing.InOutSine }
                NumberAnimation { from: 0.7; to: 0.25; duration: 900
                                  easing.type: Easing.InOutSine }
            }
        }

        Image {
            anchors.fill: parent
            anchors.margins: 1
            visible: root.hasThumb
            source: root.hasThumb ? root.entry.thumbUrl : ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            sourceSize.width: 72
            sourceSize.height: 72
        }
    }

    // ------------------------------------------------------------------
    // 文本
    // ------------------------------------------------------------------
    Text {
        id: nameText
        anchors.left: thumbBox.right
        anchors.leftMargin: Tokens.spaceM
        anchors.right: kindBadge.left
        anchors.rightMargin: Tokens.spaceS
        anchors.top: parent.top
        anchors.topMargin: 8
        text: root.entry && root.entry.name ? root.entry.name : ""
        elide: Text.ElideMiddle
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontBody
        font.weight: Font.DemiBold
        color: Tokens.textPrimary
    }

    Text {
        id: metaText
        anchors.left: nameText.left
        anchors.right: nameText.right
        anchors.top: nameText.bottom
        anchors.topMargin: 2
        text: root.sizeText + " · " + root.kindText
              + (root.isLarge ? " · 大文件" : "")
              + (root.showDest && root.destText ? " · " + root.destText : "")
        elide: Text.ElideRight
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontFootnote
        color: root.isLarge ? Tokens.warning : Tokens.textSecondary
    }

    // ------------------------------------------------------------------
    // 类型徽标
    // ------------------------------------------------------------------
    TextMetrics {
        id: kindMetrics
        text: root.kindText
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontCaption
    }

    Rectangle {
        id: kindBadge
        width: kindMetrics.width + 12
        height: 18
        radius: Tokens.radiusXS
        anchors.right: cancelBtn.left
        anchors.rightMargin: Tokens.spaceS
        anchors.verticalCenter: parent.verticalCenter
        color: Tokens.accentSoft

        Text {
            anchors.centerIn: parent
            text: root.kindText
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontCaption
            color: Tokens.accent
        }
    }

    // ------------------------------------------------------------------
    // 取消标记
    // ------------------------------------------------------------------
    MouseArea {
        anchors.fill: parent
        anchors.rightMargin: 90
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: root.hoverPhoto(root.entry.mediaId || 0)
        onExited: root.hoverPhoto(0)
        onClicked: root.previewRequested(root.entry.mediaId || 0)
    }
    GlassButton {
        id: cancelBtn
        width: 78
        height: 30
        anchors.right: parent.right
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        text: "取消标记"
        iconSize: 13
        fontSize: Tokens.fontFootnote
        horizontalPadding: 0
        verticalPadding: 0
        onClicked: root.unmarkRequested(root.entry && root.entry.path ? root.entry.path : "")
    }
}
