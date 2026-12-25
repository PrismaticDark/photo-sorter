import QtQuick
import glass

/*
 * GlassCheck —— 自绘勾选框（不用原生 CheckBox，避免与玻璃控件风格割裂）。
 *
 *   checked      勾选状态
 *   accentColor  勾选后的主色（用来区分「值得收藏 / 值得保留 / 建议删除」三档）
 *   text         右侧标签
 *   fontSize     标签字号（默认 Tokens.fontBody）
 */
Item {
    id: root

    property string text: ""
    property bool checked: false
    property color accentColor: Tokens.accent
    property int fontSize: Tokens.fontBody

    signal toggled()

    implicitHeight: 22
    implicitWidth: box.width + Tokens.spaceS + label.implicitWidth

    opacity: enabled ? 1.0 : 0.45

    readonly property bool _hovered: mouse.containsMouse

    Rectangle {
        id: box
        width: 16
        height: 16
        radius: Tokens.radius3
        anchors.verticalCenter: parent.verticalCenter
        color: root.checked ? root.accentColor : "transparent"
        border.width: 1
        border.color: root.checked ? root.accentColor
                                 : (root._hovered ? Tokens.separatorStrong : Tokens.separator)
        Behavior on color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }
        Behavior on border.color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }

        AppIcon {
            anchors.centerIn: parent
            name: "check"
            size: 11
            color: "#FFFFFF"
            visible: root.checked
            scale: root.checked ? 1.0 : 0.55
            opacity: root.checked ? 1.0 : 0.0
            Behavior on opacity {
                NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: Tokens.durMed
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.easeBack
                }
            }
        }
    }

    Text {
        id: label
        anchors.left: box.right
        anchors.leftMargin: Tokens.spaceS
        anchors.verticalCenter: parent.verticalCenter
        text: root.text
        font.family: Tokens.fontFamily
        font.pixelSize: root.fontSize
        color: root.enabled ? Tokens.textPrimary : Tokens.textTertiary
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        enabled: root.enabled
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: {
            root.checked = !root.checked;
            root.toggled();
        }
    }
}
