import QtQuick
import QtQuick.Controls
import glass
import settings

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
    property int currentIndex: 0
    property string activeSection: "appearance"
    property string largeFileText: ""
    property bool aiShowKey: false
    property bool aiShowPrompt: false

    signal closeRequested()

    readonly property var sections: [
        { id: "appearance",  label: "外观" },
        { id: "shortcuts",   label: "快捷键" },
        { id: "performance", label: "画质与性能" },
        { id: "favorites",   label: "收藏" },
        { id: "ai",          label: "AI 审片" },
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
    onCurrentIndexChanged: {
        if (currentIndex >= 0 && currentIndex < sections.length) {
            var id = sections[currentIndex].id;
            if (activeSection !== id) activeSection = id;
        }
        contentArea.contentY = 0;
    }

    readonly property int navWidth: width < 980 ? 142 : 164
    readonly property int pageMargin: width < 980 ? 18 : 22
    readonly property int navHeight: 40
    readonly property int headerHeight: 72
    readonly property var hints: [
        "选择主题、明暗模式和右下角的快捷按钮",
        "点击「修改」后按下新按键，按 Esc 取消",
        "调整预览画质、缩略图和大文件提示",
        "设置收藏目录、分类和文件处理方式",
        "配置保存在本地 .photo_viewer/ai_configs.json",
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
        color: Tokens.bg
        // 吸收空白区域的点击：否则设置层虽在最上，但背景不拦鼠标事件，
        // 点空白处会穿透到下层的侧边栏 / 内容区按钮上。
        MouseArea {
            anchors.fill: parent
            onClicked: {}
            // 关键：吞掉滚轮，否则设置页在空白区滚动会穿透到下层照片墙，
            // 表现为「设置和内容一起滚」。
            onWheel: function (wheel) { wheel.accepted = true; }
        }
    }

    // ------------------------------------------------------------------
    // 标题
    // ------------------------------------------------------------------
    Rectangle {
        id: sidebar
        width: root.navWidth + 2 * root.pageMargin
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
        text: "设置"
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontTitle2
        font.weight: Font.Bold
        color: Tokens.textPrimary
    }

    Column {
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
                required property var modelData
                required property int index
                width: nav.width
                height: root.navHeight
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
        visible: root.currentIndex >= 0 && root.currentIndex < root.sections.length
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
        anchors.top: parent.top
        anchors.topMargin: root.headerHeight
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
                                text: "工具坞"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontBody
                                font.weight: Font.DemiBold
                                color: Tokens.textPrimary
                            }
                            Text {
                                text: "添加 / 删除 / 排序右下角的快捷按钮"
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
                                    text: "影响解码分辨率"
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
                                    selected: root.bridge && root.bridge.qualityMode === "auto"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("auto")
                                }
                                GlassChip {
                                    text: "高"
                                    selected: root.bridge && root.bridge.qualityMode === "high"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("high")
                                }
                                GlassChip {
                                    text: "中"
                                    selected: root.bridge && root.bridge.qualityMode === "medium"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("medium")
                                }
                                GlassChip {
                                    text: "低"
                                    selected: root.bridge && root.bridge.qualityMode === "low"
                                    onClicked: if (root.bridge) root.bridge.setQualityMode("low")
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
                                text: "自定义分类名称、处理方式与快捷键。处理时按分类名在收藏根目录下建文件夹；快捷键与基础动作冲突时以基础动作优先。"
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
                                              : (modelData.shortcutLabel ? modelData.shortcutLabel : "未设键")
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

            // ---------------- AI 审片 ----------------
            Item {
                id: aiSection
                objectName: "settingsAiSection"
                width: contentColumn.width
                height: aiCol.implicitHeight
                visible: root.currentIndex === 4

                readonly property var aiCfg: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.currentConfig)
                    ? aiBridge.currentConfig : ({})

                Column {
                    id: aiCol
                    width: parent.width
                    spacing: Tokens.spaceL

                    // 0) 云端 AI 开关（默认关闭：只做本地判查）
                    Rectangle {
                        width: parent.width
                        height: cloudCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: cloudCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceXS

                            Item {
                                width: parent.width
                                height: 34

                                Column {
                                    anchors.left: parent.left
                                    anchors.right: cloudSwitch.left
                                    anchors.rightMargin: Tokens.spaceM
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: "云端 AI 复审"
                                        font.family: Tokens.fontFamily
                                        font.pixelSize: Tokens.fontCallout
                                        font.weight: Font.DemiBold
                                        color: Tokens.textPrimary
                                    }

                                    Text {
                                        width: parent.width
                                        text: "默认关闭：开始审片只在本机按直方图 / 清晰度判查并给相近照片分组，不联网、不产生费用。"
                                        wrapMode: Text.WordWrap
                                        font.family: Tokens.fontFamily
                                        font.pixelSize: Tokens.fontFootnote
                                        color: Tokens.textSecondary
                                    }
                                }

                                GlassSwitch {
                                    id: cloudSwitch
                                    objectName: "aiCloudSwitch"
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    // 审片进行中不允许切换云端模式，避免同一批前后不一致
                                    enabled: !(typeof aiBridge !== "undefined" && aiBridge && aiBridge.running)
                                    checked: (typeof aiBridge !== "undefined" && aiBridge)
                                             ? Boolean(aiBridge.cloudEnabled) : false
                                    onToggled: {
                                        if (typeof aiBridge !== "undefined" && aiBridge)
                                            aiBridge.setCloudEnabled(checked);
                                    }
                                }
                            }

                            Text {
                                width: parent.width
                                text: ((typeof aiBridge !== "undefined" && aiBridge && aiBridge.cloudEnabled)
                                      ? "当前：云端复审已开启，审片会把缩略图发送到你配置的模型服务。"
                                      : "当前：纯本地模式，图片不会离开这台电脑。")
                                      + ((typeof aiBridge !== "undefined" && aiBridge && aiBridge.running)
                                         ? "（审片进行中，结束后才能切换）" : "")
                                wrapMode: Text.WordWrap
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.cloudEnabled)
                                       ? Tokens.accent : Tokens.textTertiary
                            }
                        }
                    }

                    // 0.5) 相近照片归档方式
                    Rectangle {
                        width: parent.width
                        height: archiveCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: archiveCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceXS

                            Item {
                                width: parent.width
                                height: 30

                                Column {
                                    anchors.left: parent.left
                                    anchors.right: archiveSwitch.left
                                    anchors.rightMargin: Tokens.spaceM
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: "归档时每组单独建子文件夹"
                                        font.family: Tokens.fontFamily
                                        font.pixelSize: Tokens.fontCallout
                                        font.weight: Font.DemiBold
                                        color: Tokens.textPrimary
                                    }

                                    Text {
                                        width: parent.width
                                        text: "开启：相似照片/<连拍_时间>/ 这样的结构；关闭：所有相近组直接放进同一个「相似照片」文件夹。"
                                        wrapMode: Text.WordWrap
                                        font.family: Tokens.fontFamily
                                        font.pixelSize: Tokens.fontFootnote
                                        color: Tokens.textSecondary
                                    }
                                }

                                GlassSwitch {
                                    id: archiveSwitch
                                    objectName: "aiArchiveGroupSwitch"
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    checked: (typeof aiBridge !== "undefined" && aiBridge)
                                             ? !Boolean(aiBridge.similarFlatten) : true
                                    onToggled: {
                                        if (typeof aiBridge !== "undefined" && aiBridge)
                                            aiBridge.setSimilarFlatten(!checked);
                                    }
                                }
                            }
                        }
                    }

                    // 1) 配置档位切换卡
                    Rectangle {
                        width: parent.width
                        height: aiProfileCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: aiProfileCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceS

                            Item {
                                width: parent.width
                                height: 30

                                Text {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "模型配置档"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontCallout
                                    font.weight: Font.DemiBold
                                    color: Tokens.textPrimary
                                }

                                Row {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: Tokens.spaceXS

                                    GlassButton {
                                        text: "新建配置"
                                        icon: "add"
                                        fontSize: Tokens.fontCaption
                                        height: 28
                                        horizontalPadding: 10
                                        verticalPadding: 0
                                        onClicked: {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.addConfig("新建配置", "OpenAI 兼容", "https://api.openai.com/v1", "gpt-4o-mini", "");
                                        }
                                    }

                                    GlassButton {
                                        text: "删除"
                                        danger: true
                                        fontSize: Tokens.fontCaption
                                        height: 28
                                        horizontalPadding: 10
                                        verticalPadding: 0
                                        enabled: typeof aiBridge !== "undefined" && aiBridge && aiBridge.configs && aiBridge.configs.length > 1
                                        onClicked: {
                                            if (typeof aiBridge !== "undefined" && aiBridge && aiSection.aiCfg.id)
                                                aiBridge.removeConfig(String(aiSection.aiCfg.id));
                                        }
                                    }
                                }
                            }

                            Flow {
                                width: parent.width
                                spacing: Tokens.spaceXS

                                Repeater {
                                    model: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.configs)
                                        ? aiBridge.configs : []
                                    delegate: GlassChip {
                                        required property var modelData
                                        text: String(modelData.name || modelData.id || "配置")
                                        selected: String(modelData.id || "") === String(aiSection.aiCfg.id || "")
                                        onClicked: {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.selectConfig(String(modelData.id || ""));
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 2) 接口参数卡片
                    Rectangle {
                        width: parent.width
                        height: aiFormCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: aiFormCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceM

                            // 配置名称 + 服务商（双列）
                            Row {
                                width: parent.width
                                spacing: Tokens.spaceM

                                Column {
                                    width: (parent.width - Tokens.spaceM) / 2
                                    spacing: 4
                                    Text {
                                        text: "配置名称"
                                        font.family: Tokens.fontFamily
                                        font.pixelSize: Tokens.fontFootnote
                                        color: Tokens.textSecondary
                                    }
                                    GlassTextField {
                                        id: aiNameField
                                        objectName: "aiNameField"
                                        width: parent.width
                                        placeholder: "例如：主力视觉模型"
                                        text: String(aiSection.aiCfg.name || "")
                                        onTextEdited: function (val) {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.setConfigName(val);
                                        }
                                    }
                                }

                                Column {
                                    width: (parent.width - Tokens.spaceM) / 2
                                    spacing: 4
                                    Text {
                                        text: "服务商"
                                        font.family: Tokens.fontFamily
                                        font.pixelSize: Tokens.fontFootnote
                                        color: Tokens.textSecondary
                                    }
                                    GlassTextField {
                                        id: aiProviderField
                                        objectName: "aiProviderField"
                                        width: parent.width
                                        placeholder: "OpenAI 兼容 / DeepSeek / 通义千问…"
                                        text: String(aiSection.aiCfg.provider || "")
                                        onTextEdited: function (val) {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.setProvider(val);
                                        }
                                    }
                                }
                            }

                            // API Base URL
                            Column {
                                width: parent.width
                                spacing: 4
                                Text {
                                    text: "API Base URL"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontFootnote
                                    color: Tokens.textSecondary
                                }
                                GlassTextField {
                                    id: aiBaseUrlField
                                    objectName: "aiBaseUrlField"
                                    width: parent.width
                                    placeholder: "https://api.openai.com/v1"
                                    text: String(aiSection.aiCfg.baseUrl || "")
                                    onTextEdited: function (val) {
                                        if (typeof aiBridge !== "undefined" && aiBridge)
                                            aiBridge.setBaseUrl(val);
                                    }
                                }
                            }

                            // API Key + 显示/隐藏
                            Column {
                                width: parent.width
                                spacing: 4
                                Text {
                                    text: "API Key"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontFootnote
                                    color: Tokens.textSecondary
                                }
                                Row {
                                    width: parent.width
                                    spacing: Tokens.spaceS
                                    GlassTextField {
                                        id: aiApiKeyField
                                        objectName: "aiApiKeyField"
                                        width: parent.width - 76 - Tokens.spaceS
                                        placeholder: "sk-..."
                                        password: !root.aiShowKey
                                        text: String(aiSection.aiCfg.apiKey || "")
                                        onTextEdited: function (val) {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.setApiKey(val);
                                        }
                                    }
                                    GlassButton {
                                        width: 76
                                        height: aiApiKeyField.height
                                        text: root.aiShowKey ? "隐藏" : "显示"
                                        fontSize: Tokens.fontCaption
                                        horizontalPadding: 8
                                        verticalPadding: 0
                                        onClicked: root.aiShowKey = !root.aiShowKey
                                    }
                                }
                            }

                            // 模型名称 + 一键拉取可用模型
                            Column {
                                width: parent.width
                                spacing: 6
                                Text {
                                    text: "视觉模型名称"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontFootnote
                                    color: Tokens.textSecondary
                                }
                                Row {
                                    width: parent.width
                                    spacing: Tokens.spaceS
                                    GlassTextField {
                                        id: aiModelField
                                        objectName: "aiModelField"
                                        width: parent.width - 96 - Tokens.spaceS
                                        placeholder: "例如：gpt-4o-mini / qwen-vl-max / gemini-2.5-flash"
                                        text: String(aiSection.aiCfg.model || "")
                                        onTextEdited: function (val) {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.setModel(val);
                                        }
                                    }
                                    GlassButton {
                                        id: aiFetchModelsBtn
                                        objectName: "aiFetchModelsBtn"
                                        width: 96
                                        height: aiModelField.height
                                        text: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.fetchingModels)
                                            ? "拉取中…" : "拉取模型"
                                        enabled: !(typeof aiBridge !== "undefined" && aiBridge && aiBridge.fetchingModels)
                                        fontSize: Tokens.fontCaption
                                        horizontalPadding: 8
                                        verticalPadding: 0
                                        onClicked: {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.fetchModels();
                                        }
                                    }
                                }
                                Flow {
                                    width: parent.width
                                    spacing: Tokens.spaceXS
                                    visible: typeof aiBridge !== "undefined" && aiBridge
                                             && aiBridge.availableModels && aiBridge.availableModels.length > 0
                                    Repeater {
                                        model: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.availableModels)
                                            ? aiBridge.availableModels.slice(0, 16) : []
                                        delegate: GlassChip {
                                            required property var modelData
                                            text: String(modelData)
                                            selected: String(aiSection.aiCfg.model || "").trim() === String(modelData)
                                            onClicked: {
                                                if (typeof aiBridge !== "undefined" && aiBridge)
                                                    aiBridge.setModel(String(modelData));
                                            }
                                        }
                                    }
                                }
                            }

                            // 审片并发数（1 = 逐张顺序，2~8 = 并发审片；本地预处理另按 CPU 核数并发）
                            Column {
                                width: parent.width
                                spacing: Tokens.spaceXS
                                Text {
                                    text: "审片方式与并发数（本地分析自动多线程）"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontCaption
                                    color: Tokens.textSecondary
                                }
                                Row {
                                    spacing: Tokens.spaceXS
                                    Repeater {
                                        model: [
                                            { v: 1, label: "1 张（逐张顺序）" },
                                            { v: 2, label: "2 并发" },
                                            { v: 4, label: "4 并发（推荐）" },
                                            { v: 8, label: "8 并发" }
                                        ]
                                        delegate: GlassChip {
                                            required property var modelData
                                            text: modelData.label
                                            selected: (typeof aiBridge !== "undefined" && aiBridge)
                                                      ? Number(aiBridge.concurrency) === modelData.v
                                                      : modelData.v === 2
                                            onClicked: {
                                                if (typeof aiBridge !== "undefined" && aiBridge)
                                                    aiBridge.setConcurrency(modelData.v);
                                            }
                                        }
                                    }
                                }
                            }

                            // 测试连接 + 状态提示
                            Row {
                                width: parent.width
                                spacing: Tokens.spaceM

                                GlassButton {
                                    id: aiTestBtn
                                    objectName: "aiTestBtn"
                                    primary: true
                                    text: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.testing)
                                        ? "测试中…" : "测试连接"
                                    enabled: !(typeof aiBridge !== "undefined" && aiBridge && aiBridge.testing)
                                    height: 32
                                    horizontalPadding: 16
                                    verticalPadding: 0
                                    onClicked: {
                                        if (typeof aiBridge !== "undefined" && aiBridge)
                                            aiBridge.testConnection();
                                    }
                                }

                                Text {
                                    width: Math.max(80, parent.width - aiTestBtn.width - Tokens.spaceM)
                                    anchors.verticalCenter: parent.verticalCenter
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                    text: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.message)
                                        ? String(aiBridge.message)
                                        : "填写 API Key 与模型名后即可在照片工作区一键开启 AI 审片"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontFootnote
                                    color: Tokens.textSecondary
                                }
                            }
                        }
                    }

                    // 3) 审片系统提示词（折叠卡片）
                    Rectangle {
                        width: parent.width
                        height: aiPromptCol.implicitHeight + Tokens.spaceL * 2
                        radius: Tokens.radiusL
                        color: Tokens.surface
                        border.width: 1
                        border.color: Tokens.separator

                        Column {
                            id: aiPromptCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spaceL
                            spacing: Tokens.spaceS

                            Item {
                                width: parent.width
                                height: 30

                                Text {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "审片系统提示词"
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontCallout
                                    font.weight: Font.DemiBold
                                    color: Tokens.textPrimary
                                }

                                Row {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: Tokens.spaceXS

                                    GlassButton {
                                        text: root.aiShowPrompt ? "收起" : "展开编辑"
                                        fontSize: Tokens.fontCaption
                                        height: 28
                                        horizontalPadding: 10
                                        verticalPadding: 0
                                        onClicked: root.aiShowPrompt = !root.aiShowPrompt
                                    }

                                    GlassButton {
                                        text: "恢复默认"
                                        fontSize: Tokens.fontCaption
                                        height: 28
                                        horizontalPadding: 10
                                        verticalPadding: 0
                                        visible: root.aiShowPrompt
                                        onClicked: {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.resetSystemPrompt();
                                        }
                                    }
                                }
                            }

                            Text {
                                width: parent.width
                                visible: !root.aiShowPrompt
                                text: "默认内置专业摄影师审片规则（区分值得收藏 / 值得保留 / 建议删除），展开后可按需微调。"
                                wrapMode: Text.WordWrap
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }

                            Rectangle {
                                width: parent.width
                                height: 150
                                visible: root.aiShowPrompt
                                radius: Tokens.radiusS
                                color: Tokens.surfaceSunken
                                border.width: 1
                                border.color: Tokens.separator

                                Flickable {
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    contentWidth: width
                                    contentHeight: promptEdit.implicitHeight
                                    clip: true

                                    TextArea {
                                        id: promptEdit
                                        width: parent.width
                                        wrapMode: TextEdit.Wrap
                                        text: String(aiSection.aiCfg.systemPrompt || "")
                                        font.family: Tokens.fontFamily
                                        font.pixelSize: Tokens.fontFootnote
                                        color: Tokens.textPrimary
                                        background: null
                                        onTextEdited: {
                                            if (typeof aiBridge !== "undefined" && aiBridge)
                                                aiBridge.setSystemPrompt(text);
                                        }
                                    }
                                }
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
                                id: aboutText
                                width: parent.width
                                text: "图片查看器"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontCallout
                                font.weight: Font.DemiBold
                                color: Tokens.textPrimary
                            }

                            Text {
                                id: aboutSub
                                width: parent.width
                                text: "PySide6 + QML 本地图片查看器。配置保存在用户目录下的 .photo_viewer/config.json，随时可以恢复默认。"
                                wrapMode: Text.WordWrap
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }

                            GlassButton {
                                text: "恢复全部默认设置"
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
        title: "恢复全部默认设置？"
        message: "主题、快捷键、画质模式、收藏目录与各项阈值都会回到初始值，此操作不可撤销。"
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
            Tokens.themeName = name;
        }
        function onLargeFileMbChanged() {
            root.largeFileText = String(root.bridge.largeFileMb)
        }
    }

    Component.onCompleted: {
        if (root.bridge) {
            Tokens.themeName = root.bridge.theme
            root.largeFileText = String(root.bridge.largeFileMb)
        }
    }
}
