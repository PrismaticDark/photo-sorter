import QtQuick
import QtQuick.Controls
import glass

/*
 * NavButton —— 顶栏图标按钮。
 *
 * 四个导航按钮（后退 / 前进 / 上一级 / 刷新）统一用它：
 *   * 悬停有底色 + 强调色描边 + 强调色图标（跟随主题）；
 *   * 不可用时变灰，但**仍然有悬停提示**，不会出现「点了没反应也不知道它干嘛」；
 *   * 用普通 Rectangle 画，不走玻璃着色器（顶栏按钮是高频小控件，省一次离屏渲染）。
 */
Item {
    id: nb

    property string icon: ""
    property string tip: ""
    property bool available: true

    signal clicked()

    width: 32
    height: 30
    opacity: nb.available ? 1.0 : 0.5
    Behavior on opacity { NumberAnimation { duration: Tokens.durFast } }

    Rectangle {
        anchors.fill: parent
        radius: Tokens.radius5
        color: !nb.available ? "transparent"
                             : (nbHover.hovered ? Tokens.accentSoft : Tokens.fill)
        border.width: 1
        border.color: (nb.available && nbHover.hovered) ? Tokens.accent : Tokens.separator
        Behavior on color { ColorAnimation { duration: Tokens.durFast } }
        Behavior on border.color { ColorAnimation { duration: Tokens.durFast } }
    }

    AppIcon {
        anchors.centerIn: parent
        name: nb.icon
        size: Tokens.iconMD
        color: !nb.available ? Tokens.textTertiary
                             : (nbHover.hovered ? Tokens.accent : Tokens.textPrimary)
        Behavior on color { ColorAnimation { duration: Tokens.durFast } }
        scale: (nb.available && nbHover.hovered) ? 1.1 : 1.0
        Behavior on scale {
            NumberAnimation {
                duration: Tokens.durFast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Tokens.easeBack
            }
        }
    }

    HoverHandler { id: nbHover }

    TapHandler {
        id: nbTap
        enabled: nb.available
        onTapped: nb.clicked()
    }

    ToolTip.visible: nbHover.hovered && nb.tip !== ""
    ToolTip.text: nb.available ? nb.tip : (nb.tip + "（当前不可用）")
    ToolTip.delay: 350
}
