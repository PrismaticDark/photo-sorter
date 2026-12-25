import QtQuick
import glass

/*
 * 窗口背景层。
 *
 * Apple 风的极简背景：纯净底色 + 一点极轻的顶部渐变，
 * 不再有任何光球、漂浮动画或彩色装饰 —— 界面内容才是主角。
 */
Item {
    id: wallpaper

    property bool animate: false

    anchors.fill: parent

    Rectangle {
        anchors.fill: parent
        color: Tokens.bg
    }

    // 极轻的顶部高光，给页面一点纵深（不做彩色渐变）
    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: parent.height * 0.5
        opacity: Tokens.dark ? 0.18 : 0.45
        gradient: Gradient {
            GradientStop { position: 0.0; color: Tokens.dark ? "#FFFFFF" : "#FFFFFF" }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }
}
