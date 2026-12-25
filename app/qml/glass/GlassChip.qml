import QtQuick
import glass

/*
 * GlassChip —— 胶囊标签。
 *
 *   selected   强调色低强度底 + 强调色文字
 *   默认       中性填充底 + 主文字色
 *   removable  右侧一个独立的「×」（独立命中区，不会同时触发 clicked）
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property string text: ""
    property string icon: ""
    property bool selected: false
    property bool removable: false
    property Item backdrop: null

    signal clicked()
    signal removeRequested()

    // ------------------------------------------------------------------
    // 尺寸
    // ------------------------------------------------------------------
    implicitHeight: 26
    implicitWidth: body.implicitWidth + horizontalPadding * 2
                   + (removable ? removeSize + Tokens.spaceXS + 2 : 0)

    readonly property real horizontalPadding: Tokens.spaceM
    readonly property real removeSize: 14

    opacity: enabled ? 1 : 0.4

    // ------------------------------------------------------------------
    // 胶囊本体
    // ------------------------------------------------------------------
    GlassSurface {
        id: glass
        anchors.fill: parent
        radius: Math.min(Tokens.radiusPill, height / 2)
        elevation: 0
        backdrop: root.backdrop
        blurEnabled: root.backdrop !== null && !root.selected
        tintColor: root.selected ? Tokens.accentSoft : Tokens.fill
        tintStrength: root.selected ? 1.0 : (root.backdrop !== null ? 0.85 : 1.0)
        flatColor: root.selected ? Tokens.accentSoft : Tokens.fill
        rimColor: root.selected ? Tokens.accent : Tokens.separator
        rimIntensity: root.selected ? 0.35 : 0.9

        Item {
            id: body
            anchors.left: parent.left
            anchors.leftMargin: root.horizontalPadding
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: root.removable ? removeBtn.left : parent.right
            anchors.rightMargin: root.removable ? Tokens.spaceXS + 2 : root.horizontalPadding
            height: parent.height
            implicitWidth: row.implicitWidth

            Row {
                id: row
                anchors.verticalCenter: parent.verticalCenter
                spacing: Tokens.spaceXS

                Text {
                    text: root.icon
                    visible: root.icon !== ""
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontFootnote
                    color: root.selected ? Tokens.accent : Tokens.textSecondary
                }
                Text {
                    text: root.text
                    visible: root.text !== ""
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontFootnote
                    font.weight: root.selected ? Font.DemiBold : Font.Normal
                    color: root.selected ? Tokens.accent : Tokens.textPrimary
                }
            }

            TapHandler {
                enabled: root.enabled
                onTapped: root.clicked()
            }
        }

        // 删除按钮（与内容区平级，命中区独立）
        Item {
            id: removeBtn
            visible: root.removable
            width: root.removeSize
            height: root.removeSize
            anchors.right: parent.right
            anchors.rightMargin: root.horizontalPadding
            anchors.verticalCenter: parent.verticalCenter

            AppIcon {
                anchors.centerIn: parent
                name: "close"
                size: 12
                color: root.selected ? Tokens.accent : Tokens.textSecondary
            }

            TapHandler {
                enabled: root.enabled
                onTapped: root.removeRequested()
            }
        }
    }
}
