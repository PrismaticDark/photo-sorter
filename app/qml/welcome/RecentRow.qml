import QtQuick
import glass

/*
 * RecentRow —— 欢迎页「最近使用」列表的一行。
 *
 * 交互：
 *   - 单击：打开该工作目录（activated）
 *   - 按住向右拖动：前景按钮跟手右移，露出左侧删除区；超过阈值松手即删除
 *   - 未过阈值松手：柔和滑回原位
 *
 * 只做横向手势，纵向滚动交给外层 ListView（滚轮 / 触摸滑动）。
 */
Item {
    id: row

    property string path: ""
    property real deleteThreshold: 84
    // 由外层 ListView delegate 给定 width / height

    signal activated()
    signal removeRequested()

    // 0 = 完全就位；> 0 表示被向右拖出了一段
    property real offset: 0.0
    property bool removing: false
    readonly property bool armed: offset >= deleteThreshold
    readonly property bool hovered: mouse.containsMouse
    readonly property bool dragging: mouse.dragging

    // ------------------------------------------------------------------
    // 底层：右划时从左侧露出的删除区
    // ------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        radius: Tokens.radiusM
        // 只有真正右划露出时才显示删除底色。以前一直铺满、前景又是
        // 半透明的 Tokens.fill，红色会整行透出来，常驻「变红」。
        visible: row.offset > 0.5
        color: row.armed ? Tokens.danger : Tokens.dangerSoft
        Behavior on color {
            ColorAnimation { duration: Tokens.durFast }
        }

        Row {
            anchors.left: parent.left
            anchors.leftMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6
            opacity: Math.min(1.0, row.offset / 24.0)

            AppIcon {
                anchors.verticalCenter: parent.verticalCenter
                name: "trash"
                size: 14
                color: row.armed ? "#FFFFFF" : Tokens.danger
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: row.armed ? "松开删除" : "右划删除"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontData
                font.weight: Font.DemiBold
                color: row.armed ? "#FFFFFF" : Tokens.danger
            }
        }
    }

    // ------------------------------------------------------------------
    // 前景按钮
    // ------------------------------------------------------------------
    Rectangle {
        id: content
        width: row.width
        height: row.height
        x: row.offset
        radius: Tokens.radiusM
        // 前景用不透明 surface 卡片：半透明的 fill 会让底层删除区透色
        color: (row.hovered && !row.removing) ? Tokens.surfaceSunken : Tokens.surface
        border.width: 1
        border.color: row.hovered ? Tokens.separatorStrong : Tokens.separator

        Behavior on color {
            ColorAnimation { duration: Tokens.durFast }
        }
        Behavior on border.color {
            ColorAnimation { duration: Tokens.durFast }
        }

        Text {
            anchors.left: parent.left
            anchors.leftMargin: 14
            anchors.right: parent.right
            anchors.rightMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            text: row.path
            elide: Text.ElideMiddle
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontData
            color: Tokens.textPrimary
        }
    }

    // ------------------------------------------------------------------
    // 手势 / 点击
    // ------------------------------------------------------------------
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        enabled: !row.removing
        cursorShape: dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
        preventStealing: false

        property real pressX: 0
        property real pressY: 0
        property real startOffset: 0
        property bool dragging: false
        property bool swipeMoved: false

        onPressed: function (m) {
            offsetAnim.stop();
            pressX = m.x;
            pressY = m.y;
            startOffset = row.offset;
            dragging = false;
            swipeMoved = false;
        }
        onPositionChanged: function (m) {
            // hoverEnabled 下未按下时的悬停移动也会触发 onPositionChanged，
            // 必须只在按住状态才处理，否则鼠标划过列表就会误触发右划
            if (!pressed || row.removing)
                return;
            var dx = m.x - pressX;
            var dy = m.y - pressY;
            if (!dragging) {
                // 先判定方向：横向意图明显才开始拖动，避免抢走纵向滚动
                if (Math.abs(dx) > 8 && Math.abs(dx) > Math.abs(dy) * 1.15) {
                    dragging = true;
                    swipeMoved = true;
                } else {
                    return;
                }
            }
            var next = startOffset + dx;
            row.offset = Math.max(0, Math.min(row.width, next));
        }
        onReleased: {
            if (row.removing)
                return;
            var wasDragging = dragging;
            dragging = false;
            if (!wasDragging) {
                // 在删除区露出的状态下单击任意处：收回，不触发进入
                if (row.offset > 0.5) {
                    swipeMoved = true;
                    row.springBack();
                }
                return;
            }
            if (row.offset >= row.deleteThreshold)
                row.commitRemove();
            else
                row.springBack();
        }
        onCanceled: {
            dragging = false;
            if (!row.removing && row.offset > 0)
                row.springBack();
        }
        onClicked: {
            if (!swipeMoved && !row.removing)
                row.activated();
        }
        // 滚轮必须继续传给外层 ListView，不能在这里被吞掉
        onWheel: function (wheel) {
            wheel.accepted = false;
        }
    }

    NumberAnimation {
        id: offsetAnim
        target: row
        property: "offset"
        duration: 280
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Tokens.easeSettle
    }

    ParallelAnimation {
        id: exitAnim
        NumberAnimation {
            target: row
            property: "offset"
            to: row.width
            duration: 200
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.easeOut
        }
        NumberAnimation {
            target: row
            property: "opacity"
            from: 1.0
            to: 0.0
            duration: 200
            easing.type: Easing.OutCubic
        }
        onFinished: row.removeRequested()
    }

    function springBack() {
        offsetAnim.stop();
        offsetAnim.to = 0;
        offsetAnim.restart();
    }

    function commitRemove() {
        if (row.removing)
            return;
        row.removing = true;
        offsetAnim.stop();
        exitAnim.restart();
    }
}
