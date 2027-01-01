import QtQuick
import QtQuick.Controls
import settings
import "../ProjectInfo.js" as Project
import glass as Glass
import "Words.js" as Words

Item {
    id: prefs
    implicitWidth: 1000
    implicitHeight: 752
    readonly property var pages: ui.settingsPages
    readonly property int page: ui.page
    readonly property var order: [0,1,2,3,9,4,5,6,7,8]
    readonly property int rowIndex: order.indexOf(page)
    property int previousRow: -1
    property int direction: 1
    Glass.Reveal { id: sectionMotion; enter: 305 }
    readonly property real pageIn: Math.min(sectionMotion.value, motion.phase(.58, .99))
    readonly property int extraSection: [0,4,-1,-1,1,-1,-1,3,5,2][page] ?? -1
    // General has a long page before the embedded controls. Avoid constructing
    // those during its entrance, but expose them immediately on other tabs.
    property bool extrasReady: false
    Connections {
        target: overlay
        function onProgressChanged() {
            if (overlay.progress === 1) prefs.extrasReady = true
        }
    }
    property string expanded: ""
    property string confirmAction: ""
    function changePage() {
        scroll.contentY = 0
        confirmAction = ""
        Studio.bind("")
    }
    onRowIndexChanged: {
        if (previousRow < 0) return
        direction = rowIndex > previousRow ? 1 : -1
        previousRow = rowIndex
        sectionMotion.replay()
        Qt.callLater(changePage)
    }
    Component.onCompleted: {
        previousRow = rowIndex
        if (ui.modal === "settings") forceActiveFocus()
    }
    component Heading: Txt {
        x: 0; width: scroll.width; height: Math.max(36, implicitHeight + 16)
        color: ui.ink; font.pixelSize: 14; font.bold: true; wrapMode: Text.Wrap; elide: Text.ElideNone
    }
    component Block: Rectangle {
        width: scroll.width; height: 50; radius: 11; color: ui.panel; border.color: ui.outline
    }
    component Toggle: Rectangle {
        id: sw
        property bool value
        property string label
        signal hit()
        width: 36; height: 21; radius: 11
        color: value ? ui.solidBlue : ui.dark ? "#646e7c" : "#8995a8"
        activeFocusOnTab: true
        Accessible.role: Accessible.CheckBox
        Accessible.name: label
        Accessible.checked: value
        Accessible.onPressAction: hit()
        Keys.onSpacePressed: hit()
        Keys.onReturnPressed: hit()
        Rectangle {
            anchors.fill: parent; anchors.margins: -3
            border.color: ui.blue; color: "transparent"; radius: 13; visible: sw.activeFocus
        }
        Rectangle {
            x: sw.value ? 17 : 2; y: 2; width: 17; height: 17; radius: 9; color: "white"
            Behavior on x { NumberAnimation { duration: 245; easing.type: Easing.OutBack; easing.overshoot: 1.35 } }
            scale: togglePress.scale
        }
        Glass.PressMotion { id: togglePress; down: knob.pressed; strength: .17 }
        MouseArea { id: knob; anchors.fill: parent; anchors.margins: -5; cursorShape: Qt.PointingHandCursor; onClicked: sw.hit() }
    }
    component Choice: Rectangle {
        id: choiceGroup
        property string field
        property var values: []
        property var numbers: []
        width: choices.width + 6; height: 34; radius: 8; color: ui.tile; border.color:ui.outline
        Row {
            id: choices
            x: 3; y: 3
            Repeater {
                model: choiceGroup.values
                Btn {
                    required property int index
                    required property string modelData
                    readonly property var val: choiceGroup.numbers.length ? choiceGroup.numbers[index] : index
                    label: modelData; px: 12; height: 28; radius: 6
                    bold: ui.o[choiceGroup.field] === val
                    color: bold ? ui.panel : "transparent"; tone: bold ? ui.blue : ui.muted
                    onHit: { Studio.bind(""); ui.opt(choiceGroup.field, val) }
                }
            }
        }
    }
    component Option: Block {
        id: opt
        property string field
        property string label: ui.l(field)
        property string desc
        property var values: []
        property var numbers: []
        height: Math.max(56, words.implicitHeight + 28)
        opacity: enabled ? 1 : 0.55
        color: hit.containsMouse ? ui.subtle : ui.panel
        Column {
            id: words
            x: 18; anchors.verticalCenter: parent.verticalCenter
            width: Math.max(120,opt.width - (opt.values.length ? choice.width : 40) - 52); spacing: 5
            Txt { width: parent.width; text: opt.label; wrapMode: Text.Wrap; elide:Text.ElideNone }
            Txt {
                visible: !!opt.desc; width: parent.width; text: opt.desc
                color: ui.muted; font.pixelSize: 12; wrapMode: Text.Wrap; elide: Text.ElideNone
            }
        }
        MouseArea {
            id: hit
            anchors.fill: parent; enabled: !opt.values.length; hoverEnabled: true
            cursorShape: Qt.PointingHandCursor; onClicked: ui.toggle(opt.field)
        }
        Toggle {
            visible: !opt.values.length; label: opt.label
            anchors.right: parent.right; anchors.rightMargin: 18; anchors.verticalCenter: parent.verticalCenter
            value: !!ui.o[opt.field]; onHit: ui.toggle(opt.field)
        }
        Choice {
            id: choice
            visible: opt.values.length > 0; anchors.right: parent.right; anchors.rightMargin: 18
            anchors.verticalCenter: parent.verticalCenter; values: opt.values; numbers: opt.numbers; field: opt.field
        }
    }
    Rectangle {
        anchors.fill:parent; anchors.margins:1; radius:17
        color:ui.subtle
        Rectangle {
            width:206; height:parent.height; radius:17; color:ui.rail
            Rectangle {anchors.right:parent.right;width:18;height:parent.height;color:parent.color}
        }
    }
    Rectangle {
        x:22;y:22;width:32;height:32;radius:10;color:ui.tint
        Ico {
            anchors.centerIn:parent;icon:"settings";width:19;tint:ui.blue
            rotation: -95 * (1 - motion.phase(.38, 1))
        }
    }
    Txt { x: 65; height: 76; text: ui.l("settings"); font.bold: true; font.pixelSize: 19 }
    // One travelling selection instead of separate flashes on the two rows.
    Rectangle {
        id: indicator
        objectName: "settingsIndicator"
        x: 13; width: 180; height: 40; radius: 10; color: ui.tint
        y: 82 + prefs.rowIndex * 44 + (prefs.rowIndex >= 5 ? 16 : 0) + (prefs.rowIndex >= 9 ? 16 : 0)
        Behavior on y { NumberAnimation { duration: 265; easing.type: Easing.OutBack; easing.overshoot: .62 } }
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter; width: 3; radius: 1.5; color: ui.blue
            height: 18 + 14 * Math.sin(Math.PI * sectionMotion.value)
        }
    }
    Column {
        x: 13; y: 82; spacing: 4
        Repeater {
            model: prefs.order
            Item {
                id: pageRow
                required property int index
                required property int modelData
                readonly property bool current: modelData === prefs.page
                readonly property real appear: motion.phase(.34 + index * .044, .79 + index * .023)
                opacity: appear
                transform: Translate { x: -16 * (1 - pageRow.appear) }
                width: 180; height: index === 5 || index === 9 ? 56 : 40
                Rectangle { y: 4; height: 1; width: parent.width - 18; x: 9; visible: pageRow.height > 40; color: ui.line }
                Btn {
                    anchors.bottom: parent.bottom; width: parent.width; height: 40; radius: 10
                    active: pageRow.current
                    color: "transparent"
                    Accessible.name: ui.l(prefs.pages[pageRow.modelData])
                    onHit: ui.page = pageRow.modelData
                    Ico {
                        x: 12; width: 17; anchors.verticalCenter: parent.verticalCenter
                        icon: ["settings", "grid", "image", "panel", "list", "filter", "arrowupload", "folder", "info", "tune", "apps"][pageRow.modelData]
                        tint: pageRow.current ? ui.blue : ui.muted
                    }
                    Txt {
                        x: 42; height: parent.height; width: parent.width - x - 9
                        text: ui.l(prefs.pages[pageRow.modelData]); font.bold: pageRow.current
                        color: pageRow.current ? ui.blue : ui.ink
                    }
                }
            }
        }
    }
    Rectangle { x: 206; y: 1; width: 1; height: parent.height - 2; color: ui.line }
    Txt {
        x: 235; height: 76; text: ui.l(pages[page]); font.bold: true; font.pixelSize: 21
        opacity: .35 + .65 * prefs.pageIn
        transform: Translate { y: prefs.direction * 12 * (1 - prefs.pageIn) }
    }
    Btn {
        objectName: "replaySetup"
        anchors.right: saveHint.left; anchors.rightMargin: 16; y: 22
        icon: "play"; label: ui.t("重新运行引导", "Run setup again")
        tone: ui.blue
        onHit: ui.run("setup")
    }
    Txt {
        id: saveHint
        anchors.right: parent.right; anchors.rightMargin: 76; height: 76; color: ui.muted
        font.pixelSize: 12; text: ui.t("更改自动保存", "Changes save automatically")
    }
    Btn {
        anchors.right: parent.right; anchors.rightMargin: 24; y: 22
        icon: "dismiss"; glyph: 14; tip: ui.t("关闭设置", "Close settings") + "  Esc"
        onHit: ui.leaveOverlay()
    }
    Rectangle { x:235; y:70; width:parent.width-x-29; height:1; color:ui.line }
    Flickable {
        id: scroll
        objectName: "settingsScroll"
        x: 235; y: 76; width: parent.width - x - 29; height: parent.height - y - 12
        clip: true; contentWidth: width; contentHeight: content.implicitHeight + 24; boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { parent: prefs; x: prefs.width - 16; y: scroll.y; height: scroll.height }
        Column {
            id: content
            width: parent.width; spacing: 4
            opacity: .12 + .88 * prefs.pageIn
            transform: Translate {
                x: 16 * (1 - prefs.pageIn)
                y: prefs.direction * 24 * (1 - prefs.pageIn)
            }
            Column {
                visible:prefs.page===0;spacing:5
                width: scroll.width
                Heading {text:ui.t("明暗模式","Appearance")}
                Row {
                    spacing:12
                    Repeater {
                        model:ui.t(["自动 · 跟随系统","浅色","深色"],["Follow system","Light","Dark"])
                        Btn {
                            id:modeCard
                            required property int index
                            required property string modelData
                            width:Math.floor((scroll.width-24)/3);height:102;radius:12
                            active:ui.o.theme===index
                            color:active?ui.tint:ui.panel
                            border.width:active?2:1;border.color:active?ui.blue:ui.outline
                            Accessible.name:modelData
                            onHit:ui.opt("theme",index)
                            Item {
                                x:12;y:11;width:parent.width-24;height:52
                                Repeater {
                                    model:2
                                    Item {
                                        id:sample
                                        required property int index
                                        readonly property bool night:index===1
                                        visible:modeCard.index===0||modeCard.index===index+1
                                        x:modeCard.index===0?index*parent.width/2:0
                                        width:modeCard.index===0?parent.width/2:parent.width
                                        height:parent.height;clip:true
                                        Rectangle {
                                            x:-sample.x;width:modeCard.width-24;height:parent.height;radius:6
                                            color:Glass.Tokens.shade(sample.night?Glass.Tokens.theme.darkBg:Glass.Tokens.theme.lightBg,sample.night)
                                            border.color:Qt.alpha(ui.muted,.16)
                                            Rectangle {x:7;y:7;width:parent.width*.23;height:38;radius:4;color:sample.night?"#35ffffff":"#190f2544"}
                                            Rectangle {x:11;y:13;width:parent.width*.23-8;height:6;radius:3;color:ui.accent}
                                            Row {
                                                x:parent.width*.23+14;y:8;spacing:5
                                                Repeater {
                                                    model:3
                                                    Rectangle {
                                                        required property int index
                                                        height:36;radius:4;width:(modeCard.width*.77-50)/3
                                                        color:Qt.alpha(ui.accent,[.65,.32,.17][index])
                                                        Rectangle {x:4;y:27;width:parent.width-8;height:4;radius:2;color:sample.night?"#88ffffff":"#55000000"}
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            Txt {x:14;y:64;height:34;width:parent.width-46;text:modeCard.modelData;font.bold:modeCard.active}
                            Ico {visible:modeCard.active;anchors.right:parent.right;anchors.rightMargin:13;y:74;width:15;icon:"checkmark";tint:ui.blue}
                        }
                    }
                }
                Heading {text:ui.t("界面亮度","Interface brightness")}
                Repeater {
                    model: 2
                    Block {
                        id: toneRow
                        required property int index
                        readonly property bool night: index === 1
                        readonly property int level: night ? settingsBridge.darkTone : settingsBridge.lightTone
                        height: 56
                        Rectangle {
                            x:16; y:10; width:48; height:36; radius:6; border.color:ui.line
                            color:Glass.Tokens.shade(toneRow.night ? Glass.Tokens.theme.darkBg : Glass.Tokens.theme.lightBg,toneRow.night)
                            Rectangle {x:7;y:8;width:26;height:5;radius:2;color:ui.accent}
                            Rectangle {x:7;y:20;width:34;height:4;radius:2;color:toneRow.night?"#88ffffff":"#77000000"}
                        }
                        Txt {x:78;height:parent.height;width:150;text:toneRow.night?ui.t("深色界面亮度","Dark brightness"):ui.t("浅色界面亮度","Light brightness")}
                        Skid {
                            id:toneSlider
                            x:235; width:parent.width-369; anchors.verticalCenter:parent.verticalCenter
                            from:0;to:100;stepSize:1; value:toneRow.level
                            onMoved:settingsBridge.setTone(toneRow.night,Math.round(value))
                        }
                        Txt {x:parent.width-120;width:42;height:parent.height;text:toneRow.level+"%";color:ui.muted}
                        Btn {x:parent.width-76;width:64;y:12;label:ui.t("重置","Reset");enabled:toneRow.level!==50;onHit:settingsBridge.setTone(toneRow.night,50)}
                    }
                }
                Block {
                    height: 56
                    Item {
                        x:16; y:10; width:48; height:36
                        Rectangle {
                            id: glassSample
                            anchors.fill: parent
                            radius: 7
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop {position:0; color: "#48bcae"}
                                GradientStop {position:.55; color: ui.accent}
                                GradientStop {position:1; color: "#ef989a"}
                            }
                        }
                        Glass.LiquidCapsule {
                            anchors.centerIn:parent
                            width:40; height:22
                            backdrop:glassSample
                            enabled:false
                        }
                    }
                    Txt {x:78;height:parent.height;width:150;text:ui.t("玻璃通透度","Glass clarity")}
                    Skid {
                        objectName:"glassClaritySlider"
                        x:235; width:parent.width-369; anchors.verticalCenter:parent.verticalCenter
                        from:0;to:100;stepSize:1; value:settingsBridge.glassClarity
                        Accessible.name:ui.t("玻璃通透度","Glass clarity")
                        onMoved:settingsBridge.setGlassClarity(Math.round(value))
                    }
                    Txt {x:parent.width-120;width:42;height:parent.height;text:settingsBridge.glassClarity+"%";color:ui.muted}
                    Btn {x:parent.width-76;width:64;y:12;label:ui.t("重置","Reset");enabled:settingsBridge.glassClarity!==82;onHit:settingsBridge.setGlassClarity(82)}
                }
                Heading {text:ui.t("主题色","Accent color")}
                Grid {
                    width:scroll.width; columns:4; spacing:8
                    Repeater {
                        model:settingsBridge.themeList
                        Btn {
                            id:swatch
                            required property var modelData
                            objectName:"theme_"+modelData.id
                            width:Math.floor((scroll.width-24)/4);height:48;radius:10
                            active:settingsBridge.theme===modelData.id
                            color:active?ui.tint:ui.panel
                            border.color:active?ui.blue:ui.outline
                            Accessible.name:modelData.label
                            Rectangle {x:12;y:12;width:24;height:24;radius:12;color:Glass.Tokens.themes[swatch.modelData.id].accent}
                            Txt {x:46;height:parent.height;width:parent.width-72;text:swatch.modelData.label;font.bold:swatch.active}
                            Ico {visible:swatch.active;icon:"checkmark";width:14;anchors.right:parent.right;anchors.rightMargin:10;anchors.verticalCenter:parent.verticalCenter;tint:ui.blue}
                            onHit:settingsBridge.setTheme(modelData.id)
                        }
                    }
                }
                Heading {text:ui.t("语言与布局","Language and layout")}
                Option {field:"language";label:ui.t("语言","Language");values:[ui.t("跟随系统","System"),"中文","English"]}
                Option {field:"square";label:ui.t("网格视图","Grid layout");values:[ui.l("original"),ui.l("square")];numbers:[false,true]}
            }
            Column {
                width:scroll.width;visible:prefs.page===1;spacing:5
                Heading{text:ui.t("选片","Culling")}
                Option {field:"advance"}
                Option {
                    field: "rounds"
                    desc: ui.o.keys.first + ui.t(" 开始浏览未看过的照片。未做决定的照片会进入待定，按 ", " starts unseen photos. Viewed photos without flags become pending. Press ") + ui.o.keys.second + ui.t(" 集中复选。", " to review them.")
                }
                Option {field:"keep";desc:ui.t("暂时隐藏的照片会在重新显示时恢复选中。批量操作只处理当前显示的选中照片。","Batch actions only apply to visible selections.")}
                Heading{text:ui.t("文件与文件夹","Files and folders")}
                Option {field:"flat";values:ui.t(["树状","平铺"],["Tree","Flat"]);numbers:[false,true];desc:ui.t("树状逐层浏览，平铺显示所有子文件夹中的照片。","Flat mode includes all subfolders.")}
                Option {field:"merge"}
                Option {field:"raw";enabled:ui.o.merge;label:ui.t("RAW+JPG 优先显示 RAW 预览","Prefer RAW preview");desc:ui.t("关闭时显示相机直出的 JPG","Otherwise display the camera JPEG.")}
                Option {field:"fold"}
                Option {field:"hints"}
            }
            Column {
                width:scroll.width;visible:prefs.page===2;spacing:5
                Heading{text:ui.t("照片显示","Display")}
                Option {field:"gpu";label:ui.t("GPU 实时调色","GPU grading");desc:ui.gpu?ui.t("已启用着色器预览","Shader preview enabled"):ui.t("正在使用 CPU 预览","CPU fallback")}
                Option {field:"hdr";label:ui.t("HDR 高光预览","HDR highlight preview");desc:ui.t("暗房使用 SDR 映射。点击 HDR 在支持的屏幕单独打开 scRGB 原片。","SDR in viewer. Use HDR for a separate scRGB preview on supported displays.")}
                Option {field:"enlarge"}
                Option {field:"seconds";label:ui.t("幻灯片每张停留","Slideshow");values:["2 s","3 s","5 s","10 s"];numbers:[2,3,5,10]}
                Heading{text:ui.t("鼠标与触控板","Mouse and trackpad")}
                Option {field:"wheel";label:ui.t("滚轮","Wheel");values:ui.t(["缩放","切换照片","移动画面"],["Zoom","Next","Pan"])}
                Option {field:"double";label:ui.t("双击照片","Double click");values:[ui.l("zoom"),ui.l("grid")];desc:ui.t("仅作用于预览界面：双击画面在缩放/还原之间切换，或直接返回网格。","Preview only: double-click toggles zoom or returns to the grid.")}
            }
            Column {
                width:scroll.width;visible:prefs.page===3;spacing:6
                Heading {text:ui.t("拖动左侧手柄排序，点击模块选择显示字段。","Drag handles to reorder. Click a section to select fields.")}
                Repeater {
                    id:sections;model:ui.o.modules
                    Block {
                        id:section
                        required property int index
                        required property string modelData
                        property string key:modelData
                        height:46+(prefs.expanded===key?fields.height+12:0)
                        z:handle.pressed?2:0
                        border.color:handle.pressed?ui.blue:"transparent"
                        transform:Translate {
                            y:handle.delta
                            Behavior on y {enabled:!handle.pressed;NumberAnimation{duration:180;easing.type:Easing.OutCubic}}
                        }
                        Ico {x:15;y:14;icon:"list";width:17;tint:handle.pressed?ui.blue:ui.muted}
                        MouseArea {
                            id:handle
                            width:48;height:46;cursorShape:Qt.SizeVerCursor;preventStealing:true
                            property real start
                            property real delta:0
                            onPressed:e=>start=mapToItem(scroll,0,e.y).y
                            onPositionChanged:e=>{if(pressed)delta=mapToItem(scroll,0,e.y).y-start}
                            onCanceled:delta=0
                            onReleased:e=>{
                                let rows=ui.o.modules.slice(),to=index
                                let target=section.y+delta+23
                                for(let i=0;i<sections.count;i++){
                                    let child=sections.itemAt(i)
                                    if(child && target>=child.y-3)to=i
                                }
                                if(target<0)to=0
                                delta=0
                                if(to===index)return
                                rows.splice(to,0,rows.splice(index,1)[0]);ui.opt("modules",rows)
                            }
                        }
                        Btn {
                            x:46; width:parent.width-120; height:46
                            enabled: ui.o.fields[section.key].length > 0
                            Accessible.name: Words.moduleName(section.key,ui.o.english)
                            opacity: 1
                            onHit:prefs.expanded=prefs.expanded===section.key?"":section.key
                            Txt {x:7;height:46;text:Words.moduleName(section.key,ui.o.english)}
                            Ico {visible:parent.enabled;anchors.verticalCenter:parent.verticalCenter;x:parent.width-26;width:14;icon:prefs.expanded===section.key?"chevronup":"chevrondown";tint:ui.muted}
                        }
                        Toggle {label:Words.moduleName(section.key,ui.o.english);x:parent.width-55;y:12;value:!ui.o.hidden.includes(key);onHit:prefs.hide(key)}
                        Flow {
                            id:fields;x:10;y:46;width:parent.width-20;spacing:4;visible:prefs.expanded===key
                            Repeater {
                                model:prefs.expanded===section.key?ui.o.fields[section.key]:[]
                                Btn {required property string modelData;label:modelData==="folder"?ui.t("文件夹","Folder"):ui.l(modelData);active:!ui.o.hidden.includes(section.key+"."+modelData);onHit:prefs.hide(section.key+"."+modelData)}
                            }
                        }
                    }
                }
                Btn {label:ui.t("恢复默认","Reset");tone:ui.blue;onHit:{ui.opt("hidden",[]);ui.opt("modules",["hist","exposure","tags","camera","recipe","file","crop"])}}
            }
            Column {
                width:scroll.width;visible:prefs.page===4;spacing:5
                Field {
                    id:find
                    width:scroll.width; height:35; search:true
                    placeholderText:ui.t("搜索命令或按键…","Search commands or shortcuts…")
                    onActiveFocusChanged:if(activeFocus)Studio.bind("")
                    onTextChanged:scroll.contentY=0
                }
                Option {field:"scheme";label:ui.t("快捷键方案","Scheme");values:[ui.t("图片筛选器","Photo Sorter"),"Lightroom","Photo Mechanic"]}
                Row {
                    width:scroll.width
                    Txt {
                        width:parent.width-resetKeys.width; height:32; color:ui.muted; font.pixelSize:12
                        text:ui.t("点击右侧按键即可修改","Click a shortcut to change it")
                    }
                    Btn {
                        id:resetKeys
                        readonly property bool armed:prefs.confirmAction==="bindings"
                        label:armed?ui.t("确认恢复当前方案","Reset this scheme?"):ui.t("恢复当前方案默认值","Reset scheme")
                        tone:armed?ui.danger:ui.blue
                        enabled:Object.keys(ui.o.bindings[String(ui.o.scheme)]||{}).length>0
                        onHit:{
                            Studio.bind("")
                            if(!armed){prefs.confirmAction="bindings";return}
                            let all=Object.assign({},ui.o.bindings)
                            delete all[String(ui.o.scheme)]
                            prefs.confirmAction=""
                            ui.opt("bindings",all)
                        }
                    }
                }
                Repeater {
                    id:shortcuts
                    model:prefs.page===4?ui.o.keyOrder.filter(k=>(ui.l(k)+" "+ui.o.keys[k]).toLowerCase().includes(find.text.trim().toLowerCase())):[]
                    Block {
                        required property string modelData
                        Txt {x:14;height:50;width:parent.width-keyButton.width-42;text:ui.l(modelData)}
                        Btn {
                            id:keyButton
                            anchors.right:parent.right;anchors.rightMargin:14;y:9
                            label:active?ui.t("请按新键…（Esc 取消）","Press a key… (Esc cancels)"):ui.o.keys[modelData]
                            active:Studio.capturing===modelData;color:active?ui.tint:ui.panel
                            onHit:{prefs.forceActiveFocus();prefs.confirmAction="";Studio.bind(active?"":modelData)}
                        }
                    }
                }
                Txt {visible:!shortcuts.count;height:42;text:ui.t("没有找到匹配的快捷键","No matching shortcuts");color:ui.muted}
            }
            Column {
                width:scroll.width;visible:prefs.page===5;spacing:4
                Heading {text:ui.t("滤镜管理","Manage looks")}
                Row {
                    spacing:10
                    Btn {solid:true;label:ui.l("import");onHit:Studio.importLook()}
                    Btn {label:ui.t("提取尼康机内配方（JSON）","Extract Nikon settings (JSON)");onHit:Studio.extractRecipe()}
                }
                Txt {text:"LUT   ·   .cube    .3dl    .png    .vlt";color:ui.muted;height:30}
                Repeater {
                    model:prefs.page===5?ui.o.looks||[]:[]
                    Block {
                        id:profile
                        required property string modelData
                        required property int index
                        Txt {x:13;height:parent.height;width:parent.width-150;text:profile.modelData;elide:Text.ElideMiddle}
                        Row {
                            anchors.right:parent.right;anchors.rightMargin:9;y:9
                            Btn {
                                enabled:!!ui.cur.mediaId&&ui.cur.kind!=="video"
                                label:ui.t("应用","Apply");tone:ui.blue
                                tip:ui.t("应用到当前照片或图库选中项","Apply to current file or library selection")
                                onHit:{Studio.setLook(profile.modelData);ui.showGradedPhoto();ui.leaveOverlay()}
                            }
                            Btn {visible:profile.index>=7;icon:"dismiss";tip:ui.t("移出列表，保留文件","Remove from list");onHit:Studio.removeProfile(profile.modelData)}
                        }
                    }
                }
            }
            Column {
                visible:prefs.page>=6 && prefs.page<=8;spacing:12;width:scroll.width
                Heading{visible:prefs.page!==6;text:prefs.page===8?Project.name:ui.t("本地会话","Local session")}
                Txt{visible:prefs.page===7;width:scroll.width;wrapMode:Text.Wrap;text:ui.o.store;elide:Text.ElideNone}
                Heading {visible:prefs.page===7;text:ui.t("导出","Export")}
                Option {visible:prefs.page===7;field:"tagDirs";desc:ui.t("导出时按标签创建子文件夹，每个标签各存一份。","Export one copy per tag in separate folders.")}
                Heading {visible:prefs.page===7;text:ui.t("机身校时","Camera time offsets")}
                Heading {visible:prefs.page===6;text:ui.t("外部编辑软件","External editor")}
                Txt {visible:prefs.page===6;text:ui.o.editor||ui.t("请选择编辑软件","Choose an editor");width:scroll.width;wrapMode:Text.Wrap}
                Btn {visible:prefs.page===6;solid:true;label:ui.t("选择编辑软件…","Choose editor…");onHit:Studio.chooseEditor()}
                Btn {visible:prefs.page===6;enabled:!!ui.cur.mediaId;label:ui.t("编辑当前照片副本","Edit a copy");onHit:Studio.editCopy()}
                Txt {visible:prefs.page===7;width:scroll.width;wrapMode:Text.Wrap;color:ui.muted;font.pixelSize:12;text:ui.t("机身偏移用于双机位校时：只影响排序和分组，不修改原片；重置后清除全部机身的校时记录。","Camera offsets align two bodies for sorting/grouping only; originals are untouched. Resetting clears every saved offset.")}
                Btn {
                    visible:prefs.page===7;enabled:Object.keys(ui.o.offsets).length>0
                    readonly property bool armed:prefs.confirmAction==="offsets"
                    label:armed?ui.t("确认清除全部偏移","Clear all offsets?"):ui.t("重置所有机身偏移","Reset camera offsets")
                    tone:armed?ui.danger:ui.blue
                    onHit:if(armed){prefs.confirmAction="";ui.opt("offsets",{})}else prefs.confirmAction="offsets"
                }
                Repeater {model:prefs.page===7?Object.keys(ui.o.offsets):[];Btn{required property string modelData;label:modelData+"   "+ui.o.offsets[modelData].toFixed(3)+" s  ×";onHit:{let a=Object.assign({},ui.o.offsets);delete a[modelData];ui.opt("offsets",a)}}}
                Txt {visible:prefs.page===8;width:scroll.width;text:ui.t("版本 ","Version ")+(ui.o.version||"2.1.0");color:ui.muted}
                Txt {visible:prefs.page===8;width:scroll.width;text:ui.t("开发人员　","Developer  ")+Project.developer}
                Txt {visible:prefs.page===8;width:scroll.width;wrapMode:Text.Wrap;text:ui.t(Project.description,Project.descriptionEn)}
                Btn {visible:prefs.page===8;label:ui.t("项目主页　","Project  ")+Project.homepage;tone:ui.blue;onHit:Qt.openUrlExternally(Project.homepage)}
                Btn {visible:prefs.page===8;label:ui.t("反馈问题（GitHub Issues）","Report an issue (GitHub)");onHit:Qt.openUrlExternally(Project.issues)}
                Txt {visible:prefs.page===8;width:scroll.width;height:9}
                Txt {visible:prefs.page===8;width:scroll.width;text:ui.t("可选组件检查","Optional components");font.bold:true;color:ui.muted;font.pixelSize:12}
                Txt {visible:prefs.page===8;width:scroll.width;wrapMode:Text.Wrap;color:ui.muted;font.pixelSize:12;text:(ui.o.deps&&ui.o.deps.length)?ui.t("以下组件未安装，相关功能已降级：","Some components are missing; related features are limited:"):ui.t("所有可选组件均已就绪。","All optional components are available.")}
                Repeater {
                    model:prefs.page===8?(ui.o.deps||[]):[]
                    Column {
                        required property var modelData
                        width:scroll.width;spacing:2
                        Txt {text:modelData.name+"  ·  "+(modelData.impact||modelData.desc||"");width:parent.width}
                        Txt {text:modelData.install;color:ui.blue;font.pixelSize:12;width:parent.width}
                    }
                }

            }
            Heading {
                visible: !!text
                text: ({1:ui.t("分组与预览","Groups and previews"),
                        4:ui.t("看图备用键","Viewer shortcuts"),
                        7:ui.t("分类目录与操作","Category folders"),
                        8:ui.t("配置与重置","Reset options")})[prefs.page] || ""
            }
            Loader {
                active: prefs.extraSection >= 0 && (prefs.extrasReady || prefs.page !== 0)
                visible: active
                width: scroll.width
                sourceComponent: Component {
                    SettingsView {
                        objectName:"integratedSettings"
                        embedded:true
                        viewerKeys:ui.o.viewerKeys
                        bridge:settingsBridge
                        currentIndex:Math.max(0,prefs.extraSection)
                        onCurrentIndexChanged:settingsBridge.cancelCapture()
                        Component.onDestruction:settingsBridge.cancelCapture()
                    }
                }
            }
        }
    }
    function hide(k){ui.opt("hidden",ui.o.hidden.includes(k)?ui.o.hidden.filter(t=>t!==k):ui.o.hidden.concat(k))}
}
