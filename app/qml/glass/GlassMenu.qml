import QtQuick
import glass

/*
 * GlassMenu —— 玻璃风弹出菜单（替代系统原生的 QtQuick.Controls.Menu）。
 *
 * 视觉语言与 GlassButton / GlassDialog / 排序菜单保持一致：
 *   * 圆角浮层 + 1px 细描边 + 柔和投影（GlassSurface），不用重阴影；
 *   * 短促克制的入场动效（淡入 + 0.95→1 缩放 + 轻微落位），退场同样利落；
 *   * 菜单项圆角悬停高亮、按下微缩，支持禁用态、危险项（红色）与分组分隔线；
 *   * 颜色全部取自 Tokens，浅色 / 深色主题自动适配。
 *
 * 行为约定：
 *   * popup(x, y)：以父坐标系里的 (x, y)（通常是鼠标点击点）为锚点弹出，
 *     自动夹在父区域边界内；下方 / 右侧空间不足时翻转展开方向；
 *   * popupCenter()：在父区域中央弹出（批量操作二选一之类）；
 *   * 点击菜单外任意位置（任意鼠标键）只关闭菜单，不把点击传给下层；
 *   * Esc：外层通过 cancel() / close() 关闭菜单，选择保持不变；
 *   * 选中菜单项：先收起菜单，再发出 triggered(index)；
 *   * visible 在整个显示期间（含退场动画）保持 true，供外部 activeDialog 判断。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    // 菜单项数组：[{ text, enabled?, danger?, checked?, icon?, separatorBefore? }]
    property var items: []
    // 菜单面板宽度（按最长文案调整）
    property real menuWidth: 208
    // 单个菜单项高度
    property real itemHeight: 34
    // 菜单项与面板边缘的内边距
    property real padding: 6
    // 是否处于展开状态；置 false 会播放退场动画
    property bool opened: false

    signal triggered(int index)

    // ------------------------------------------------------------------
    // 内部状态
    // ------------------------------------------------------------------
    anchors.fill: parent
    z: 900
    visible: opened || _linger
    enabled: opened

    property bool _linger: false
    property real _posX: 0
    property real _posY: 0
    // 展开锚点：0 = 左/上，1 = 右/下，0.5 = 居中（决定缩放原点与落位方向）
    property real _anchorX: 0
    property real _anchorY: 0

    readonly property real separatorHeight: 11
    readonly property real panelHeight: contentHeight() + padding * 2

    function contentHeight() {
        var arr = root.items || []
        var h = arr.length * root.itemHeight
        for (var i = 0; i < arr.length; ++i) {
            if (arr[i] && arr[i].separatorBefore === true)
                h += root.separatorHeight
        }
        return h
    }

    function popup(px, py) {
        var w = root.menuWidth
        var h = root.panelHeight
        var margin = 8
        var flipX = px + w + margin > root.width && px - w - margin >= 0
        var flipY = py + h + margin > root.height && py - h - margin >= 0
        var x = flipX ? px - w : px
        var y = flipY ? py - h : py
        root._posX = Math.max(margin, Math.min(x, root.width - w - margin))
        root._posY = Math.max(margin, Math.min(y, root.height - h - margin))
        root._anchorX = flipX ? 1 : 0
        root._anchorY = flipY ? 1 : 0
        root._linger = true
        root.opened = true
    }

    function popupCenter() {
        root._posX = Math.max(8, Math.round((root.width - root.menuWidth) / 2))
        root._posY = Math.max(8, Math.round((root.height - root.panelHeight) / 2))
        root._anchorX = 0.5
        root._anchorY = 0.5
        root._linger = true
        root.opened = true
    }

    function close() {
        if (!root.opened)
            return
        root.opened = false
    }

    // 与 GlassDialog 的 cancel() 同名，供 handleBack 的 activeDialog 分支统一调用
    function cancel() {
        root.close()
    }

    function activate(index) {
        var arr = root.items || []
        var item = arr[index]
        if (!item || item.enabled === false)
            return
        root.close()
        root.triggered(index)
    }

    onOpenedChanged: {
        if (root.opened) {
            exitTimer.stop()
            root._linger = true
        } else {
            exitTimer.restart()
        }
    }

    Timer {
        id: exitTimer
        interval: Tokens.durExit + 30
        repeat: false
        onTriggered: if (!root.opened) root._linger = false
    }

    // ------------------------------------------------------------------
    // 全屏透明遮罩：吞掉点击与滚轮，点击菜单外只关闭菜单、不透传
    // ------------------------------------------------------------------
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onPressed: root.close()
        onWheel: function(wheel) { wheel.accepted = true }
    }

    // ------------------------------------------------------------------
    // 菜单面板
    // ------------------------------------------------------------------
    GlassSurface {
        id: panel
        x: root._posX
        y: root._posY
        width: root.menuWidth
        height: root.panelHeight
        radius: Tokens.radiusL
        elevation: 16
        backdrop: null
        blurEnabled: false
        flatColor: Tokens.surfaceRaised
        rimColor: Tokens.separatorStrong

        opacity: root.opened ? 1 : 0
        scale: root.opened ? 1 : 0.95
        transformOrigin: {
            if (root._anchorX === 0.5 && root._anchorY === 0.5)
                return Item.Center
            if (root._anchorX > 0.5)
                return root._anchorY > 0.5 ? Item.BottomRight : Item.TopRight
            return root._anchorY > 0.5 ? Item.BottomLeft : Item.TopLeft
        }
        transform: Translate {
            y: root.opened ? 0
               : root._anchorY === 0.5 ? 0 : (root._anchorY > 0.5 ? -5 : 5)
            Behavior on y {
                NumberAnimation {
                    duration: root.opened ? Tokens.durFast : Tokens.durExit
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: root.opened ? Tokens.easeSettle : Tokens.easeExit
                }
            }
        }
        Behavior on opacity {
            NumberAnimation {
                duration: root.opened ? Tokens.durFast : Tokens.durExit
                easing.type: Easing.OutCubic
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: root.opened ? Tokens.durFast : Tokens.durExit
                easing.type: Easing.BezierSpline
                easing.bezierCurve: root.opened ? Tokens.easeSettle : Tokens.easeExit
            }
        }

        // 面板空白处吞掉点击，避免误关或穿透到下层照片
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onWheel: function(wheel) { wheel.accepted = true }
        }

        Column {
            id: listCol
            x: root.padding
            y: root.padding
            width: parent.width - root.padding * 2
            spacing: 0

            Repeater {
                model: root.items
                delegate: Item {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool usable: modelData.enabled !== false
                    readonly property bool dangerItem: modelData.danger === true
                    readonly property bool checkedItem: modelData.checked === true
                    readonly property bool hasSeparator: modelData.separatorBefore === true
                    readonly property color ink: !usable ? Tokens.textTertiary
                        : dangerItem ? Tokens.danger : Tokens.textPrimary

                    width: listCol.width
                    height: (hasSeparator ? root.separatorHeight : 0) + root.itemHeight

                    Rectangle {
                        visible: row.hasSeparator
                        x: 8
                        y: 5
                        width: parent.width - 16
                        height: 1
                        color: Tokens.separator
                    }

                    Rectangle {
                        id: rowBg
                        y: row.hasSeparator ? root.separatorHeight : 0
                        width: parent.width
                        height: root.itemHeight
                        radius: Tokens.radiusM
                        scale: rowTap.pressed ? 0.985 : 1
                        transformOrigin: Item.Center
                        color: (!row.usable || !rowHover.hovered)
                               ? "transparent"
                               : (row.dangerItem ? Tokens.dangerSoft : Tokens.fillHover)
                        Behavior on color { ColorAnimation { duration: 120 } }
                        Behavior on scale {
                            NumberAnimation {
                                duration: Tokens.durPress
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Tokens.easeOut
                            }
                        }

                        AppIcon {
                            id: icon
                            visible: String(row.modelData.icon || "") !== ""
                            x: 10
                            anchors.verticalCenter: parent.verticalCenter
                            name: String(row.modelData.icon || "")
                            size: 15
                            color: row.ink
                        }

                        Text {
                            anchors.left: icon.visible ? icon.right : parent.left
                            anchors.leftMargin: icon.visible ? 9 : 12
                            anchors.right: tick.visible ? tick.left : parent.right
                            anchors.rightMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            text: String(row.modelData.text || "")
                            elide: Text.ElideRight
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontBody
                            font.weight: Font.Medium
                            color: row.ink
                        }

                        AppIcon {
                            id: tick
                            visible: row.checkedItem
                            anchors.right: parent.right
                            anchors.rightMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            name: "check"
                            size: 13
                            color: Tokens.accent
                        }

                        HoverHandler {
                            id: rowHover
                            enabled: row.usable
                            cursorShape: Qt.PointingHandCursor
                        }
                        TapHandler {
                            id: rowTap
                            enabled: row.usable
                            onTapped: root.activate(row.index)
                        }
                    }
                }
            }
        }
    }
}
