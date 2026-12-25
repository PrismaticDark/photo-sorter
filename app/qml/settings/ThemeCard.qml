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
    Rectangle {
        id: preview
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 56
        radius: Tokens.radiusS
        clip: true
        color: root.cBgTop

        // 下半部用深色调，模拟深色外观
        Rectangle {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: parent.height * 0.45
            color: root.cBgBottom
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
