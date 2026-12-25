import QtQuick
import glass

/*
 * GlassScrollBar —— 自绘竖向滚动条。
 *
 * 为什么不用 QtQuick.Controls 的 ScrollBar：
 *   Windows 上默认走原生（Vista）风格，它不允许定制 contentItem / background，
 *   定制会刷 warning 并退回原生外观，和整套玻璃 UI 不搭；这里直接自己画。
 *
 * 用法：作为 Flickable 的兄弟节点浮在右边（不能写成 Flickable 的子项——
 *       Flickable 的默认属性是 contentItem，会被塞进滚动内容区）。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property Flickable flickable: null
    property int thickness: 5
    property color handleColor: Tokens.textTertiary

    // ------------------------------------------------------------------
    // 状态
    // ------------------------------------------------------------------
    readonly property bool needed: flickable !== null
                                    && flickable.contentHeight > flickable.height + 2
    readonly property real ratio: (flickable && flickable.contentHeight > 0)
                                  ? flickable.height / flickable.contentHeight : 1

    visible: needed

    // ------------------------------------------------------------------
    // 滑块
    // ------------------------------------------------------------------
    Rectangle {
        id: handle
        width: root.thickness
        height: Math.max(30, root.height * root.ratio)
        radius: width / 2
        color: root.handleColor
        opacity: mouse.containsMouse ? 0.85 : 0.5
        anchors.horizontalCenter: parent.horizontalCenter
        y: {
            if (!root.flickable)
                return 0;
            var travel = Math.max(1, root.flickable.contentHeight - root.flickable.height);
            var maxY = Math.max(0, root.height - height);
            return Math.max(0, Math.min(maxY, (-root.flickable.contentY) / travel * maxY));
        }

        Behavior on opacity {
            NumberAnimation { duration: Tokens.durFast }
        }
    }

    // ------------------------------------------------------------------
    // 拖动
    // ------------------------------------------------------------------
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.needed ? Qt.PointingHandCursor : Qt.ArrowCursor

        property real _pressY: 0
        property real _pressContentY: 0

        onPressed: function (mouse) {
            _pressY = mouse.y;
            _pressContentY = root.flickable ? root.flickable.contentY : 0;
        }
        onPositionChanged: function (mouse) {
            if (!pressed || !root.flickable)
                return;
            var dy = mouse.y - _pressY;
            var scale = root.flickable.contentHeight / Math.max(1, root.height);
            root.flickable.contentY = _pressContentY - dy * scale;
        }
    }
}
