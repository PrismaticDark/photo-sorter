import QtQuick
import glass

Item {
    id: root
    property var bridge: null
    required property Item backdrop
    property int markedCount: 0
    signal reviewRequested()

    readonly property var hints: bridge ? bridge.shortcutHints : ({})
    readonly property int undoCount: bridge ? Number(bridge.undoDepth || 0) : 0
    readonly property var info: bridge ? bridge.current : ({})
    readonly property string markState: (info && info.markState) ? String(info.markState) : ""
    readonly property bool isMarkedDelete: markState === "delete"
    readonly property var categories: bridge ? bridge.categoryList : []

    implicitHeight: barBody.height + 24 + (categories.length ? categoryPill.height + 8 : 0)

    // 保留分类键位和横向滚动，较长的分类列表不挤占主操作栏。
    LiquidCapsule {
        id: categoryPill
        visible: root.categories.length > 0
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: barBody.top
        anchors.bottomMargin: 8
        height: 40
        width: Math.max(40, Math.min(root.width - 48, categoriesBar.contentWidth + 32))
        backdrop: root.backdrop

        ListView {
            id: categoriesBar
            anchors.fill: parent
            anchors.leftMargin: 16
            anchors.rightMargin: 16
            orientation: ListView.Horizontal
            clip: true
            spacing: 4
            model: root.categories
            delegate: LiquidAction {
                required property var modelData
                y: 4
                height: 32
                text: modelData.name + (modelData.mode === "copy" ? " · 复制" : " · 移动")
                hint: modelData.shortcutLabel || ""
                active: root.markState === ("fav:" + modelData.id)
                onClicked: root.bridge.favoriteCategory(modelData.id)
            }
            WheelHandler {
                onWheel: function(event) {
                    categoriesBar.contentX = Math.max(0, Math.min(categoriesBar.contentWidth - categoriesBar.width,
                        categoriesBar.contentX - event.angleDelta.y))
                    event.accepted = true
                }
            }
        }
    }

    LiquidCapsule {
        id: barBody
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 16
        height: 56
        width: btnRow.implicitWidth + 18
        backdrop: root.backdrop

        Row {
            id: btnRow
            anchors.centerIn: parent
            spacing: 3

            LiquidAction {
                text: "上一张"
                glyph: "chevronLeft"
                hint: root.hints.prev || ""
                onClicked: root.bridge.prev()
            }
            LiquidAction {
                text: "下一张"
                glyph: "chevronRight"
                hint: root.hints.next || ""
                onClicked: root.bridge.next()
            }
            Rectangle {
                width: 1; height: 20
                anchors.verticalCenter: parent.verticalCenter
                color: Tokens.separatorStrong
            }
            LiquidAction {
                text: root.isMarkedDelete ? "取消删除" : "删除"
                hint: root.hints.mark_delete || ""
                glyph: "trash"
                danger: root.isMarkedDelete
                highlighted: danger
                onClicked: root.isMarkedDelete ? root.bridge.clearMark() : root.bridge.markDelete()
            }
            LiquidAction {
                active: root.markState === "pending"
                text: active ? "取消待定" : "待定"
                hint: root.hints.mark_pending || ""
                glyph: "pending"
                onClicked: root.bridge.markPending()
            }
            LiquidAction {
                text: "撤销" + (root.undoCount ? " · " + root.undoCount : "")
                hint: root.hints.undo || ""
                glyph: "undo"
                enabled: root.undoCount > 0
                onClicked: root.bridge.undo()
            }
            Rectangle {
                width: 1; height: 20
                anchors.verticalCenter: parent.verticalCenter
                color: Tokens.separatorStrong
            }
            LiquidAction {
                text: "核对清单" + (root.markedCount ? " " + root.markedCount : "")
                glyph: "review"
                active: root.markedCount > 0
                onClicked: root.reviewRequested()
            }
        }
    }
}
