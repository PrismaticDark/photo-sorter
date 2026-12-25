import QtQuick
import glass

/*
 * GlassButton —— 按钮（Apple 风格扁平圆角控件）。
 *
 * 使用纯 Rectangle 渲染（不依赖 ShaderEffect），具备清晰的悬停反馈、
 * 禁用态视觉区分与手型指针，适配所有明暗主题。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API（完整兼容 primary / accent / danger / prominent / backdrop）
    // ------------------------------------------------------------------
    property string text: ""
    // 可选前置图标（AppIcon 的 name）；旧版只能用「← 返回」这种文字箭头充图标
    property string icon: ""
    // 可选后置图标（例如「收藏 ▾」的下拉箭头）
    property string trailingIcon: ""
    property int iconSize: Tokens.iconSM
    property bool primary: false
    property bool accent: false
    property bool danger: false
    property bool prominent: false
    property Item backdrop: null
    property int fontSize: Tokens.fontBody
    property real horizontalPadding: 14
    property real verticalPadding: 7

    signal clicked()

    implicitWidth: Math.max(44, label.implicitWidth + horizontalPadding * 2
                            + (icon !== "" ? iconSize + 6 : 0)
                            + (trailingIcon !== "" ? iconSize + 6 : 0))
    implicitHeight: Math.max(30, label.implicitHeight + verticalPadding * 2)

    readonly property bool isPrimary: primary || accent
    readonly property bool pressed: mouse.pressed
    readonly property bool hovered: mouse.containsMouse

    readonly property color bgColor: {
        if (!root.enabled)
            return Tokens.fill;
        if (danger)
            return hovered ? Qt.darker(Tokens.danger, 1.08) : Tokens.danger;
        if (isPrimary)
            return hovered ? Qt.darker(Tokens.accent, 1.08) : Tokens.accent;
        return hovered ? Tokens.fillHover : Tokens.fill;
    }

    readonly property color borderColor: {
        if (!root.enabled)
            return Tokens.separator;
        if (danger || isPrimary)
            return "transparent";
        return hovered ? Tokens.separatorStrong : Tokens.separator;
    }

    readonly property color labelColor: {
        if (!root.enabled)
            return Tokens.textTertiary;
        if (isPrimary || danger)
            return "#FFFFFF";
        return Tokens.textPrimary;
    }

    opacity: root.enabled ? 1.0 : 0.52
    scale: (pressed && root.enabled) ? 0.96 : 1.0
    Behavior on scale {
        NumberAnimation {
            duration: Tokens.durFast
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.easeOut
        }
    }
    Behavior on opacity {
        NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
    }

    Rectangle {
        anchors.fill: parent
        radius: Tokens.radiusM
        color: root.bgColor
        border.width: (root.isPrimary || root.danger) && root.enabled ? 0 : 1
        border.color: root.borderColor

        Behavior on color {
            ColorAnimation { duration: Tokens.durFast }
        }
        Behavior on border.color {
            ColorAnimation { duration: Tokens.durFast }
        }
    }

    Row {
        anchors.centerIn: parent
        spacing: 6

        AppIcon {
            name: root.icon
            size: root.iconSize
            color: root.labelColor
            visible: root.icon !== ""
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            id: label
            text: root.text
            color: root.labelColor
            font.family: Tokens.fontFamily
            font.pixelSize: root.fontSize
            font.weight: (root.isPrimary || root.danger) ? Font.DemiBold : Font.Medium
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            anchors.verticalCenter: parent.verticalCenter
        }

        AppIcon {
            name: root.trailingIcon
            size: root.iconSize
            color: root.labelColor
            visible: root.trailingIcon !== ""
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        enabled: root.enabled
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root.clicked()
    }
}
