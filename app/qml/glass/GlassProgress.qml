import QtQuick
import glass

/*
 * GlassProgress —— Apple 风格进度条。
 *
 *   - 确定态：一条细轨道 + 强调色填充
 *   - 不确定态：一条循环流动的浅色光带
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property real value: 0.0                 // 0..1
    property string label: ""
    property string detail: ""
    property bool indeterminate: false
    property Item backdrop: null

    // ------------------------------------------------------------------
    // 内部
    // ------------------------------------------------------------------
    readonly property real barHeight: 6
    property real shown: root.value
    property real _flow: 0

    implicitWidth: 260
    readonly property bool hasHeader: root.label !== "" || root._readout !== ""
    implicitHeight: hasHeader ? (header.implicitHeight + Tokens.spaceS + barHeight) : barHeight

    Behavior on shown {
        NumberAnimation {
            duration: Tokens.durMed
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.easeOut
        }
    }

    readonly property string _readout: detail !== ""
        ? detail
        : (indeterminate ? "" : Math.round(root.value * 100) + "%")

    // ------------------------------------------------------------------
    // 标签行
    // ------------------------------------------------------------------
    Item {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: implicitHeight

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
            text: root._readout
            visible: root._readout !== ""
            font.family: Tokens.fontMono
            font.pixelSize: Tokens.fontFootnote
            color: Tokens.textPrimary
        }
        visible: root.hasHeader
        implicitHeight: root.hasHeader ? Math.max(labelText.implicitHeight, 14) : 0
    }

    // ------------------------------------------------------------------
    // 进度条
    // ------------------------------------------------------------------
    Item {
        id: bar
        anchors.top: root.hasHeader ? header.bottom : undefined
        anchors.topMargin: root.hasHeader ? Tokens.spaceS : 0
        anchors.verticalCenter: root.hasHeader ? undefined : parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.barHeight
        clip: true

        Rectangle {
            anchors.fill: parent
            radius: root.barHeight / 2
            color: Tokens.surfaceSunken
            border.width: 1
            border.color: Tokens.separator
        }

        Rectangle {
            id: fill
            visible: !root.indeterminate
            height: root.barHeight
            width: Math.max(0, Math.min(1, root.shown)) * parent.width
            radius: root.barHeight / 2
            color: Tokens.accent
        }

        // 不确定进度：循环流动的光带
        Rectangle {
            id: band
            visible: root.indeterminate
            width: Math.max(40, parent.width * 0.32)
            height: root.barHeight
            radius: root.barHeight / 2
            color: Tokens.accent
            opacity: 0.35
            x: _bandX
            y: 0

            readonly property real _bandX: (root._flow <= 1 ? root._flow : 2 - root._flow)
                                          * (parent.width + width) - width
        }
    }

    NumberAnimation {
        id: flow
        target: root
        property: "_flow"
        from: 0
        to: 2
        duration: 2200
        loops: Animation.Infinite
        running: root.indeterminate && root.visible
        easing.type: Easing.InOutQuad
    }
}
