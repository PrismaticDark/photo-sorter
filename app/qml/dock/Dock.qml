import QtQuick
import QtQuick.Controls
import glass

/*
 * Dock —— 右下角悬浮圆形工具坞。
 *
 * 收起时只有一颗主按钮；点击后快捷按钮从主按钮位置**逐个错峰弹出**到上方，
 * 每一项旁边带中文标签（按钮含义一眼可读），鼠标悬停还有 ToolTip。
 *
 * 修过的坑：
 *   * 旧版收起的按钮只是 opacity: 0，仍在布局里、仍能接收点击 ——
 *     表现为「点右下角附近的照片会莫名其妙触发动作 / 按钮重叠」。
 *     现在 collapsed 时 visible=false 且 enabled=false。
 *   * 旧版展开动画是「每个 delegate 各自 Behavior」，由于按钮一直可见、
 *     起始状态就是最终布局，观感就是秒变。现在统一由 progress（0..1）推导
 *     位置 / 透明度 / 缩放，并按 index 错峰，展开与收起走同一条曲线。
 *   * 旧版主按钮图标在 close / grid 之间硬切，现在做成交叉淡入。
 */
Item {
    id: root

    width: 54
    height: 54

    property bool expanded: false
    property Item backdrop: null
    property int badgeCount: 0
    // 按钮动作 id 顺序（由设置 → 工具坞配置，持久化）
    property var actions: (settingsBridge && settingsBridge.dockButtons
                           && settingsBridge.dockButtons.length)
                          ? settingsBridge.dockButtons
                          : ["review", "viewer", "undo", "settings"]

    readonly property int itemSize: 46
    readonly property int itemGap: 10
    readonly property int itemPitch: itemSize + itemGap
    readonly property int itemCount: actions ? actions.length : 0

    // 展开进度：0 = 完全收起，1 = 完全展开
    property real progress: 0.0
    onExpandedChanged: {
        motion.stop();
        motion.from = progress;
        motion.to = expanded ? 1 : 0;
        motion.duration = Math.max(1, Math.round((expanded ? 620 : 320) * Math.abs(motion.to - progress)));
        motion.start();
    }
    NumberAnimation {
        id: motion
        target: root
        property: "progress"
        // 按钮各自应用回弹曲线，整体匀速，避免前半程加速两次。
        easing.type: Easing.Linear
    }

    signal reviewRequested()
    signal viewerRequested()
    signal undoRequested()
    signal settingsRequested()
    signal markDeleteRequested()
    signal selectAllRequested()

    function iconFor(id) {
        if (id === "review") return "review";
        if (id === "viewer") return "viewer";
        if (id === "undo") return "undo";
        if (id === "settings") return "settings";
        if (id === "markDelete") return "trash";
        if (id === "selectAll") return "selectAll";
        return "apps";
    }

    function labelFor(id) {
        var list = settingsBridge ? settingsBridge.dockActions : null;
        if (list) {
            for (var i = 0; i < list.length; ++i) {
                var a = list[i];
                if (a && String(a.id) === String(id))
                    return String(a.label || id);
            }
        }
        return String(id);
    }

    function activate(id) {
        if (id === "review") root.reviewRequested();
        else if (id === "viewer") root.viewerRequested();
        else if (id === "undo") root.undoRequested();
        else if (id === "settings") root.settingsRequested();
        else if (id === "markDelete") root.markDeleteRequested();
        else if (id === "selectAll") root.selectAllRequested();
        root.expanded = false;
    }

    // 带一点回弹的缓出，弹出时有「弹簧」感
    function easeOutBack(x) {
        var c1 = 1.70158;
        var c3 = c1 + 1;
        return 1 + c3 * Math.pow(x - 1, 3) + c1 * Math.pow(x - 1, 2);
    }

    // 第 index 项的本地进度：越靠上的按钮越晚启动（错峰）
    function itemT(index) {
        var stagger = 0.09;
        var total = 1 + stagger * Math.max(0, root.itemCount - 1);
        var v = (root.progress * total - stagger * index);
        return Math.max(0, Math.min(1, v));
    }

    // ================================================================ 主按钮
    Item {
        id: mainBtn
        width: 54
        height: 54
        scale: mainHover.hovered ? 1.05 : 1.0
        transformOrigin: Item.Center
        Behavior on scale {
            NumberAnimation {
                duration: Tokens.durFast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Tokens.easeBack
            }
        }

        GlassSurface {
            anchors.fill: parent
            radius: 27
            backdrop: null
            blurEnabled: false
            // 主按钮用强调色实心填充：一眼能看出它是「总开关」，且跟随主题
            flatColor: mainHover.hovered ? Qt.lighter(Tokens.accent, 1.12) : Tokens.accent
            tintColor: "transparent"
            tintStrength: 0
            rimColor: Tokens.accent
            rimIntensity: 0.0
            elevation: 10
        }

        // 图标交叉淡入：收起时是「应用」九宫格，展开后变成关闭
        AppIcon {
            anchors.centerIn: parent
            name: "apps"
            size: 24
            color: Tokens.accentText
            opacity: 1 - root.progress
        }
        AppIcon {
            anchors.centerIn: parent
            name: "close"
            size: 24
            color: Tokens.accentText
            opacity: root.progress
        }

        HoverHandler { id: mainHover }

        TapHandler {
            id: mainTap
            onTapped: root.expanded = !root.expanded
        }

        ToolTip.visible: mainHover.hovered
        ToolTip.text: root.expanded ? "收起快捷工具" : "快捷工具（点击展开）"
        ToolTip.delay: 300
    }

    // ================================================================ 快捷按钮列
    Repeater {
        model: root.actions

        delegate: Item {
            id: item
            required property string modelData
            required property int index

            readonly property real t: root.itemT(index)
            readonly property real eased: root.easeOutBack(t)

            width: root.itemSize
            height: root.itemSize
            x: (root.width - width) / 2
            // 收起时叠在主按钮上，展开时错峰滑到自己的槽位
            y: (root.height - height)
               + (-(index + 1) * root.itemPitch - (root.height - height)) * eased
            opacity: Math.max(0, Math.min(1, t * 1.6))
            scale: 0.55 + 0.45 * eased
            transformOrigin: Item.Center

            // 关键：收起后必须真正不可见、不可点，否则会点到下面的照片
            visible: root.expanded || root.progress > 0.01
            enabled: root.expanded && t >= 0.6

            GlassSurface {
                anchors.fill: parent
                radius: root.itemSize / 2
                backdrop: null
                blurEnabled: false
                flatColor: itemHover.hovered ? Tokens.surfaceRaised : Tokens.surface
                rimColor: itemHover.hovered ? Tokens.accent : Tokens.separatorStrong
                elevation: 6
            }

            AppIcon {
                anchors.centerIn: parent
                name: root.iconFor(item.modelData)
                size: Tokens.iconMD
                color: itemHover.hovered ? Tokens.accent : Tokens.textPrimary
                scale: itemHover.hovered ? 1.1 : 1.0
                Behavior on scale {
                    NumberAnimation {
                        duration: Tokens.durFast
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: Tokens.easeBack
                    }
                }
            }

            // 左侧文字标签：展开时显示，说明这个按钮是干什么的
            Rectangle {
                id: labelPill
                anchors.right: parent.left
                anchors.rightMargin: Tokens.spaceS
                anchors.verticalCenter: parent.verticalCenter
                height: 26
                width: labelText.implicitWidth + Tokens.spaceM * 2
                radius: 13
                color: Tokens.surface
                border.width: 1
                border.color: Tokens.separatorStrong
                opacity: item.t
                visible: item.t > 0.02

                Text {
                    id: labelText
                    anchors.centerIn: parent
                    text: root.labelFor(item.modelData)
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontData
                    color: Tokens.textPrimary
                }

                TapHandler {
                    onTapped: root.activate(item.modelData)
                }
            }

            // 待处理数量角标（仅核对清单）
            Rectangle {
                visible: item.modelData === "review" && root.badgeCount > 0
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.rightMargin: -2
                anchors.topMargin: -2
                width: 18
                height: 18
                radius: 9
                color: Tokens.danger

                Text {
                    anchors.centerIn: parent
                    text: root.badgeCount > 99 ? "99+" : String(root.badgeCount)
                    font.family: Tokens.fontFamily
                    font.pixelSize: 10
                    font.weight: Font.Bold
                    color: "#FFFFFF"
                }
            }

            HoverHandler { id: itemHover }

            TapHandler {
                onTapped: root.activate(item.modelData)
            }

            ToolTip.visible: itemHover.hovered && root.expanded
            ToolTip.text: root.labelFor(item.modelData)
            ToolTip.delay: 500
        }
    }
}
