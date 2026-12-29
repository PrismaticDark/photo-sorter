import QtQuick
import QtQuick.Templates as T
import glass

T.AbstractButton {
    id: action
    property string glyph: ""
    property string hint: ""
    property bool active: false
    property bool danger: false
    property bool stacked: false
    property bool highlighted: active
    readonly property color ink: danger ? Tokens.danger
        : active ? (Tokens.dark ? Qt.lighter(Tokens.accent, 1.55) : Qt.darker(Tokens.accent, 1.38))
        : Tokens.textPrimary
    implicitWidth: Math.max(62, label.implicitWidth + 26)
    implicitHeight: stacked ? 52 : 36
    hoverEnabled: true
    focusPolicy: Qt.NoFocus
    opacity: enabled ? 1 : 0.48
    HoverHandler { cursorShape: Qt.PointingHandCursor }

    // 只缩放内容，鼠标命中范围固定，移到边缘时不会反复切换悬停。
    contentItem: Item {
        scale: action.down ? 0.89 : action.hovered ? 1.055 : 1
        Behavior on scale {
            NumberAnimation {
                duration: action.down ? 80 : 370
                easing.type: action.down ? Easing.OutCubic : Easing.OutBack
                easing.overshoot: 2.55
            }
        }
        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: action.danger ? Tokens.dangerSoft : action.highlighted ? Tokens.accentSoft : Tokens.fillHover
            border.color: Tokens.dark ? "#35ffffff" : "#b0ffffff"
            opacity: action.down || action.highlighted ? 1 : action.hovered ? 0.85 : 0
            Behavior on opacity { NumberAnimation { duration: 125 } }
        }
        Grid {
            id: label
            readonly property Item capsule: Tokens.liquidHost(action)
            layer.enabled: !!(capsule && capsule.liquidTexture)
            layer.effect: LiquidInk {
                subject: label
                host: label.capsule
                role: action.danger ? 2 : action.active ? 3 : 0
            }
            anchors.centerIn: parent
            columns: action.stacked ? 1 : 3
            columnSpacing: 5
            rowSpacing: 1
            horizontalItemAlignment: Grid.AlignHCenter
            verticalItemAlignment: Grid.AlignVCenter
            AppIcon {
                visible: action.glyph !== ""
                name: action.glyph
                size: action.stacked ? 21 : 17
                color: action.ink
            }
            Text {
                text: action.text
                color: action.ink
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontLabel
                font.weight: action.active ? Font.Bold : Font.DemiBold
            }
            Text {
                visible: text.length > 0
                text: action.hint
                color: action.ink
                opacity: 0.76
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontData
            }
        }
    }
}
