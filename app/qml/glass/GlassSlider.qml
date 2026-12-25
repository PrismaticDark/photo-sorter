import QtQuick
import glass

/*
 * GlassSlider —— Apple 风格滑块。
 *
 * 数值模型：
 *   value 是归一化位置 0..1；from/to 只是数值展示区间
 *
 * 动效：
 *   - 点击轨道跳转：value 用 200ms easeOut 动画过去
 *   - 拖动中：value 立即跟随
 *   - 手柄：拖动时略微放大
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property real value: 0.0                 // 0..1
    property real from: 0.0
    property real to: 1.0
    property string label: ""
    property bool showValue: false
    property Item backdrop: null

    signal editFinished()

    // ------------------------------------------------------------------
    // 内部
    // ------------------------------------------------------------------
    readonly property real handleSize: 18
    readonly property real trackHeight: 4
    property real shown: root.value
    property bool _pressed: false
    property bool _dragging: false
    property real _pressX: 0

    implicitWidth: 240
    implicitHeight: (label !== "" || showValue ? headerRow.implicitHeight + Tokens.spaceS : 0)
                   + trackHeight

    Behavior on shown {
        enabled: !root._dragging && !_jumpAnim.running
        NumberAnimation {
            duration: 200
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.easeOut
        }
    }

    // ------------------------------------------------------------------
    // 数值格式化
    // ------------------------------------------------------------------
    function _format() {
        var v = root.from + root.value * (root.to - root.from);
        return Math.abs(v - Math.round(v)) < 0.005 ? String(Math.round(v)) : v.toFixed(2);
    }

    function _setFromX(x) {
        var travel = Math.max(1, trackArea.width - handleSize);
        var v = (x - handleSize / 2) / travel;
        root.value = Math.max(0, Math.min(1, v));
    }

    // ------------------------------------------------------------------
    // 标签行
    // ------------------------------------------------------------------
    Item {
        id: headerRow
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: label !== "" || showValue ? implicitHeight : 0
        visible: label !== "" || showValue

        Text {
            id: labelText
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: root.label
            visible: root.label !== ""
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontFootnote
            color: Tokens.textSecondary
        }
        Text {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: root._format()
            visible: root.showValue
            font.family: Tokens.fontMono
            font.pixelSize: Tokens.fontFootnote
            color: Tokens.textPrimary
        }
        implicitHeight: Math.max(labelText.implicitHeight, 14)
    }

    // ------------------------------------------------------------------
    // 轨道
    // ------------------------------------------------------------------
    Item {
        id: trackArea
        anchors.top: headerRow.bottom
        anchors.topMargin: root.label !== "" || root.showValue ? Tokens.spaceS : 0
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.trackHeight

        // 下沉底槽
        Rectangle {
            anchors.fill: parent
            radius: root.trackHeight / 2
            color: Tokens.surfaceSunken
            border.width: 1
            border.color: Tokens.separator
        }

        // 填充段
        Rectangle {
            id: fill
            height: root.trackHeight
            width: Math.max(0, Math.min(1, root.shown)) * parent.width
            radius: root.trackHeight / 2
            color: Tokens.accent
            Behavior on width {
                enabled: !root._dragging && !_jumpAnim.running
                NumberAnimation {
                    duration: 200
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.easeOut
                }
            }
        }

        // 手柄
        Rectangle {
            id: handle
            width: root.handleSize
            height: root.handleSize
            radius: root.handleSize / 2
            color: "#FFFFFF"
            border.width: 1
            border.color: Tokens.separatorStrong
            anchors.verticalCenter: parent.verticalCenter
            x: root.shown * (parent.width - root.handleSize)
            scale: root._dragging ? 1.12 : 1.0
            Behavior on scale {
                NumberAnimation {
                    duration: Tokens.durFast
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.easeOut
                }
            }
            Behavior on x {
                enabled: !root._dragging && !_jumpAnim.running
                NumberAnimation {
                    duration: 200
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.easeOut
                }
            }
        }
    }

    // ------------------------------------------------------------------
    // 命中区
    // ------------------------------------------------------------------
    Item {
        id: hitArea
        anchors.top: trackArea.top
        anchors.bottom: trackArea.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.topMargin: -10
        anchors.bottomMargin: -10

        MouseArea {
            id: mouse
            anchors.fill: parent
            enabled: root.enabled
            cursorShape: Qt.PointingHandCursor
            preventStealing: true

            onPressed: function(m) {
                root._pressed = true
                root._pressX = m.x
                root._dragging = false
                _jumpAnim._pendingFinish = false
                var travel = Math.max(1, trackArea.width - root.handleSize)
                var v = Math.max(0, Math.min(1, (m.x - root.handleSize / 2) / travel))
                _jumpAnim.from = root.value
                _jumpAnim.to = v
                _jumpAnim.start()
            }
            onPositionChanged: function(m) {
                if (!root._pressed)
                    return
                if (!root._dragging && Math.abs(m.x - root._pressX) > 2) {
                    _jumpAnim._pendingFinish = false
                    _jumpAnim.stop()
                    root._dragging = true
                }
                if (root._dragging)
                    root._setFromX(m.x)
            }
            onReleased: {
                root._pressed = false
                root._dragging = false
                if (_jumpAnim.running) {
                    _jumpAnim._pendingFinish = true
                } else {
                    root.editFinished()
                }
            }
            onCanceled: {
                root._pressed = false
                root._dragging = false
                _jumpAnim._pendingFinish = false
            }
        }
    }

    NumberAnimation {
        id: _jumpAnim
        property bool _pendingFinish: false
        target: root
        property: "value"
        duration: 200
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Tokens.easeOut
        onFinished: {
            if (_pendingFinish) {
                _pendingFinish = false
                root.editFinished()
            }
        }
    }
}
