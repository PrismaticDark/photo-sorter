import QtQuick
import glass

/*
 * ViewerBottomBar —— 查看器底部可点击操作条。
 *
 * 兼具鼠标点击与快捷键提示：
 *   上一张 / 下一张 / 删除 / 待定 / 分类快捷键 / 撤销 / 核对清单。
 * 完全使用 Tokens 配色，在浅色与深色主题下都清晰协调。
 */
Item {
    id: root

    property var bridge: null
    property Item backdrop: null
    property int markedCount: 0

    signal reviewRequested()

    implicitHeight: categories.length ? 96 : 56
    visible: bridge !== null && Number(bridge.count || 0) > 0

    readonly property var hints: bridge ? bridge.shortcutHints : ({})
    readonly property int undoCount: bridge ? Number(bridge.undoDepth || 0) : 0
    readonly property var info: bridge ? bridge.current : ({})
    readonly property string markState: (info && info.markState) ? String(info.markState) : ""
    readonly property bool isMarkedDelete: markState === "delete"

    // 动态收藏分类（来自 config.favorite_categories）
    readonly property var categories: bridge ? bridge.categoryList : []



    // 「上一张」当前绑定的键（未绑定时为空，按钮就不显示括号提示）
    readonly property string prevHint: root.hintKey("prev", "")

    function hintKey(name, fallback) {
        if (hints && hints[name] && String(hints[name]).length > 0)
            return String(hints[name]);
        return fallback;
    }

    // 分类常驻一行，键位直接取自当前配置；较长列表可以横向滚动。
    ListView {
        id: categoriesBar
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: barBody.top
        anchors.bottomMargin: 6
        height: 32
        width: Math.max(1, Math.min(parent.width - 40, contentWidth))
        orientation: ListView.Horizontal
        clip: true
        spacing: 6
        model: root.categories
        delegate: GlassButton {
            required property var modelData
            height: 30
            fontSize: Tokens.fontData
            horizontalPadding: 12
            text: modelData.name + (modelData.shortcutLabel ? "  " + modelData.shortcutLabel : "")
                + (modelData.mode === "copy" ? " · 复制" : " · 移动")
            primary: root.markState === ("fav:" + modelData.id)
            onClicked: root.bridge.favoriteCategory(modelData.id)
        }
        WheelHandler {
            onWheel: function(event) {
                categoriesBar.contentX = Math.max(0, Math.min(categoriesBar.contentWidth - categoriesBar.width,
                    categoriesBar.contentX - event.angleDelta.y));
                event.accepted = true;
            }
        }
    }

    // -------------------------------------------------------------- 底部悬浮胶囊工具条
    Rectangle {
        id: barBody
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Tokens.spaceM
        height: 44
        width: Math.min(parent.width - Tokens.spaceXL * 2, btnRow.implicitWidth + Tokens.spaceL * 2)
        radius: Tokens.radiusXL
        color: Tokens.surface
        border.width: 1
        border.color: Tokens.separator

        Row {
            id: btnRow
            anchors.centerIn: parent
            spacing: Tokens.spaceS

            GlassButton {
                text: "上一张" + (root.prevHint !== "" ? " (" + root.prevHint + ")" : "")
                icon: "chevronLeft"
                fontSize: Tokens.fontCaption
                horizontalPadding: 10
                verticalPadding: 0
                height: 30
                // 第一张也可点：bridge.prev() 会循环到末张
                enabled: root.bridge !== null
                onClicked: if (root.bridge) root.bridge.prev()
            }

            GlassButton {
                text: "下一张" + (root.hintKey("next", "") !== ""
                                  ? " (" + root.hintKey("next", "") + ")" : "")
                icon: "chevronRight"
                fontSize: Tokens.fontCaption
                horizontalPadding: 10
                verticalPadding: 0
                height: 30
                onClicked: if (root.bridge) root.bridge.next()
            }

            Rectangle {
                width: 1
                height: 18
                anchors.verticalCenter: parent.verticalCenter
                color: Tokens.separator
            }

            GlassButton {
                text: root.isMarkedDelete
                      ? "取消删除"
                      : ("删除" + (root.hintKey("mark_delete", "") !== ""
                                   ? " (" + root.hintKey("mark_delete", "") + ")" : ""))
                danger: root.isMarkedDelete
                fontSize: Tokens.fontCaption
                horizontalPadding: 10
                verticalPadding: 0
                height: 30
                onClicked: {
                    if (!root.bridge) return;
                    if (root.isMarkedDelete)
                        root.bridge.clearMark();
                    else
                        root.bridge.markDelete();
                }
            }

            GlassButton {
                text: (root.markState === "pending" ? "取消待定" : "待定")
                      + (root.hintKey("mark_pending", "") ? " (" + root.hintKey("mark_pending", "") + ")" : "")
                primary: root.markState === "pending"
                fontSize: Tokens.fontData
                height: 30
                onClicked: root.bridge.markPending()
            }

            GlassButton {
                text: "撤销" + (root.hintKey("undo","") ? " " + root.hintKey("undo","") : "")
                      + (root.undoCount > 0 ? " · " + root.undoCount : "")
                fontSize: Tokens.fontCaption
                horizontalPadding: 10
                verticalPadding: 0
                height: 30
                enabled: root.undoCount > 0
                onClicked: if (root.bridge) root.bridge.undo()
            }

            Rectangle {
                width: 1
                height: 18
                anchors.verticalCenter: parent.verticalCenter
                color: Tokens.separator
            }

            GlassButton {
                text: root.markedCount > 0
                      ? ("核对清单 (" + root.markedCount + ")")
                      : "核对清单"
                primary: root.markedCount > 0
                fontSize: Tokens.fontCaption
                horizontalPadding: 12
                verticalPadding: 0
                height: 30
                onClicked: {
                    root.reviewRequested();
                }
            }
        }
    }
}
