import QtQuick
import QtQuick.Controls
import glass
import settings
import "../ProjectInfo.js" as Project

/*
 * SettingsView —— 设置界面（根组件）。
 *
 * Apple 风格（macOS「系统设置」布局）：
 *   左侧一列分类导航（带选中指示条）
 *   右侧内容区用分组卡片 + 细行分隔，不做横向滑动转场
 *
 * 所有颜色都走 Tokens，主题 / 深浅色切换时自动跟随。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property var bridge: null
    property bool embedded: false
    property var viewerKeys: ({})
    property int currentIndex: 0
    property string activeSection: "appearance"
    property string largeFileText: ""

    signal closeRequested()

    // 注：云端 AI 审片（AI 复查）界面已临时下线，导航里的「AI 审片」分栏已移除，
    // 后端 ai_bridge.py 等逻辑保持原样。
    readonly property var sections: [
        { id: "appearance",  label: "外观" },
        { id: "shortcuts",   label: "快捷键" },
        { id: "performance", label: "画质与性能" },
        { id: "favorites",   label: "收藏" },
        { id: "classification", label: "识别与分类" },
        { id: "about",       label: "关于与重置" }
    ]

    onActiveSectionChanged: {
        for (var i = 0; i < sections.length; ++i) {
            if (sections[i].id === activeSection) {
                if (currentIndex !== i) currentIndex = i;
                contentArea.contentY = 0;
                return;
            }
        }
    }
    Reveal { id: pageMotion; shown: !root.embedded; enter: 310 }
    onCurrentIndexChanged: {
        if (!embedded && pageMotion.ready) pageMotion.replay()
        if (currentIndex >= 0 && currentIndex < sections.length) {
            var id = sections[currentIndex].id;
            if (activeSection !== id) activeSection = id;
        }
        contentArea.contentY = 0;
    }

    readonly property int navWidth: width < 980 ? 142 : 164
    readonly property int pageMargin: embedded ? 0 : width < 980 ? 18 : 22
    implicitHeight: embedded ? contentColumn.implicitHeight + 12 + messageStrip.height * 1.2 : 0
    readonly property int navHeight: 40
    readonly property int headerHeight: embedded ? 0 : 72
    readonly property var hints: [
        "选择主题、明暗模式和右下角的快捷按钮",
        "点击「修改」后按下新按键，按 Esc 取消",
        "调整预览画质、缩略图和大文件提示",
        "设置收藏目录、分类和文件处理方式",
        "本地识别、照片组操作和文件夹预览",
        "查看应用信息或恢复默认设置"
    ]

    // ------------------------------------------------------------------
    // 小工具
    // ------------------------------------------------------------------
    function themes() {
        return bridge ? bridge.themeList : [];
    }

    function shortcutRows() {
        return bridge ? bridge.shortcutList : [];
    }

    function shortcutKey(id) {
        if (!bridge) return "";
        if (embedded) return viewerKeys[id] || "未设置"
        var label = bridge.keyLabel(bridge.shortcuts[id]);
        return label !== "" ? label : "未设置";
    }

    function dockLabel(id) {
        var list = (bridge && bridge.dockActions) ? bridge.dockActions : [];
        for (var i = 0; i < list.length; ++i) {
            if (list[i].id === id)
                return String(list[i].label);
        }
        return String(id);
    }

    function isCapturing(id) {
        return !!bridge && bridge.capturing === id;
    }

    // 对数刻度：把 MB 映射到 0..1
    function mbToNorm(mb, min, max) {
        var v = Math.max(min, Math.min(max, mb))
        return Math.log(v / min) / Math.log(max / min)
    }

    function normToMb(norm, min, max) {
        return Math.round(min * Math.pow(max / min, Math.max(0, Math.min(1, norm))))
    }

    // ------------------------------------------------------------------
    // 背景
    // ------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        color: root.embedded ? "transparent" : Tokens.bg
        // 吸收空白区域的点击：否则设置层虽在最上，但背景不拦鼠标事件，
        // 点空白处会穿透到下层的侧边栏 / 内容区按钮上。
        MouseArea {
            anchors.fill: parent
            onClicked: {}
            // 关键：吞掉滚轮，否则设置页在空白区滚动会穿透到下层照片墙，
            // 表现为「设置和内容一起滚」。
            onWheel: function (wheel) { wheel.accepted = !root.embedded; }
        }
    }

    // ------------------------------------------------------------------
    // 标题
    // ------------------------------------------------------------------
    Rectangle {
        id: sidebar
        visible: !root.embedded
        width: root.embedded ? 0 : root.navWidth + 2 * root.pageMargin
        height: parent.height
        radius: Tokens.radiusM
        color: Tokens.surface
        Rectangle {
            anchors.right: parent.right
            height: parent.height
            width: 1
            color: Tokens.separator
        }
    }

    Text {
        x: root.pageMargin + 10
        height: root.headerHeight
        verticalAlignment: Text.AlignVCenter
        visible: !root.embedded
        text: "设置"
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontTitle2
        font.weight: Font.Bold
        color: Tokens.textPrimary
    }

    Column {
        visible: !root.embedded
        anchors.left: contentArea.left
        y: (root.headerHeight - height) / 2
        spacing: 4
        Text {
            text: root.sections[root.currentIndex]?.label || ""
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontTitle2
            font.weight: Font.DemiBold
            color: Tokens.textPrimary
        }
        Text {
            text: root.hints[root.currentIndex] || ""
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontCaption
            color: Tokens.textSecondary
        }
    }

    Column {
        id: nav
        visible: !root.embedded
        anchors.left: parent.left
        anchors.leftMargin: root.pageMargin
        anchors.top: parent.top
        anchors.topMargin: root.headerHeight
        width: root.navWidth
        spacing: 5

        Repeater {
            model: root.sections
            delegate: Item {
                id: navItem
                PressMotion { id: navPress; down: navTap.pressed; strength: .045 }
                scale: navPress.scale
                required property var modelData
                required property int index
                width: nav.width
                height: root.navHeight
                visible: typeof Studio === "undefined" || index === 2 || index === 5
                readonly property bool active: root.currentIndex === index

                HoverHandler { id: navHover }

                Rectangle {
                    anchors.fill: parent
                    radius: Tokens.radiusM
                    color: navItem.active ? Tokens.accentSoft
                                          : (navHover.hovered ? Tokens.fill : "transparent")
                    Behavior on color {
                        ColorAnimation { duration: Tokens.durFast }
                    }
                }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: navItem.modelData.label
                    elide: Text.ElideRight
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontBody
                    font.weight: navItem.active ? Font.DemiBold : Font.Normal
                    color: navItem.active ? Tokens.accent : Tokens.textPrimary
                }

                TapHandler {
                    id: navTap
                    onTapped: {
                        root.currentIndex = navItem.index;
                        contentArea.contentY = 0;
                    }
                }
            }
        }
    }

    // 指示条跟随导航行高与间距。
    Rectangle {
        id: navIndicator
        x: nav.x
        y: nav.y + root.currentIndex * (root.navHeight + nav.spacing) + (root.navHeight - height) / 2
        width: 3
        height: 16
        radius: 1.5
        color: Tokens.accent
        z: 2
        visible: !root.embedded && root.currentIndex >= 0 && root.currentIndex < root.sections.length
        // 当前分栏指示条带滑动过渡，不再硬跳
        Behavior on y {
            NumberAnimation {
                duration: Tokens.durMed
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Tokens.easeEmphasized
            }
        }
    }

    // ------------------------------------------------------------------
    // 右侧内容区
    // ------------------------------------------------------------------
    Flickable {
        id: contentArea
        interactive: !root.embedded
        anchors.top: parent.top
        anchors.topMargin: root.embedded ? 10 : root.headerHeight
        anchors.left: sidebar.right
        anchors.leftMargin: root.pageMargin
        anchors.right: parent.right
        anchors.rightMargin: root.pageMargin
        anchors.bottom: parent.bottom
        // 底部提示条出现时，让内容区自动收缩，避免最后一行被提示条遮住
        anchors.bottomMargin: root.pageMargin + messageStrip.height * 1.2
        contentHeight: contentColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
            id: contentColumn
            opacity: root.embedded ? 1 : .2 + .8 * pageMotion.value
            transform: Translate { x: root.embedded ? 0 : 26 * (1 - pageMotion.value) }
            width: contentArea.width
            spacing: Tokens.spaceXL

            // ---------------- 外观 ----------------
            Item {
                width: contentColumn.width
                height: appearanceCol.implicitHeight
                visible: root.currentIndex === 0

                Column {
                    id: appearanceCol
                    width: parent.width
                    spacing: Tokens.spaceL

                    // 主题色板
                    Rectangle {
                        visible: !root.embedded
                        width: parent.width
                        height: themeRow.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Grid {
                            id: themeRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            columns: 4
                            columnSpacing: Tokens.spaceM
                            rowSpacing: Tokens.spaceM

                            Repeater {
                                model: root.themes()
                                delegate: ThemeCard {
                                    required property var modelData
                                    width: Math.max(96, (themeRow.width - 3 * Tokens.spaceM) / 4)
                                    height: 96
                                    themeId: modelData.id
                                    title: modelData.label
                                    group: modelData.group
                                    selected: root.bridge && root.bridge.theme === modelData.id
                                    onClicked: {
                                        if (root.bridge)
                                            root.bridge.setTheme(modelData.id)
                                    }
                                }
                            }
                        }
                    }

                    // 外观模式
                    Rectangle {
                        visible: !root.embedded
                        width: parent.width
                        height: 64
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: Tokens.spaceL
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Tokens.spaceM

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 200
                                spacing: 1

                                Text {
                                    text: "明暗模式"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontBody
                                    font.weight: Font.DemiBold
                                    color: Tokens.textPrimary
                                }
                                Text {
                                    text: "自动 = 跟随系统"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontFootnote
                                    color: Tokens.textSecondary
                                }
                            }

                            Row {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2

                                Repeater {
                                    model: [
                                        { id: "system", label: "自动" },
                                        { id: "light", label: "浅色" },
                                        { id: "dark", label: "深色" }
                                    ]

                                    delegate: Rectangle {
                                        required property var modelData
                                        id: modeSeg
                                        width: 72
                                        height: 28
                                        radius: Tokens.radiusS
                                        color: root.bridge
                                               && root.bridge.appearanceMode === modelData.id
                                               ? Tokens.accent : Tokens.fill
                                        Behavior on color {
                                            ColorAnimation { duration: Tokens.durFast }
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            text: modeSeg.modelData.label
                                            font.family: Tokens.fontFamily
                                            font.pixelSize: Tokens.fontBody
                                            font.weight: root.bridge
                                                       && root.bridge.appearanceMode === modeSeg.modelData.id
                                                       ? Font.DemiBold : Font.Normal
                                            color: root.bridge
                                   && root.bridge.appearanceMode === modeSeg.modelData.id
                                   ? Tokens.accentText : Tokens.textPrimary
                                        }

                                        TapHandler {
                                            id: modeTap
                                            onTapped: {
                                                if (root.bridge)
                                                    root.bridge.setAppearanceMode(String(modeSeg.modelData.id))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 工具坞
                    Rectangle {
                        width: parent.width
                        height: dockCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: dockCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceS

                            Text {
                                text: root.embedded ? "图库工具坞" : "工具坞"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontBody
                                font.weight: Font.DemiBold
                                color: Tokens.textPrimary
                            }
                            Text {
                                text: root.embedded ? "添加、删除或调整图库顶部工具按钮的顺序" : "添加 / 删除 / 排序右下角的快捷按钮"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }

                            Repeater {
                                model: root.bridge ? root.bridge.dockButtons : []
                                delegate: Item {
                                    required property string modelData
                                    required property int index
                                    width: dockCol.width
                                    height: 34

                                    Row {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: Tokens.spaceS

                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: dockCol.width - 3 * (56 + Tokens.spaceS)
                                            elide: Text.ElideRight
                                            text: root.dockLabel(modelData)
                                            font.family: Tokens.fontFamily
                                            font.pixelSize: Tokens.fontData
                                            color: Tokens.textPrimary
                                        }
                                        GlassButton {
                                            text: "上移"
                                            width: 56
                                            height: 28
                                            horizontalPadding: 4
                                            fontSize: Tokens.fontData
                                            onClicked: if (root.bridge) root.bridge.moveDockButton(index, index - 1)
                                        }
                                        GlassButton {
                                            text: "下移"
                                            width: 56
                                            height: 28
                                            horizontalPadding: 4
                                            fontSize: Tokens.fontData
                                            onClicked: if (root.bridge) root.bridge.moveDockButton(index, index + 1)
                                        }
                                        GlassButton {
                                            text: "删除"
                                            width: 56
                                            height: 28
                                            horizontalPadding: 4
                                            fontSize: Tokens.fontData
                                            onClicked: if (root.bridge) root.bridge.removeDockButton(index)
                                        }
                                    }
                                }
                            }

                            Text {
                                text: "添加按钮"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }
                            Flow {
                                width: dockCol.width
                                spacing: Tokens.spaceXS
                                Repeater {
                                    model: root.bridge ? root.bridge.dockActions : []
                                    delegate: GlassButton {
                                        required property var modelData
                                        text: modelData.label
                                        fontSize: Tokens.fontData
                                        visible: root.bridge
                                                  && root.bridge.dockButtons.indexOf(modelData.id) < 0
                                        onClicked: if (root.bridge) root.bridge.addDockButton(modelData.id)
                                    }
                                }
                            }

                            GlassButton {
                                text: "恢复默认工具坞"
                                fontSize: Tokens.fontData
                                onClicked: if (root.bridge) root.bridge.resetDockButtons()
                            }
                        }
                    }
                }
            }

            // ---------------- 快捷键 ----------------
            Item {
                width: contentColumn.width
                height: shortcutCol.implicitHeight
                visible: root.currentIndex === 1

                Column {
                    id: shortcutCol
                    width: parent.width
                    spacing: Tokens.spaceL

                    Rectangle {
                        width: parent.width
                        height: shortcutColumn.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: shortcutColumn
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: 0

                            Text {
                                visible:root.embedded
                                width:parent.width;wrapMode:Text.Wrap
                                color:Tokens.textSecondary;font.pixelSize:Tokens.fontFootnote
                                text:"在圆环和详情中生效。与常用按键冲突时自动加修饰键，右侧显示实际按法。"
                            }
                            Repeater {
                                model: root.shortcutRows()
                                delegate: ShortcutRow {
                                    required property var modelData
                                    width: shortcutColumn.width
                                    label: modelData.label
                                    actionId: modelData.id
                                    keyText: root.shortcutKey(modelData.id)
                                    capturing: root.isCapturing(modelData.id)
                                    onModifyRequested: {
                                        if (root.bridge) {
                                            if (root.isCapturing(modelData.id))
                                                root.bridge.cancelCapture()
                                            else
                                                root.bridge.beginCapture(modelData.id)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Row {
                        spacing: Tokens.spaceS

                        GlassButton {
                            text: "恢复默认快捷键"
                            onClicked: {
                                if (root.bridge)
                                    root.bridge.resetShortcuts()
                            }
                        }
                        GlassButton {
                            text: "取消捕获"
                            visible: root.bridge && root.bridge.capturing !== ""
                            onClicked: {
                                if (root.bridge)
                                    root.bridge.cancelCapture()
                            }
                        }
                    }
                }
            }

            // ---------------- 画质与性能 ----------------
            Item {
                width: contentColumn.width
                height: perfCol.implicitHeight
                visible: root.currentIndex === 2

                Column {
                    id: perfCol
                    width: parent.width
                    spacing: Tokens.spaceL

                    // 画质模式
                    Rectangle {
                        width: parent.width
                        height: 64
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: Tokens.spaceL
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Tokens.spaceM

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 200
                                spacing: 1

                                Text {
                                    text: "画质模式"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontBody
                                    font.weight: Font.DemiBold
                                    color: Tokens.textPrimary
                                }
                                Text {
                                    width: parent.width
                                    text: "关闭「始终呈现原图」后生效"
                                    elide: Text.ElideRight
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontFootnote
                                    color: Tokens.textSecondary
                                }
                            }

                            Row {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Tokens.spaceS

                                GlassChip {
                                    text: "自动"
                                    enabled: root.bridge ? !root.bridge.viewerOriginalNav : true
                                    selected: root.bridge && root.bridge.qualityMode === "auto"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("auto")
                                }
                                GlassChip {
                                    text: "高"
                                    enabled: root.bridge ? !root.bridge.viewerOriginalNav : true
                                    selected: root.bridge && root.bridge.qualityMode === "high"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("high")
                                }
                                GlassChip {
                                    text: "中"
                                    enabled: root.bridge ? !root.bridge.viewerOriginalNav : true
                                    selected: root.bridge && root.bridge.qualityMode === "medium"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("medium")
                                }
                                GlassChip {
                                    text: "低"
                                    enabled: root.bridge ? !root.bridge.viewerOriginalNav : true
                                    selected: root.bridge && root.bridge.qualityMode === "low"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("low")
                                }
                            }
                        }
                    }

                    // 始终呈现原图（单张 / 连翻都不渲染缩略图或低清预览）
                    Rectangle {
                        width: parent.width
                        height: 72
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: Tokens.spaceL
                            anchors.rightMargin: Tokens.spaceL
                            spacing: Tokens.spaceM

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - 70
                                spacing: 2

                                Text {
                                    text: "始终呈现原图"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontBody
                                    font.weight: Font.DemiBold
                                    color: Tokens.textPrimary
                                }
                                Text {
                                    width: parent.width
                                    text: "翻页直接解码原图显示，不渲染缩略图和低清预览，清晰度不随速度下降"
                                    elide: Text.ElideRight
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontFootnote
                                    color: Tokens.textSecondary
                                }
                            }

                            GlassSwitch {
                                anchors.verticalCenter: parent.verticalCenter
                                checked: root.bridge ? root.bridge.viewerOriginalNav : true
                                onToggled: function (v) {
                                    if (root.bridge) root.bridge.setViewerOriginalNav(v)
                                }
                            }
                        }
                    }

                    // 缩略图缓存
                    Rectangle {
                        width: parent.width
                        height: thumbSlider.implicitHeight + Tokens.spaceXL
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        SliderRow {
                            id: thumbSlider
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            label: "缩略图缓存大小"
                            valueText: (root.bridge ? root.bridge.thumbCacheMb : 2048) + " MB"
                            hint: "范围 64 ~ 65536 MB，缓存越大，预览越快"
                            value: root.bridge ? root.mbToNorm(root.bridge.thumbCacheMb, 64, 65536) : 0.5
                            onCommitted: function (v) {
                                if (root.bridge)
                                    root.bridge.setThumbCacheMb(root.normToMb(v, 64, 65536))
                            }
                        }
                    }

                    // 大文件阈值
                    Rectangle {
                        width: parent.width
                        height: thresholdSlider.implicitHeight + largeRow.height
                                 + Tokens.spaceS + Tokens.spaceXL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceS

                            Row {
                                id: largeRow
                                width: parent.width
                                height: 30
                                spacing: Tokens.spaceS

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 130
                                    text: "大文件阈值（MB）"
                                    elide: Text.ElideRight
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontBody
                                    font.weight: Font.DemiBold
                                    color: Tokens.textPrimary
                                }

                                GlassTextField {
                                    id: largeFileField
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 110
                                    height: 30
                                    text: root.largeFileText
                                    placeholder: "1280"
                                    onTextEdited: function (value) {
                                        root.largeFileText = value
                                    }
                                    onAccepted: root.commitLargeFile()
                                    onEditingFinished: root.commitLargeFile()
                                }
                            }

                            SliderRow {
                                id: thresholdSlider
                                width: parent.width
                                label: "超过该大小的文件按大文件处理"
                                valueText: (root.bridge ? root.bridge.largeFileMb : 1280) + " MB"
                                value: root.bridge ? root.mbToNorm(root.bridge.largeFileMb, 1, 1048576) : 0.5
                                onCommitted: function (v) {
                                    if (root.bridge)
                                        root.bridge.setLargeFileMb(root.normToMb(v, 1, 1048576))
                                }
                            }
                        }
                    }
                }
            }

            // ---------------- 收藏 ----------------
            Item {
                width: contentColumn.width
                height: favCol.implicitHeight
                visible: root.currentIndex === 3

                Column {
                    id: favCol
                    width: parent.width
                    spacing: Tokens.spaceL

                    Rectangle {
                        width: parent.width
                        height: favCardCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: favCardCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceS

                            Text {
                                text: "收藏根目录"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontBody
                                font.weight: Font.DemiBold
                                color: Tokens.textPrimary
                            }

                            Text {
                                width: parent.width
                                text: root.bridge ? root.bridge.favoriteRoot : ""
                                elide: Text.ElideMiddle
                                font.family: Tokens.fontMono
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }

                            Row {
                                spacing: Tokens.spaceS

                                GlassButton {
                                    text: "更改…"
                                    primary: true
                                    onClicked: {
                                        if (root.bridge)
                                            root.bridge.pickFavoriteRoot()
                                    }
                                }

                                GlassButton {
                                    text: "恢复为桌面"
                                    onClicked: {
                                        if (root.bridge) {
                                            var d = root.bridge.detectDesktop()
                                            if (d !== "")
                                                root.bridge.setFavoriteRoot(d)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ---------------- 收藏分类管理 ----------------
            Item {
                width: contentColumn.width
                height: catCol.implicitHeight
                visible: root.currentIndex === 3

                Column {
                    id: catCol
                    width: parent.width
                    spacing: Tokens.spaceL

                    Text {
                        text: "收藏分类"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontHeadline
                        font.weight: Font.DemiBold
                        color: Tokens.textPrimary
                    }

                    Rectangle {
                        width: parent.width
                        height: catCardCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: catCardCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceS

                            Text {
                                width: parent.width
                                wrapMode: Text.WordWrap
                                text: root.embedded ? "图库右键选择分类，再从更多菜单打开「处理分类文件」。移动会在校验后删除原文件，普通入选不会归档。" : "自定义分类名称、处理方式与快捷键。处理时按分类名在收藏根目录下建文件夹；快捷键与基础动作冲突时以基础动作优先。"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }

                            Repeater {
                                model: root.bridge ? root.bridge.categoryList : []
                                delegate: Item {
                                    required property var modelData
                                    width: parent.width
                                    height: 34

                                    GlassTextField {
                                        id: nameField
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 200
                                        text: modelData.name
                                        placeholder: "分类名称"
                                        // nameField.text 是外部驱动的只读绑定，
                                        // 取的是旧值；用户敲的要用 value（输入框真实内容）。
                                        onEditingFinished: {
                                            if (root.bridge)
                                                root.bridge.updateCategory(modelData.id, nameField.value, modelData.mode)
                                        }
                                    }

                                    GlassButton {
                                        anchors.right: parent.right
                                        anchors.rightMargin: 64
                                        width: 112
                                        horizontalPadding: 4
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: root.isCapturing("favcat_" + modelData.id)
                                              ? "按下按键…"
                                              : root.embedded ? (root.viewerKeys["favcat_"+modelData.id] || "未设键") : (modelData.shortcutLabel ? modelData.shortcutLabel : "未设键")
                                        fontSize: Tokens.fontData
                                        onClicked: {
                                            if (root.bridge)
                                                root.bridge.beginCapture("favcat_" + modelData.id)
                                        }
                                    }

                                    GlassButton {
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "删除"
                                        danger: true
                                        fontSize: Tokens.fontData
                                        width: 52
                                        onClicked: {
                                            if (root.bridge)
                                                root.bridge.removeCategory(modelData.id)
                                        }
                                    }

                                    GlassButton {
                                        anchors.right: parent.right
                                        anchors.rightMargin: 188
                                        width: 94
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.mode === "copy" ? "复制保留" : "移动"
                                        fontSize: Tokens.fontData
                                        onClicked: {
                                            if (root.bridge)
                                                root.bridge.updateCategory(modelData.id, modelData.name,
                                                                            modelData.mode === "copy" ? "move" : "copy")
                                        }
                                    }
                                }
                            }

                            Row {
                                spacing: Tokens.spaceS
                                GlassButton {
                                    text: "新建分类"
                                    primary: true
                                    onClicked: { if (root.bridge) root.bridge.addCategory("新分类") }
                                }
                                GlassButton {
                                    text: "恢复默认分类"
                                    onClicked: { if (root.bridge) root.bridge.resetCategories() }
                                }
                            }
                        }
                    }
                }
            }

            Column {
                width: contentColumn.width
                visible: root.currentIndex === 4
                spacing: Tokens.spaceM
                Repeater {
                    model: [
                        ["storage", "分类方式", root.embedded?"右键合并所选时使用。实体文件夹需要确认移动，自动合并连拍只折叠显示。":"虚拟分类只保存分组日志。实体分类会在确认后移动原文件。", ["虚拟日志", "实体文件夹"], ["virtual", "physical"]],
                        ["opening", root.embedded?"双击照片组":"单击照片组", root.embedded?"双击封面打开照片组，Esc 收起。":"右键原地展开，按住 Ctrl 单击选择，按 Esc 返回。", ["查看器", "原地展开", "悬浮窗口", "二级工作区"], ["viewer", "inline", "floating", "workspace"]],
                        ["scope", "折叠时标记", root.embedded?"控制图库中的入选、排除和清除标记。整组只包含符合筛选的照片。":"适用于收藏、待删、待定和取消标记。整组仅包含符合当前筛选的照片。", ["当前照片", "整组", "每次询问", "进入组内"], ["current", "group", "ask", "inside"]],
                        ["stack", "堆叠外观", root.embedded?"调整图库中分组封面后方的卡片排列。":"悬停时滚轮翻片，按住 Shift 滚动工作区。", ["自然错落", "整齐叠放"], ["natural", "aligned"]],
                        ["folder", "文件夹预览", "预览文件夹内的第一张照片或最多九张照片。", ["Windows", "苹果九宫格"], ["windows", "tiles"]],
                        ["animation", "自动聚合动画", root.embedded?"控制图库分组封面的出现速度。":"分类先保存，再播放动画。随时可以跳过。", ["自适应", "快速", "关闭"], ["adaptive", "fast", "off"]]
                    ]
                    delegate: Rectangle {
                        id: setting
                        required property var modelData
                        width: contentColumn.width
                        height: choices.implicitHeight + 26
                        radius: Tokens.radiusL; color: Tokens.surface; border.color: Tokens.separator
                        Column {
                            id: choices
                            x: 16; y: 12; width: parent.width - 32
                            spacing: 6
                            Text {
                                text: setting.modelData[1]; color: Tokens.textPrimary
                                font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontBody; font.weight: Font.DemiBold
                            }
                            Text {
                                width: parent.width; wrapMode: Text.Wrap
                                text: setting.modelData[2]; color: Tokens.textSecondary
                                font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontLabel
                            }
                            Flow {
                                width: parent.width
                                spacing: Tokens.spaceS
                                Repeater {
                                    model: setting.modelData[3]
                                    delegate: GlassChip {
                                        required property int index
                                        required property string modelData
                                        property string option: setting.modelData[4][index]
                                        text: modelData
                                        selected: root.bridge && root.bridge.classification[setting.modelData[0]] === option
                                        onClicked: if (root.bridge) root.bridge.setClassification(setting.modelData[0], option)
                                    }
                                }
                            }
                        }
                        Item {
                            anchors.right: parent.right; anchors.rightMargin: 24
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 12
                            width: 44; height: 34
                            visible: parent.width > 390 && ["stack","folder"].includes(setting.modelData[0])
                            readonly property bool folder: setting.modelData[0] === "folder"
                            readonly property var options: root.bridge ? root.bridge.classification : ({})
                            Repeater {
                                model: parent.folder ? 1 : 3
                                delegate: Rectangle {
                                    required property int index
                                    width: 38; height: 26; x: index * 2; y: index * 4
                                    rotation: parent.folder || parent.options.stack === "aligned" ? 0 : (index-2)*6
                                    radius: 4; border.color: Tokens.surface
                                    color: parent.folder && parent.options.folder === "windows" ? "#ffc34b" : Tokens.accent
                                }
                            }
                            Grid {
                                anchors.centerIn: parent; columns: 3; spacing: 1
                                visible: parent.folder && parent.options.folder === "tiles"
                                Repeater { model: 9; Rectangle { width: 7; height: 4; radius: 1; color: "white" } }
                            }
                        }
                    }
                }
            }

            // ---------------- 关于 / 重置 ----------------
            Item {
                width: contentColumn.width
                height: aboutCol.implicitHeight
                visible: root.currentIndex === 5

                Column {
                    id: aboutCol
                    width: parent.width
                    spacing: Tokens.spaceL

                    Rectangle {
                        width: parent.width
                        height: aboutCardCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: aboutCardCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceS

                            Text {
                                visible: !root.embedded
                                id: aboutText
                                width: parent.width
                                text: Project.name
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontCallout
                                font.weight: Font.DemiBold
                                color: Tokens.textPrimary
                            }

                            Text {
                                visible: !root.embedded
                                id: aboutVersion
                                width: parent.width
                                text: "版本 2.1.0"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textTertiary
                            }

                            Text {
                                visible: !root.embedded
                                id: aboutSub
                                width: parent.width
                                text: "开发人员　" + Project.developer + "\n\n" + Project.description
                                wrapMode: Text.WordWrap
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }

                            GlassButton {
                                visible: !root.embedded
                                text: "项目主页　" + Project.homepage
                                onClicked: Qt.openUrlExternally(Project.homepage)
                            }

                            GlassButton {
                                visible: !root.embedded
                                text: "反馈问题（GitHub）"
                                onClicked: Qt.openUrlExternally(Project.issues)
                            }

                            GlassButton {
                                text: root.embedded ? "重置共享配置" : "恢复全部默认设置"
                                danger: true
                                onClicked: resetDialog.visible = true
                            }
                        }
                    }
                }
            }
        }
    }

    GlassScrollBar {
        visible: !root.embedded
        flickable: contentArea
        anchors.top: contentArea.top
        anchors.bottom: contentArea.bottom
        anchors.right: contentArea.right
        anchors.rightMargin: -10
        width: 10
    }

    // ------------------------------------------------------------------
    // 提示条（消息 / 冲突）
    // ------------------------------------------------------------------
    Item {
        id: messageStrip
        anchors.left: sidebar.right
        anchors.leftMargin: root.pageMargin
        anchors.right: parent.right
        anchors.rightMargin: root.pageMargin
        anchors.bottom: parent.bottom
        anchors.bottomMargin: root.pageMargin
        height: root.bridge && root.bridge.message !== "" ? 40 : 0
        visible: height > 0
        clip: true

        Behavior on height {
            NumberAnimation {
                duration: 380
                easing.type: Easing.InOutCubic
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: Tokens.radiusS
            color: root.bridge && root.bridge.conflictId !== ""
                   ? Tokens.warningSoft : Tokens.accentSoft
            border.width: 1
            border.color: root.bridge && root.bridge.conflictId !== ""
                          ? Tokens.warning : Tokens.accent
        }

        Text {
            anchors.left: parent.left
            anchors.leftMargin: Tokens.spaceM
            anchors.right: actionRow.left
            anchors.rightMargin: Tokens.spaceM
            anchors.verticalCenter: parent.verticalCenter
            text: root.bridge ? root.bridge.message : ""
            elide: Text.ElideRight
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontFootnote
            color: Tokens.textPrimary
        }

        Row {
            id: actionRow
            anchors.right: parent.right
            anchors.rightMargin: Tokens.spaceM
            anchors.verticalCenter: parent.verticalCenter
            spacing: Tokens.spaceS

            GlassButton {
                visible: root.bridge && root.bridge.conflictId !== ""
                text: "仍然使用"
                primary: true
                fontSize: Tokens.fontFootnote
                verticalPadding: 3
                onClicked: {
                    if (root.bridge)
                        root.bridge.forceAssign(root.bridge.conflictId, root.bridge.conflictKey)
                }
            }

            GlassButton {
                text: ""
                icon: "close"
                iconSize: 13
                fontSize: Tokens.fontCaption
                horizontalPadding: 0
                verticalPadding: 0
                width: 24
                height: 24
                onClicked: {
                    if (root.bridge)
                        root.bridge.clearMessage();
                }
            }
        }
    }

    // 非冲突提示条 3.5 秒后自动收起，避免长期滞留底部
    Timer {
        id: msgAutoHideTimer
        interval: 3500
        onTriggered: {
            if (root.bridge && root.bridge.conflictId === "")
                root.bridge.clearMessage();
        }
    }

    Connections {
        target: root.bridge
        function onMessageChanged() {
            if (root.bridge && root.bridge.message !== "" && root.bridge.conflictId === "")
                msgAutoHideTimer.restart();
            else
                msgAutoHideTimer.stop();
        }
    }

    // ------------------------------------------------------------------
    // 右上角：关闭
    // ------------------------------------------------------------------
    GlassButton {
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: (root.headerHeight - height) / 2
        anchors.rightMargin: root.pageMargin
        width: 76
        height: 32
        visible: !root.embedded
        text: "完成"
        primary: true
        onClicked: {
            // 离开设置页前取消按键捕获，否则之后在画布/查看器里
            // 按任何键都会被吃掉并写进快捷键配置，全局快捷键也会失效。
            if (root.bridge)
                root.bridge.cancelCapture()
            root.closeRequested()
        }
    }

    // ------------------------------------------------------------------
    // 重置确认对话框
    // ------------------------------------------------------------------
    GlassDialog {
        id: resetDialog
        title: root.embedded ? "重置共享配置？" : "恢复全部默认设置？"
        message: root.embedded ? "将重置主题、亮度、工具坞、分组、看图备用键、文件分类、画质和缓存。图库记录和常用按键保留。" : "主题、快捷键、画质模式、收藏目录与各项阈值都会回到初始值，此操作不可撤销。"
        confirmText: "恢复默认"
        cancelText: "取消"
        danger: true
        onConfirmed: {
            if (root.bridge)
                root.bridge.resetAll()
        }
    }

    // ------------------------------------------------------------------
    // 与桥接对象同步
    // ------------------------------------------------------------------
    function commitLargeFile() {
        if (!root.bridge)
            return
        // 用户输入通过 onTextEdited 回写到 root.largeFileText；
        // 外部（bridge 变化 / 恢复默认）也会更新 largeFileText 并同步进输入框。
        var value = parseInt(root.largeFileText, 10)
        if (isNaN(value)) {
            root.largeFileText = String(root.bridge.largeFileMb)
            return
        }
        root.bridge.setLargeFileMb(value)
    }

    Connections {
        target: root.bridge
        function onThemeChanged(name) {
            if (!root.embedded) Tokens.themeName = name;
        }
        function onLargeFileMbChanged() {
            root.largeFileText = String(root.bridge.largeFileMb)
        }
    }

    Component.onCompleted: {
        if (root.bridge) {
            if (!root.embedded) Tokens.themeName = root.bridge.theme
            root.largeFileText = String(root.bridge.largeFileMb)
        }
    }
}
