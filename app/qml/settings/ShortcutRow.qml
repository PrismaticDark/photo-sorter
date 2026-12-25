import QtQuick
import glass

/*
 * ShortcutRow —— 一条快捷键。
 *
 * Apple 风列表行：左动作名，右按键胶囊 + 「修改」按钮，
 * 行与行之间用一条 hairline 分隔。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property string actionId: ""
    property string label: ""
    property string keyText: ""
    property bool capturing: false

    signal modifyRequested()

    implicitHeight: 40

    // ------------------------------------------------------------------
    // 底部分隔线
    // ------------------------------------------------------------------
    Rectangle {
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: 1
        color: Tokens.separator
    }

    // ------------------------------------------------------------------
    // 动作名
    // ------------------------------------------------------------------
    Text {
        id: nameText
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        anchors.right: capsule.left
        anchors.rightMargin: Tokens.spaceM
        text: root.label
        elide: Text.ElideRight
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontBody
        color: Tokens.textPrimary
    }

    // ------------------------------------------------------------------
    // 按键胶囊
    // ------------------------------------------------------------------
    Rectangle {
        id: capsule
        anchors.right: button.left
        anchors.rightMargin: Tokens.spaceS
        anchors.verticalCenter: parent.verticalCenter
        width: capsuleText.implicitWidth + 20
        height: 24
        radius: Tokens.radiusS
        color: root.capturing ? Tokens.accentSoft : Tokens.fill
        border.width: 1
        border.color: root.capturing ? Tokens.accent : Tokens.separator
        Behavior on color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }
        Behavior on border.color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }

        Text {
            id: capsuleText
            anchors.centerIn: parent
            text: root.capturing ? "请按下按键…" : root.keyText
            font.family: root.capturing ? Tokens.fontFamily : Tokens.fontMono
            font.pixelSize: Tokens.fontFootnote
            font.weight: root.capturing ? Font.DemiBold : Font.Normal
            color: root.capturing ? Tokens.accent : Tokens.textPrimary
            Behavior on color {
                ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
            }
        }
    }

    // ------------------------------------------------------------------
    // 修改按钮
    // ------------------------------------------------------------------
    Rectangle {
        id: button
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: buttonText.implicitWidth + 20
        height: 24
        radius: Tokens.radiusS
        color: root.capturing ? Tokens.accentSoft
                              : (buttonHover.hovered ? Tokens.fill : "transparent")
        border.width: 1
        border.color: root.capturing ? Tokens.accent
                                     : (buttonHover.hovered ? Tokens.separatorStrong : Tokens.separator)
        Behavior on color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }
        Behavior on border.color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }

        Text {
            id: buttonText
            anchors.centerIn: parent
            text: root.capturing ? "取消" : "修改"
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontFootnote
            color: root.capturing ? Tokens.accent : Tokens.textSecondary
        }

        HoverHandler { id: buttonHover }

        TapHandler {
            id: buttonTap
            onTapped: root.modifyRequested()
        }
    }
}
