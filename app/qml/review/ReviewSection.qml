import QtQuick
import glass
import review

/*
 * ReviewSection —— 核对清单里的一个分区（待删除 / 待收藏 / 大文件）。
 *
 * 标题行：色点 + 标题 + 数量 + 右侧说明；下面是逐行 ReviewRow。
 * 单独写成文件而不是内联 component：qmllint 对内联 component 有解析问题。
 */
Item {
    id: root

    property string title: ""
    property string subtitle: ""
    property var entries: []
    property bool warn: false
    property bool showDest: false

    signal unmarkRequested(string path)
    signal previewRequested(int mid)
    signal hoverPhoto(int mid)

    readonly property int count: entries ? entries.length : 0

    implicitHeight: col.implicitHeight

    Column {
        id: col
        width: parent.width
        spacing: Tokens.spaceXS

        Row {
            width: parent.width
            spacing: Tokens.spaceS

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 6
                height: 6
                radius: 3
                color: root.warn ? Tokens.warning : (root.showDest ? Tokens.markAmber : Tokens.danger)
            }
            Text {
                text: root.title
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontCallout
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "（" + root.count + "）"
                font.family: Tokens.fontMono
                font.pixelSize: Tokens.fontFootnote
                color: Tokens.textSecondary
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.subtitle
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontCaption
                color: Tokens.textTertiary
            }
        }

        Column {
            width: parent.width
            spacing: 2

            Repeater {
                model: root.entries
                delegate: ReviewRow {
                    required property var modelData
                    width: col.width
                    height: 54
                    entry: modelData
                    onPreviewRequested: mid => root.previewRequested(mid)
                    onHoverPhoto: mid => root.hoverPhoto(mid)
                    highlighted: root.warn === true
                    showDest: root.showDest === true
                    onUnmarkRequested: function (path) { root.unmarkRequested(path); }
                }
            }

            Item {
                width: parent.width
                height: 26
                visible: root.count === 0
                Text {
                    anchors.centerIn: parent
                    text: "这一类没有文件"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontFootnote
                    color: Tokens.textTertiary
                }
            }
        }
    }
}
