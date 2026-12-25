import QtQuick
import glass

/*
 * SliderRow —— 一行「标签 + 数值 + 滑块」。
 *
 * 数值展示自己做（valueText），因为 GlassSlider 的 value 是 0..1 归一化的，
 * from/to 只是线性展示区间，不适合对数刻度。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property string label: ""
    property string valueText: ""
    property real value: 0.0        // 0..1
    property string hint: ""

    signal moved(real value)
    signal committed(real value)

    implicitHeight: column.implicitHeight

    Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Tokens.spaceS

        Item {
            width: parent.width
            height: Math.max(labelText.implicitHeight, valueTextText.implicitHeight)

            Text {
                id: labelText
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: root.label
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontBody
                color: Tokens.textPrimary
            }

            Text {
                id: valueTextText
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: root.valueText
                font.family: Tokens.fontMono
                font.pixelSize: Tokens.fontFootnote
                color: Tokens.textSecondary
            }
        }

        GlassSlider {
            id: slider
            width: parent.width
            value: root.value
            onValueChanged: {
                if (Math.abs(value - root.value) > 0.0001)
                    root.moved(value)
            }
            onEditFinished: root.committed(slider.value)
        }

        Text {
            visible: root.hint !== ""
            width: parent.width
            text: root.hint
            wrapMode: Text.WordWrap
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontCaption
            color: Tokens.textTertiary
        }
    }

    // 外部把 value 改回来时（绑定被内部拖动打断过），同步回滑块
    onValueChanged: {
        if (Math.abs(slider.value - value) > 0.0001)
            slider.value = value
    }
}
