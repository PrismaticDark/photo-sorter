import QtQuick
import QtQuick.Controls
import glass

Rectangle {
    id: guide
    objectName: "setupGuide"
    color: ui.panel
    property int step: 0
    property string folder: ui.nav.root
    property bool missing: false
    readonly property var hw: Studio.setupHardware()
    readonly property var chapters: ui.t(
        ["欢迎", "工作区", "外观", "选片", "查看与操作", "性能", "文件管理", "完成"],
        ["Welcome", "Workspace", "Appearance", "Culling", "Viewer", "Performance", "Files", "Finish"])
    readonly property int last: chapters.length-1
    readonly property bool compact: height < 800
    readonly property color navy: ui.dark ? "#b5d6ff" : "#0a2a55"
    readonly property int gap: compact ? 10 : 19
    readonly property real formWidth: Math.min(610, guide.width-photo.width-88)
    readonly property string themeName: {
        const i = settingsBridge.themeList.findIndex(t => t.id === settingsBridge.theme)
        return i < 0 ? "" : swatchName(i)
    }
    function swatchName(i) {
        return ui.t(settingsBridge.themeList[i].label,
            ["Blue", "Orange", "Mint", "Cherry", "Sand", "Violet", "Midnight", "Graphite"][i])
    }
    function go(n) {
        if (n < 0 || n > last || n === step) return
        step = n
        scroll.contentY = 0
        forceActiveFocus()
        transition.replay()
    }
    function choose() {
        const path = Studio.setupFolder(folder)
        if (path) { folder = path; missing = false }
    }
    function finish(page) {
        if (!Studio.finishSetup(folder)) {
            missing = true
            folder = ""
            go(1)
            return
        }
        if (page >= 0) ui.settings(page)
        else ui.leaveOverlay()
    }
    function next() {
        if (step === last) finish(-1)
        else go(step+1)
    }
    Keys.onPressed: e => {
        if (e.isAutoRepeat || e.modifiers !== Qt.NoModifier) return
        if (e.key === Qt.Key_Escape || e.key === Qt.Key_Left) go(step-1)
        else if (e.key === Qt.Key_Right || e.key === Qt.Key_Return || e.key === Qt.Key_Enter) next()
        else return
        e.accepted = true
    }

    SetupPhoto {
        id: photo
        objectName: "setupPhoto"
        width: Math.round(Math.min(parent.width*.45, parent.width-540))
        height: parent.height
        step: guide.step
    }
    TitleBar { setup: true }
    Reveal { id: transition; enter: 355 }

    component Note: Txt {
        width: parent.width; color: ui.muted; wrapMode: Text.Wrap; elide: Text.ElideNone
        lineHeight: 1.24; font.pixelSize: 13
    }
    component LabelText: Txt {
        font.pixelSize: 14; font.weight: Font.DemiBold; color: ui.ink
    }
    component Rule: Rectangle {
        width: parent.width; height: 1; color: ui.outline
    }
    component Feature: Row {
        id: feature
        required property string symbol
        required property string title
        required property string detail
        width: parent.width; spacing: 17
        Rectangle {
            id: symbolBox
            width: guide.compact ? 42 : 48; height: width; radius: 14; color: ui.tint
            Ico { anchors.centerIn: parent; icon: feature.symbol; tint: ui.blue; width: 23 }
        }
        Column {
            width: parent.width-parent.spacing-symbolBox.width; spacing: 4
            LabelText { text: feature.title; font.pixelSize: 16 }
            Note { text: feature.detail }
        }
    }
    component Choice: Column {
        id: choice
        required property string title
        required property var labels
        property string field
        property var values: []
        property var current: ui.o[field]
        signal chooseValue(var val)
        width: parent.width; spacing: guide.compact ? 5 : 8
        LabelText { text: choice.title; visible: !!text }
        Rectangle {
            width: parent.width; height: 40; radius: 11; color: ui.tile
            Row {
                x: 3; y: 3; spacing: 3
                Repeater {
                    model: choice.labels
                    Btn {
                        required property int index
                        required property string modelData
                        readonly property var val: choice.values.length ? choice.values[index] : index
                        objectName: "setup_"+(choice.field || choice.objectName)+"_"+index
                        label: modelData; active: choice.current === val
                        width: (choice.width-3)/choice.labels.length-3; height: 34; radius: 9
                        color: active ? ui.panel : "transparent"
                        border.color: active ? ui.outline : "transparent"
                        tone: active ? ui.blue : ui.muted; bold: active
                        Accessible.name: choice.title+" "+label
                        Accessible.checkable: true; Accessible.checked: active
                        onHit: if (choice.field) ui.opt(choice.field, val); else choice.chooseValue(val)
                    }
                }
            }
        }
    }
    component GroupChoice: Choice {
        required property string option
        objectName: option
        current: settingsBridge.classification[option]
        onChooseValue: val => settingsBridge.setClassification(option,val)
    }
    component SwitchLine: Btn {
        id: line
        property string field
        property string title: ui.l(field)
        property bool checked: !!ui.o[field]
        property string detail
        objectName: "setup_"+field
        width: parent.width; height: guide.compact ? Math.max(33,words.height+6) : Math.max(38,words.height+12)
        Accessible.name: title; Accessible.checkable: true; Accessible.checked: checked
        color: "transparent"
        onHit: if (field) ui.toggle(field)
        Column {
            id: words
            width: parent.width-62; anchors.verticalCenter: parent.verticalCenter; spacing: 3
            Txt { text: line.title; font.pixelSize: 14; width: parent.width; wrapMode: Text.Wrap; elide: Text.ElideNone }
            Note { visible: !!text; text: line.detail; font.pixelSize: 12 }
        }
        Rectangle {
            anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
            width: 38; height: 22; radius: 11
            color: line.checked ? ui.solidBlue : (ui.dark ? "#58647a" : "#b1bdcd")
            Behavior on color { ColorAnimation { duration: 150 } }
            Rectangle {
                width: 18; height: 18; radius: 9; y: 2; x: line.checked ? 18 : 2; color: "white"
                Behavior on x { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }
        }
    }
    component RangeLine: Column {
        id: range
        required property string title
        required property real current
        property int low: 0
        property int high: 100
        readonly property bool mb: low > 0
        readonly property int amount: mb ? Math.round(low*Math.pow(high/low,slider.value/100)) : Math.round(slider.value)
        signal commit(int amount)
        width: parent.width; spacing: 4
        Item {
            width: parent.width; height: 21
            LabelText { text: range.title }
            Txt { anchors.right: parent.right; text: range.amount+(range.mb ? " MB" : "%"); color: ui.blue; font.bold: true }
        }
        Skid {
            id: slider
            objectName: range.objectName+"Slider"
            width: parent.width; from: 0; to: 100; stepSize: range.mb ? .1 : 1
            value: range.mb ? 100*Math.log(range.current/range.low)/Math.log(range.high/range.low) : range.current
            Accessible.name: range.title
            onMoved: if (!pressed || !range.mb) range.commit(range.amount)
            onPressedChanged: if (!pressed && range.mb) range.commit(range.amount)
        }
    }
    component FileLine: Btn {
        id: fileLine
        required property string path
        required property string title
        property string symbol: "folder"
        width: parent.width; height: guide.compact ? 56 : 68; radius: 14; color: ui.subtle; border.color: ui.outline
        tip: path; Accessible.name: title+" "+path
        Ico { x: 16; anchors.verticalCenter: parent.verticalCenter; width: 23; icon: fileLine.symbol; tint: ui.blue }
        Column {
            x: 53; width: parent.width-100; anchors.verticalCenter: parent.verticalCenter; spacing: 4
            LabelText { text: fileLine.title }
            Txt { width: parent.width; color: ui.muted; text: fileLine.path || ui.t("未设置", "Not set"); elide: Text.ElideMiddle }
        }
        Ico { anchors.right: parent.right; anchors.rightMargin: 16; anchors.verticalCenter: parent.verticalCenter; icon: "chevronright"; tint: ui.muted }
    }

    Item {
        id: form
        x: Math.round(photo.width+(guide.width-photo.width-width)/2)
        width: guide.formWidth
        height: parent.height
        Item {
            id: header
            y: guide.compact ? 43 : Math.round(parent.height*.078)
            width: parent.width; height: 48
            Txt {
                text: "0"+(guide.step+1)+"  /  0"+guide.chapters.length+"     "+guide.chapters[guide.step]
                color: ui.blue; font.pixelSize: 13; font.letterSpacing: .7; font.bold: true
                height: 30
            }
            Btn {
                objectName: "setupSkip"
                visible: guide.step < guide.last
                anchors.right: parent.right; anchors.rightMargin: -10
                label: guide.step ? ui.t("保存并退出引导", "Save and exit setup") : ui.t("跳过引导", "Skip setup")
                tone: ui.muted
                onHit: guide.finish(-1)
            }
            Row {
                y: 31; spacing: 6
                Repeater {
                    model: guide.chapters.length
                    Btn {
                        required property int index
                        objectName: "setupJump"+index
                        width: (form.width+6)/guide.chapters.length-6; height: 20
                        tip: guide.chapters[index]
                        color: "transparent"
                        Rectangle {
                            width: parent.width; height: 4; radius: 2; y: 8
                            color: index === guide.step ? ui.accent : index < guide.step ? guide.navy : ui.line
                            Behavior on color { ColorAnimation { duration: 200 } }
                        }
                        onHit: guide.go(index)
                    }
                }
            }
        }
        Flickable {
            id: scroll
            objectName: "setupScroll"
            anchors.top: header.bottom; anchors.bottom: footer.top
            anchors.topMargin: guide.compact ? 10 : 24
            anchors.bottomMargin: 12
            width: parent.width; clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width; contentHeight: Math.max(height,body.height)
            ScrollBar.vertical: ScrollBar {
                parent: form; x: form.width+12; y: scroll.y; height: scroll.height
                policy: scroll.contentHeight > scroll.height ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
            }
            Column {
                id: body
                width: form.width
                y: Math.max(0, Math.round((scroll.height-height)/2))
                spacing: guide.compact ? 14 : 30
                opacity: transition.phase(0,.84)
                transform: Translate { y: (1-transition.value)*18 }
                Column {
                    width: parent.width; spacing: guide.compact ? 5 : 9
                    Txt {
                        width: parent.width; wrapMode: Text.Wrap; elide: Text.ElideNone
                        font.pixelSize: guide.compact ? 28 : 35; font.bold: true; color: guide.navy
                        text: ui.t(["欢迎使用图片筛选器", "设置你的工作区", "选择喜欢的外观", "定制选片流程", "设置看图习惯", "平衡画质与速度", "安排好文件去向", "一切就绪"],
                                   ["Welcome to Photo Sorter", "Set up your workspace", "Choose your style", "Review your way", "Viewing and controls", "Quality and speed", "Organize your files", "You're ready"])[guide.step]
                    }
                    Note {
                        font.pixelSize: 14
                        text: [
                            ui.t("从初选到精修，先按你的习惯设置工作区。","Set up your workflow from first pass to final edit."),
                            ui.t("选择存放原片的文件夹，完成后自动打开。也可以稍后再选。","Choose a folder to open after setup, or add one later."),
                            ui.t("试试浅色与深色界面，左侧工具栏会同步预览玻璃效果。","Try light or dark mode and preview glass effects on the left."),
                            ui.t("决定如何浏览连拍、处理配对文件，以及何时切换到下一张。","Choose how to handle bursts, paired files and automatic advance."),
                            ui.t("选择熟悉的按键方案，在左侧样片上试一试。","Choose a shortcut scheme and try it on the sample."),
                            ui.t("根据电脑配置选择翻页方式。查看细节时可随时切回原图。","Choose how to load photos as you browse."),
                            ui.t("收藏目录用于分类处理，和导出时选择的目标文件夹相互独立。","Category folders are separate from your export destination."),
                            ui.t("点击任意一项返回调整。完成后，你还可以继续配置高级选项。","Select a row to make changes or open advanced settings below.")
                        ][guide.step]
                    }
                }
                Loader {
                    id: page
                    width: parent.width
                    sourceComponent: [welcome,workspace,appearance,culling,viewer,performance,files,summary][guide.step]
                }
            }
        }
        Item {
            id: footer
            width: parent.width; height: guide.compact ? 76 : 102
            anchors.bottom: parent.bottom
            Rule {}
            Btn {
                visible: guide.step > 0; objectName: "setupBack"
                anchors.verticalCenter: parent.verticalCenter
                height: 42; icon: "arrowleft"; label: ui.t("上一步","Back"); tone: ui.muted
                onHit: guide.go(guide.step-1)
            }
            Txt {
                visible: !guide.step; height: parent.height
                text: ui.t("偏好设置自动保存", "Preferences save automatically"); color: ui.muted
            }
            Btn {
                id: forward
                objectName: "setupNext"
                anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
                width: Math.max(156, call.width+54); height: 46; radius: 14
                color: guide.step && guide.step !== guide.last ? ui.solidBlue : (ui.dark ? "#114e9b" : "#092f61")
                Accessible.name: callText.text
                Row {
                    id: call
                    anchors.centerIn: parent; spacing: 13
                    LabelText {
                        id: callText; color: "white"; height: 21
                        text: !guide.step ? ui.t("开始设置","Get started") : guide.step !== guide.last ? ui.t("下一步","Continue")
                              : guide.folder ? ui.t("进入工作区","Open workspace") : ui.t("完成设置","Finish setup")
                    }
                    Ico { icon: "arrowright"; tint: "white"; width: 19; anchors.verticalCenter: parent.verticalCenter }
                }
                onHit: guide.next()
            }
        }
    }

    Component {
        id: welcome
        Column {
            spacing: guide.compact ? 19 : 28
            Feature {
                symbol: "stack"; title: ui.t("多线程处理引擎","Multithreaded engine")
                detail: ui.t("本机使用 "+guide.hw.workers+" 个工作线程，优先加载眼前的照片，后台预读下一张。",
                             guide.hw.workers+" workers prioritize the current photo and preload the next.")
            }
            Feature {
                symbol: "tune"; title: ui.t("液态玻璃工具栏","Liquid glass controls")
                detail: ui.t("在画面上直接打星和标记，玻璃的通透度由你调节。","Rate and flag directly on the image. Adjust the glass to your liking.")
            }
            Feature {
                symbol: "compare"; title: ui.t("连拍分组与对比","Burst stacks and comparison")
                detail: ui.t("折叠相邻连拍，并排比较相似画面，挑出最满意的一张。","Stack bursts and compare similar frames side by side.")
            }
            Choice {
                field: "language"; title: ui.t("界面语言","Language")
                labels: [ui.t("跟随系统","System"), "中文", "English"]
            }
        }
    }
    Component {
        id: workspace
        Column {
            spacing: guide.gap
            Btn {
                objectName: "setupFolder"
                width: parent.width; height: guide.compact ? 102 : 132
                color: ui.tint; radius: 18; border.color: Qt.alpha(ui.accent,.24)
                Accessible.name: folderTitle.text; tip: guide.folder
                Column {
                    width: parent.width-32; anchors.centerIn: parent; spacing: 6
                    Ico { anchors.horizontalCenter: parent.horizontalCenter; icon: "openfolder"; width: 32; tint: ui.blue }
                    LabelText {
                        id: folderTitle; anchors.horizontalCenter: parent.horizontalCenter; color: ui.blue
                        text: guide.folder ? ui.t("更换工作区", "Change folder") : ui.t("选择照片文件夹", "Choose a photo folder")
                    }
                    Txt {
                        width: parent.width; horizontalAlignment: Text.AlignHCenter; elide: Text.ElideMiddle
                        text: guide.folder || ui.t("也可以将文件夹拖到这里","Or drop a folder here"); color: ui.muted
                    }
                }
                onHit: guide.choose()
                Btn {
                    visible: !!guide.folder && guide.folder !== ui.nav.root
                    anchors.right: parent.right; anchors.rightMargin: 6; y: 6
                    icon: "dismiss"; tip: ui.t("取消选择","Clear selection"); tone: ui.blue
                    onHit: { guide.folder = ui.nav.root; guide.missing = false }
                }
                DropArea {
                    anchors.fill: parent
                    onEntered: d => { d.accepted = d.hasUrls }
                    onDropped: d => {
                        const path = d.urls.length === 1 ? Studio.setupDrop(String(d.urls[0])) : ""
                        guide.missing = !path
                        if (path) guide.folder = path
                    }
                    Rectangle {
                        visible: parent.containsDrag; anchors.fill: parent; radius: 18
                        color: Qt.alpha(ui.accent,.12); border.color: ui.blue; border.width: 2
                    }
                }
            }
            Note {
                visible: guide.missing; color: ui.danger
                text: ui.t("请选择一个可访问的本地文件夹。","Choose one accessible local folder.")
            }
            Choice {
                field: "flat"; title: ui.t("子文件夹","Subfolders")
                labels: ui.t(["树状浏览","平铺全部照片"],["Browse as a tree","Show all photos"])
                values: [false,true]
            }
            Choice {
                field: "square"; title: ui.t("网格布局","Photo grid")
                labels: [ui.l("original"),ui.l("square")]; values: [false,true]
            }
            GroupChoice {
                option: "folder"; visible: !ui.o.flat
                title: ui.t("文件夹预览","Folder preview")
                labels: ui.t(["首张照片","九宫格"],["First photo","Nine tiles"])
                values: ["windows","tiles"]
            }
            SwitchLine { field: "sidebar"; title: ui.t("显示文件夹侧栏","Show folder sidebar") }
        }
    }
    Component {
        id: appearance
        Column {
            spacing: guide.gap
            Choice {
                title: ui.t("明暗模式","Appearance"); field: "theme"
                labels: ui.t(["跟随系统","浅色","深色"],["System","Light","Dark"])
            }
            Column {
                width: parent.width; spacing: 10
                LabelText { text: ui.t("主题色   ·   ","Accent   ·   ")+guide.themeName }
                Row {
                    width: parent.width; spacing: (width-8*42)/7
                    Repeater {
                        model: settingsBridge.themeList
                        Btn {
                            required property int index
                            required property var modelData
                            objectName: "setupColor"+index
                            width: 42; height: 42; radius: 21
                            tip: guide.swatchName(index); color: "transparent"
                            active: settingsBridge.theme === modelData.id
                            border.width: active ? 2 : 0; border.color: swatch.color
                            Accessible.checkable: true; Accessible.checked: active
                            Rectangle {
                                id: swatch
                                anchors.centerIn: parent; width: 32; height: 32; radius: 16
                                color: Tokens.themes[modelData.id].accent
                                Ico { anchors.centerIn: parent; icon: "checkmark"; visible: active; width: 20; tint: "white" }
                            }
                            onHit: settingsBridge.setTheme(modelData.id)
                        }
                    }
                }
            }
            RangeLine {
                objectName: "setupClarity"
                title: ui.t("玻璃通透度","Glass clarity"); current: settingsBridge.glassClarity
                onCommit: n => settingsBridge.setGlassClarity(n)
            }
            RangeLine {
                title: ui.t("浅色界面亮度","Light mode brightness"); current: settingsBridge.lightTone
                onCommit: n => settingsBridge.setTone(false,n)
            }
            RangeLine {
                title: ui.t("深色界面亮度","Dark mode brightness"); current: settingsBridge.darkTone
                onCommit: n => settingsBridge.setTone(true,n)
            }
        }
    }
    Component {
        id: culling
        Column {
            spacing: guide.compact ? 3 : 7
            SwitchLine { field: "advance" }
            SwitchLine { field: "rounds"; detail: ui.t("初选时看过但未标记的照片会进入待定。","Unflagged photos you viewed go to the second pass.") }
            SwitchLine { field: "keep" }
            Rule {}
            SwitchLine { field: "merge" }
            SwitchLine { field: "raw"; enabled: ui.o.merge; title: ui.t("配对后优先显示 RAW 预览","Prefer RAW preview over JPEG") }
            SwitchLine { field: "fold" }
            GroupChoice {
                option: "scope"
                title: ui.t("折叠时标记哪一张","When flagging a stack")
                labels: ui.t(["当前照片","整组","每次询问","进入组内"],["Cover","Group","Ask","Expand"])
                values: ["current","group","ask","inside"]
            }
            Item {
                width: parent.width; height: opening.height
                GroupChoice {
                    id: opening
                    option: "opening"
                    title: ui.t("双击照片组","Double-click a stack")
                    labels: ui.t(["查看器","原地展开","悬浮窗口","二级工作区"],["Viewer","Inline","Popup","Workspace"])
                    values: ["viewer","inline","floating","workspace"]
                }
                Btn {
                    id: more
                    objectName: "setupMoreGroups"
                    anchors.right: parent.right; height: 23; px: 12; glyph: 14
                    label: ui.t("堆叠外观与动效","Stack style and animation")
                    icon: active ? "chevronup" : "chevrondown"; tone: ui.blue
                    onHit: active = !active
                    Connections {
                        target: scroll
                        function onContentHeightChanged() {
                            if (more.active) scroll.contentY = Math.max(0,scroll.contentHeight-scroll.height)
                        }
                    }
                }
            }
            GroupChoice {
                visible: more.active; option: "stack"
                title: ui.t("堆叠外观","Stack style")
                labels: ui.t(["自然错落","整齐叠放"],["Staggered","Aligned"])
                values: ["natural","aligned"]
            }
            GroupChoice {
                visible: more.active; option: "animation"
                title: ui.t("聚合动画","Stack animation")
                labels: ui.t(["自适应","快速","关闭"],["Adaptive","Fast","Off"])
                values: ["adaptive","fast","off"]
            }
        }
    }
    Component {
        id: viewer
        Column {
            spacing: guide.compact ? 8 : 14
            Choice {
                title: ui.t("快捷键方案","Shortcut scheme"); field: "scheme"
                labels: [ui.t("图片筛选器","Photo Sorter"),"Lightroom","Photo Mechanic"]
            }
            Choice {
                title: ui.t("鼠标滚轮","Mouse wheel"); field: "wheel"
                labels: ui.t(["缩放","切换照片","移动画面"],["Zoom","Browse","Pan"])
            }
            Choice {
                title: ui.t("双击照片","Double-click a photo"); field: "double"
                labels: [ui.l("zoom"),ui.l("grid")]
            }
            Choice {
                title: ui.t("幻灯片停留时间","Slideshow duration"); field: "seconds"
                labels: ["2 s","3 s","5 s","10 s"]; values: [2,3,5,10]
            }
            Grid {
                width: parent.width; columns: 2; columnSpacing: 10
                Repeater {
                    model: ["enlarge","hints","strip","info"]
                    SwitchLine {
                        required property string modelData
                        width: (parent.width-10)/2; field: modelData
                        title: modelData === "strip" ? ui.l("film") : ui.l(modelData)
                    }
                }
            }
        }
    }
    Component {
        id: performance
        Column {
            spacing: guide.compact ? 9 : 14
            Rectangle {
                width: parent.width; height: guide.compact ? 65 : 78; radius: 16; color: ui.tint
                Row {
                    anchors.fill: parent
                    Repeater {
                        model: [ [guide.hw.cpu || "—", ui.t("逻辑处理器","Logical CPUs")],
                                 [guide.hw.memory ? guide.hw.memory+" GB" : "—", ui.t("物理内存","Memory")],
                                 [guide.hw.workers, ui.t("引擎线程","Workers")] ]
                        Column {
                            required property var modelData
                            width: parent.width/3; anchors.verticalCenter: parent.verticalCenter; spacing: 3
                            Txt { anchors.horizontalCenter: parent.horizontalCenter; text: modelData[0]; font.pixelSize: 21; font.bold: true; color: guide.navy }
                            Txt { anchors.horizontalCenter: parent.horizontalCenter; text: modelData[1]; color: ui.muted }
                        }
                    }
                }
            }
            Choice {
                objectName: "quality"; title: ui.t("翻页画质","Browsing quality")
                labels: ui.t(["始终原图","自动","高","中","低"],["Original","Auto","High","Medium","Low"])
                values: ["original","auto","high","medium","low"]
                current: settingsBridge.viewerOriginalNav ? "original" : settingsBridge.qualityMode
                onChooseValue: val => {
                    if (val !== "original") settingsBridge.setQualityMode(val)
                    settingsBridge.setViewerOriginalNav(val === "original")
                }
            }
            Note {
                text: settingsBridge.viewerOriginalNav
                    ? ui.t("原图保留更多细节。大图翻页较慢时，建议改为自动。","Originals preserve detail. Try Auto if large files feel slow.")
                    : ui.t("允许预览占位。自动模式会根据电脑当前负载调节解码画质。","Previews are enabled. Auto adapts quality to system load.")
            }
            RangeLine {
                objectName: "setupCache"
                low: 64; high: 65536; title: ui.t("缩略图缓存上限","Thumbnail cache limit")
                current: settingsBridge.thumbCacheMb
                onCommit: n => settingsBridge.setThumbCacheMb(n)
            }
            SwitchLine {
                field: "gpu"; title: ui.t("GPU 实时调色","GPU grading")
                detail: ui.gpu ? ui.t("已启用着色器预览","Shader preview enabled") : ui.t("当前由 CPU 预览","Currently using CPU preview")
            }
            SwitchLine {
                field: "hdr"; title: ui.t("HDR 高光预览","HDR highlight preview")
                detail: ui.t("在支持 HDR 的屏幕上单独查看原片。","Open originals separately on an HDR display.")
            }
        }
    }
    Component {
        id: files
        Column {
            spacing: guide.gap
            FileLine {
                title: ui.t("收藏根目录","Category destination")
                path: settingsBridge.favoriteRoot
                onHit: settingsBridge.pickFavoriteRoot()
            }
            FileLine {
                title: ui.t("外部编辑软件","External editor"); symbol: "apps"
                path: ui.o.editor
                onHit: Studio.chooseEditor()
            }
            SwitchLine {
                field: "tagDirs"
                detail: ui.t("导出时按标签建子文件夹，每个标签各存一份。","Export a copy in a separate folder for each tag.")
            }
            RangeLine {
                low: 1; high: 1048576; title: ui.t("大文件提醒阈值","Large file warning threshold")
                current: settingsBridge.largeFileMb
                onCommit: n => settingsBridge.setLargeFileMb(n)
            }
            GroupChoice {
                option: "storage"
                title: ui.t("手动合并照片时","Manual grouping")
                labels: ui.t(["虚拟分组","实体文件夹"],["Virtual groups","Physical folders"])
                values: ["virtual","physical"]
            }
            Note { text: ui.t("虚拟分组只保存记录。实体分组会在确认后移动原文件。","Virtual groups save a record. Physical groups move originals after confirmation.") }
        }
    }
    Component {
        id: summary
        Column {
            spacing: guide.compact ? 5 : 10
            Repeater {
                model: [
                    guide.folder || ui.t("稍后选择","Choose later"),
                    guide.themeName+"  ·  "+ui.t(["跟随系统","浅色","深色"],["System","Light","Dark"])[ui.o.theme],
                    ui.o.rounds ? ui.l("rounds") : ui.t("单轮选片","One pass"),
                    [ui.t("图片筛选器","Photo Sorter"),"Lightroom","Photo Mechanic"][ui.o.scheme],
                    (settingsBridge.viewerOriginalNav ? ui.t("原图","Original") :
                        ui.t({auto:"自动",high:"高",medium:"中",low:"低"},{auto:"Auto",high:"High",medium:"Medium",low:"Low"})[settingsBridge.qualityMode])
                        +"  ·  "+settingsBridge.thumbCacheMb+" MB",
                    settingsBridge.favoriteRoot
                ]
                Btn {
                    required property int index
                    required property string modelData
                    width: parent.width; height: guide.compact ? 40 : 48
                    color: ui.subtle; radius: 11
                    Accessible.name: guide.chapters[index+1]+" "+modelData
                    LabelText { x: 15; height: parent.height; text: guide.chapters[index+1] }
                    Txt {
                        x: 124; width: parent.width-169; height: parent.height
                        elide: Text.ElideMiddle; horizontalAlignment: Text.AlignRight; color: ui.muted; text: modelData
                    }
                    Ico { anchors.right: parent.right; anchors.rightMargin: 14; anchors.verticalCenter: parent.verticalCenter; width: 15; tint: ui.blue; icon: "chevronright" }
                    onHit: guide.go(index+1)
                }
            }
            Item { width: 1; height: 3 }
            LabelText { text: ui.t("完成后继续设置","Finish and customize") }
            Flow {
                width: parent.width; spacing: 6
                Repeater {
                    model: [3,4,5,7]
                    Btn {
                        required property int modelData
                        label: ui.l(ui.settingsPages[modelData]); tone: ui.blue; color: ui.tint
                        onHit: guide.finish(modelData)
                    }
                }
            }
        }
    }
}
