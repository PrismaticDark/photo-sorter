import QtQuick
import glass

/*
 * ThemeCard —— 主题卡片。
 *
 * Apple 风：一个小色板预览 + 主题名，选中态用强调色描边 + 勾选角标。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property string themeId: ""
    property string title: ""
    property string group: ""
    property bool selected: false

    signal clicked()

    implicitWidth: 130
    implicitHeight: 96

    // ------------------------------------------------------------------
    // 调色板
    // ------------------------------------------------------------------
    readonly property var pal: {
        var p = Tokens.themes[root.themeId];
        return p !== undefined ? p : Tokens.themes["blueWhite"];
    }
    readonly property color cAccent: pal.accent
    readonly property color cBgTop: pal.lightBg
    readonly property color cBgBottom: pal.darkBg

    // ------------------------------------------------------------------
    // 预览色板
    // ------------------------------------------------------------------
    // 注意：QML 的 clip:true 只按矩形外框裁剪、不认 radius，且子项会画在父项描边之上。
    // 之前深色底块直接锚到 parent 左/下/右，方角会戳出圆角外（左下/右下露出黑角）。
    // 这里改为纯几何拼接：底层满铺圆角深色块，上层用「顶部圆角矩形 + 内部补条」盖出浅底，
    // 所有外轮廓都由 Rectangle 自身的圆角抗锯齿绘制，无需 clip 也不会越界。
    Item {
        id: preview
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 56

        // 底层：整块圆角深色块，下半部自然露出，左右下角严格贴合 radiusS 圆弧
        Rectangle {
            anchors.fill: parent
            radius: Tokens.radiusS
            color: root.cBgBottom
        }

        // 上层：顶部圆角浅底（占上方 55%，下方 45% 留给深色底）
        Rectangle {
            id: topBg
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: parent.height * 0.55
            radius: Tokens.radiusS
            color: root.cBgTop
        }
        // 补平 topBg 下缘的两个圆角：从 y=radius（两侧已是全宽）到浅底底边，远离外轮廓圆角
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            y: topBg.radius
            height: Math.max(0, topBg.height - topBg.radius)
            color: root.cBgTop
        }

        // 强调色圆点
        Rectangle {
            width: 20; height: 20; radius: 10
            color: root.cAccent
            x: 10
            y: 8
        }

        // 一条示意内容线
        Rectangle {
            x: 38
            y: 14
            width: 42
            height: 5
            radius: 2.5
            color: root.cAccent
            opacity: 0.85
        }
        Rectangle {
            x: 38
            y: 25
            width: 26
            height: 4
            radius: 2
            color: root.cAccent
            opacity: 0.35
        }
    }

    // ------------------------------------------------------------------
    // 描边
    // ------------------------------------------------------------------
    Rectangle {
        anchors.fill: preview
        radius: Tokens.radiusS
        color: "transparent"
        border.width: root.selected ? 2 : 1
        border.color: root.selected ? Tokens.accent
                                    : (themeHover.hovered ? Tokens.separatorStrong : Tokens.separator)
        Behavior on border.width {
            NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }
        Behavior on border.color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }
    }

    // ------------------------------------------------------------------
    // 名称
    // ------------------------------------------------------------------
    Text {
        id: titleText
        anchors.top: preview.bottom
        anchors.topMargin: Tokens.spaceS
        anchors.left: parent.left
        anchors.right: parent.right
        text: root.title
        elide: Text.ElideRight
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontFootnote
        font.weight: root.selected ? Font.DemiBold : Font.Normal
        color: root.selected ? Tokens.accent : Tokens.textPrimary
        Behavior on color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }
    }

    Text {
        anchors.top: titleText.bottom
        anchors.topMargin: 1
        anchors.left: parent.left
        anchors.right: parent.right
        text: root.group
        elide: Text.ElideRight
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontCaption
        color: Tokens.textTertiary
    }

    // ------------------------------------------------------------------
    // 选中标记（内嵌在卡片右上角，不外溢遮挡相邻卡片）
    // ------------------------------------------------------------------
    Rectangle {
        visible: root.selected
        width: 16; height: 16; radius: 8
        color: Tokens.accent
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: 4
        anchors.topMargin: 4

        AppIcon {
            anchors.centerIn: parent
            name: "check"
            size: 11
            color: Tokens.accentText
        }
    }

    HoverHandler { id: themeHover }

    // ------------------------------------------------------------------
    // 交互
    // ------------------------------------------------------------------
    TapHandler {
        id: themeTap
        onTapped: root.clicked()
    }
}
