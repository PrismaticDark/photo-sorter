import QtQuick
import QtQuick.Controls
import "Words.js" as Words
import QtQuick.Window
import QtQuick.Effects
import glass
import review
ApplicationWindow {
    id: ui
    readonly property int pageMargin: 20
    title: (nav.name ? nav.name+"  ·  " : "") + t("图片筛选器","Photo Sorter")
    HdrWindow {}
    width: 1440; height: 900
    minimumWidth: 1000; minimumHeight: 640
    flags: Qt.Window | Qt.FramelessWindowHint | Qt.WindowMinMaxButtonsHint | Qt.WindowSystemMenuHint
    readonly property real factor: Math.min(1.12, Math.max(1, Math.min(width/1530,height/920)))
    readonly property var o: Studio.options
    readonly property var st: Studio.state
    readonly property var v: Studio.view
    readonly property var nav: Studio.nav
    readonly property bool viewing: v.mode!=="grid"
    readonly property bool settingsVisible: modal === "setup" || modal === "settings" ||
        (!modal && overlayLoader.item !== null && overlayLoader.item.kind === "settings")
    readonly property bool dark: (viewing && !settingsVisible) || (o.theme===0 ? o.systemDark : o.theme===2)
    readonly property color ink: dark ? "#f2f4f8" : "#182235"
    readonly property color muted: dark ? "#adb7c7" : "#596880"
    readonly property color accent: Tokens.theme.accent
    readonly property color rail: Qt.tint(panel,Qt.alpha(accent,dark ? .065 : .045))
    readonly property color subtle: Qt.tint(panel,Qt.alpha(ink,dark ? .046 : .032))
    readonly property color outline: Qt.tint(panel,Qt.alpha(ink,dark ? .13 : .095))
    readonly property color blue: dark ? Qt.tint(accent,"#66ffffff") : Qt.darker(accent,1.22)
    readonly property color solidBlue: Qt.darker(accent,1.30)
    readonly property color panel: Tokens.surface
    readonly property color tile: Tokens.shade(dark ? "#282b30" : "#f2f4f7",dark)
    readonly property color hover: Qt.tint(tile,Qt.alpha(ink,.07))
    readonly property color tint: Qt.tint(panel,Qt.alpha(accent,dark ? .28 : .13))
    readonly property color line: Qt.tint(panel,Qt.alpha(ink,.12))
    readonly property color success: dark ? "#54d5a0" : "#087751"
    readonly property color danger: dark ? "#ff8b88" : "#c33740"
    readonly property var cur: { st.revision; return Studio.photo(viewing ? v.mid : st.focus) }
    property string modal: ""
    property string afterOverlay: ""
    property bool dependencyNoticePending: true
    function showDependencyNotice() {
        if (!dependencyNoticePending || modal) return
        dependencyNoticePending = false
        if (o.deps && o.deps.length)
            ui.toast(t("缺少可选组件：","Missing optional components: ")+o.deps.map(d=>d.name+"（"+(d.impact||d.desc)+"）→ "+d.install).join("；"),9000)
    }
    property string dialogKind: ""
    property var pendingDialog: null
    property int page: 0
    property bool categoryReview:false
    property bool playing: false
    property bool forced: false
    property bool peaking: false
    property var draft:null
    readonly property bool gpu:o.gpu && GraphicsInfo.api!==GraphicsInfo.Software && GraphicsInfo.api!==GraphicsInfo.Unknown
    onGpuChanged:Studio.setGpu(gpu)
    onDraftChanged:if(draft)Studio.edits(draft,false)
    property bool guides: false
    property bool showAF: false
    property bool linked: true
    property int previousView: Window.Windowed
    color: viewing ? "#0b0c0f" : Tokens.bg
    function t(a,b){return o.english ? b : a}
    function l(k){return Words.name(k,o.english)}
    function opt(k,val){Studio.option(k,val)}
    function toggle(k){opt(k,!o[k])}
    property var menuAnchor: null
    // Compile the overlay's QML in the background without constructing hidden
    // settings panels or binding them to the photo model.
    readonly property Component overlayTemplate: Qt.createComponent("Overlay.qml", Component.Asynchronous)
    function focusStage(){stage.forceActiveFocus()}
    function pop(k,anchor){
        menuAnchor=anchor ? anchor.mapToItem(stage,0,0,anchor.width,anchor.height) : null
        modal=k
    }
    function toast(text,ms){ notice.text=text; fade.interval=ms||3200; fade.restart() }
    function presentDialog(){
        let d=pendingDialog
        if(!d)return
        if(promptDialog.visible){dialogDelay.restart();return}
        pendingDialog=null
        dialogKind=d.kind
        promptDialog.title=d.title
        promptDialog.message=d.message
        promptDialog.confirmText=d.confirm||"确定"
        promptDialog.cancelText=d.cancel||"取消"
        promptDialog.showCancel=!!d.cancel
        promptDialog.danger=!!d.danger
        promptDialog.visible=true
    }
    readonly property bool canRestore: visibility === Window.Maximized || visibility === Window.FullScreen
    function maximize(){ if(canRestore)showNormal();else showMaximized() }
    readonly property var settingsPages: ["general","library","viewer","info","shortcuts","filters","editor","storage","about","performance"]
    function showGradedPhoto() {
        if (room.item && v.mode==="single") room.item.openDetail()
    }
    function settings(n,anchor){page=n; pop("settings",anchor)}
    function leaveOverlay(){pop(""); stage.forceActiveFocus()}
    // 快速指令由窗口执行，面板切换时原来的上下文可能已销毁。
    function runCommand(key){
        let i=key.indexOf(":")
        if(i<0){run(key);return}
        let field=key.slice(0,i),value=key.slice(i+1)
        if(field==="page"){settings(settingsPages.indexOf(value));return}
        leaveOverlay()
        if(field==="replace")Studio.replaceSlot(Number(value))
        else if(field==="external")Studio.editCopy()
        else if(field==="peaking"){peaking=!peaking;if(!viewing)Studio.show(0)}
        else if(field==="stars"){Studio.leave();Studio.filter(field,Number(value))}
        else if(field==="file")Studio.goFile(Number(value))
        else if(field==="look"){Studio.setLook(value);showGradedPhoto()}
        else if(field==="opt")toggle(value)
        else{Studio.leave();Studio.filter(field,value)}
    }
    function run(k){
        afterOverlay = ""
        if (k === "full") {
            if (visibility === Window.FullScreen) visibility = previousView
            else { previousView = visibility; showFullScreen() }
            return
        }
        if (modal === "setup") return
        if (k === "setup") { playing = false; pop("setup"); return }
        if(promptDialog.visible){ if(k==="back")promptDialog.cancel(); return }
        if(exitCheck.visible){ if(k==="back")exitCheck.cancel(); return }
        if(modal==="edit" && (k==="back"||k==="palette") && overlayLoader.item){
            overlayLoader.item.requestClose(k==="palette"?k:"")
            return
        }
        let openMenu = viewing ? (room.item || null) : (library.item || null)
        if(openMenu && openMenu.menuOpen){
            openMenu.closeMenu()
            if(k==="back")return
        }
        if(modal==="review"){
            if(k==="prev"||k==="next")review.stepPreview(k==="next"?1:-1)
            if(k==="back"){
                if(review.previewOpen)review.closePreview()
                else if(processBridge.waitingDecision)processBridge.cancel()
                else if(!processBridge.processing && processBridge.confirmStep>0 && processBridge.stage==="idle")processBridge.confirmTo(processBridge.confirmStep-1)
                else review.close()
            }
            return
        }
        if(k==="back"){
            if(modal){leaveOverlay();return}
            if(library.item && library.item.searching){stage.forceActiveFocus();return}
            if(playing){playing=false;return}
            if(viewing && room.item && room.item.returnToRing())return
            if(viewing){if(v.mode==="pk")toast(t("淘汰赛已暂停，继续请按 ","Paused · Resume with ")+o.keys.resume);Studio.leave();return}
            if(st.expandedStack){Studio.expandStack(0,false);return}
            if(st.selected || st.hiddenSelected)Studio.select(0,0)
            else if(st.filters.search)Studio.filter("search","")
            return
        }
        leaveOverlay()
        if(k.startsWith("grid:")){if(!viewing)library.item.move(k.slice(5));return}
        if(!nav.root && !["folder","file","palette","settings","shortcuts","full","tab"].includes(k)){
            toast(t("请先打开照片或文件夹","Open a photo or folder first"));return
        }
        if(App.mediaModel.loading && !["folder","file","tab","settings","full"].includes(k))return
        // 菜单退场动画期间不能直接进入原生文件对话框：旧面板会在
        // 嵌套事件循环里被销毁，导致 Qt fatal。等 Overlay 真正销毁后再执行。
        if(["raw","folder","file"].includes(k) && overlayLoader.active && overlayLoader.item){
            afterOverlay=k
            return
        }
        if(k.startsWith("star")){Studio.rate("stars",Number(k.slice(4)));return}
        switch(k){
        case "folder":Studio.choose(false);break
        case "file":Studio.choose(true);break
        case "refresh":Studio.refresh();break
        case "tab":Studio.nextTab();break
        case "settings":settings(0);break
        case "shortcuts":settings(4);break
        case "categories":case "review":
            categoryReview=k==="categories"
            Studio.reviewScope(categoryReview)
            processBridge.setReviewVisible(true);pop("review");break
        case "pending":Studio.rate("pending",0);break
        case "search":if(viewing)Studio.leave();library.item.search();break
        case "prev":case "next":Studio.step(k==="next"?1:-1);break
        case "after":case "before":Studio.groupStep(k==="after"?1:-1);break
        case "pick":case "reject":case "clear":Studio.rate(k,0);break
        case "all":Studio.select(0,viewing?4:3);if(viewing)Studio.leave();break
        case "undo":case "redo":Studio.undo(k==="redo");break
        case "compare":playing=false;if(v.mode==="compare")Studio.show(v.mid);else Studio.compare();break
        case "resume":
            if(!st.paused){toast(t("没有已暂停的淘汰赛","No paused tournament"));break}
            Studio.select(0,0);Studio.compare();break
        case "first":case "second":
            if(!o.rounds){toast(t("请在图库设置中开启两轮选片","Enable two-pass culling in Library settings"));break}
            if(viewing)Studio.leave()
            if(o.rounds){
                let key=k==="first"?"new":"pending"
                if(st.filters.status!==key)Studio.filter("status",key)
                Studio.startPass()
                playing=viewing && k==="first"
            }
            break
        case "enter":case "space":
            if(v.mode==="pk")Studio.confirmWinner()
            else if(!viewing)Studio.show(0)
            else if(room.item)room.item.space(k==="space")
            break
        case "play":if(v.mode==="pk"||v.mode==="compare")break;if(!viewing)Studio.show(0);playing=viewing&&!playing;break
        case "zoom":if(!viewing)Studio.show(0);if(room.item)room.item.zoom();break
        case "grid":Studio.leave();break
        case "filterSelection": Studio.leave();pop("selection");break
        case "info":
            if(room.item && room.item.ringMode){ room.item.openDetail(); opt("info",true) }
            else toggle("info")
            break
        case "sidebar":toggle("sidebar");break
        case "film":
            if(room.item && room.item.ringMode && !room.item.stripVisible){ room.item.openDetail(); opt("strip",true) }
            else toggle("strip")
            break
        case "af":if(!viewing)Studio.show(0);if(viewing)showAF=!showAF;break
        case "copy":Studio.copyEdits();break
        case "rotate":Studio.rotate();break
        case "raw":Studio.findRaw();break
        case "align":if(Studio.alignment().target)pop("align");else Studio.align();break
        case "edit":case "filters":
            if(cur.kind==="video"){toast(t("视频不支持照片调整","Photo editing is unavailable for videos"));break}
            if(!viewing || v.mode!=="single")Studio.show(viewing?v.mid:0)
            if(viewing)pop(k);else toast(t("请先打开一张照片","Open a photo first"))
            break
        default:pop(k)
        }
    }
    onModalChanged: {
        Studio.overlay(modal)
        if (!modal) showDependencyNotice()
        if (modal !== "edit") draft = null
        if (modal === "setup") {
            overlayLoader.active = false
        } else if (!modal || modal === "review") {
            if (overlayLoader.item) overlayLoader.item.dismiss()
        } else {
            // Freeze the old panel's identity through its exit. A new command always
            // gets fresh content, even when it interrupts the previous animation.
            overlayLoader.active = false
            overlayLoader.setSource("Overlay.qml", {kind: modal, anchor: menuAnchor})
            overlayLoader.active = true
        }
    }
    onViewingChanged: {playing=false;stage.forceActiveFocus();App.activeScreen=viewing?"viewer":"canvas"}
    Connections {
        target: Studio
        function onCommand(k){ui.run(k)}
        function onNotice(message){ui.toast(message)}
        function onDialog(kind,title,message,confirm,cancel,danger){
            ui.pendingDialog={kind:kind,title:title,message:message,confirm:confirm,cancel:cancel,danger:danger}
            if(promptDialog.visible)dialogDelay.restart()
            else ui.presentDialog()
        }
    }
    Timer{id:dialogDelay;interval:260;onTriggered:ui.presentDialog()}
    Timer {running: ui.playing && !ui.modal && !promptDialog.visible && ui.active; interval: ui.o.seconds*1000; repeat:true; onTriggered: {if(ui.v.index+1>=ui.st.visible)ui.playing=false;else Studio.step(1)}}
    Item {
        id: stage
        width: ui.width/ui.factor; height: ui.height/ui.factor
        scale: ui.factor; transformOrigin: Item.TopLeft
        Item {
            id: body
            anchors.fill: parent
            enabled: !ui.modal && !promptDialog.visible && !exitCheck.visible
            Loader {id: library; anchors.fill: parent; source:"Library.qml"; visible: !ui.viewing}
            Loader {id: room; anchors.fill: parent; source:"Darkroom.qml"; active: ui.viewing}
            TitleBar {}
        }
        Loader {
            id: overlayLoader
            anchors.fill: parent
            active: false
            focus: active && !!ui.modal && ui.modal !== "review"
            enabled: active && !!ui.modal && ui.modal !== "review"
        }
        Connections {
            target: overlayLoader.item
            function onDismissed() {
                overlayLoader.active = false
                const next = ui.afterOverlay
                if (next) {
                    ui.afterOverlay = ""
                    Qt.callLater(function() { ui.run(next) })
                }
            }
        }
        Loader {
            anchors.fill: parent
            active: ui.modal === "setup"
            source: "SetupGuide.qml"
            focus: active
            onLoaded: item.forceActiveFocus()
            onStatusChanged: if (status === Loader.Error) ui.leaveOverlay()
        }
        Rectangle {
            Reveal { id: noticeIn; shown: fade.running; enter: 285 }
            z:100;visible:fade.running || noticeIn.value > 0;anchors.horizontalCenter:parent.horizontalCenter;y:parent.height-128
            opacity: noticeIn.phase(0, .76)
            scale: .92 + .08 * noticeIn.value
            transform: Translate { y: 21 * (1 - noticeIn.value) }
            color:"#ed212126";radius:13;width:notice.width+36;height:notice.height+20
            Txt {id:notice;anchors.centerIn:parent;width:Math.min(implicitWidth,stage.width-80);wrapMode:Text.Wrap;color:"white"}
            Timer{id:fade;interval:3200}
        }
        DropArea {
            id:fileDrop
            anchors.fill:parent;enabled:!ui.modal&&!promptDialog.visible&&!exitCheck.visible
            onEntered:d=>{d.accepted=d.hasUrls}
            onDropped:d=>{if(d.hasUrls)Studio.openDropped(Array.from(d.urls,f=>String(f)))}
            Rectangle {
                visible:fileDrop.containsDrag;anchors.fill:parent;anchors.margins:8
                color:Qt.alpha(ui.panel,0.94);border.width:2;border.color:ui.blue;radius:12
                Txt {anchors.centerIn:parent;text:ui.t("松开以打开照片或文件夹","Drop to open photos or folders");font.pixelSize:22;font.bold:true}
            }
        }
    }
    ReviewDialog {
        id:review;deletionOnly:!ui.categoryReview;bridge:processBridge
        enabled:ui.modal==="review"
        onClosed:{
            processBridge.setReviewVisible(false)
            if(ui.categoryReview)Studio.reviewScope(false)
            ui.categoryReview=false
            ui.leaveOverlay()
            if(["done","cancelled","failed"].includes(processBridge.stage))Studio.refresh()
        }
    }
    Rectangle {
        anchors.fill: parent
        visible: ui.visibility === Window.Windowed
        color: "transparent"
        border.color: Qt.alpha(ui.ink, ui.active ? .14 : .08)
    }
    Repeater {
        model:[Qt.LeftEdge,Qt.RightEdge,Qt.TopEdge,Qt.BottomEdge,Qt.LeftEdge|Qt.TopEdge,Qt.RightEdge|Qt.TopEdge,Qt.LeftEdge|Qt.BottomEdge,Qt.RightEdge|Qt.BottomEdge]
        MouseArea {
            required property int modelData
            property bool horizontal: !!(modelData&(Qt.LeftEdge|Qt.RightEdge))
            property bool vertical: !!(modelData&(Qt.TopEdge|Qt.BottomEdge))
            enabled:ui.visibility===Window.Windowed
            width:horizontal?6:parent.width;height:vertical?6:parent.height
            x:modelData&Qt.RightEdge?parent.width-width:0;y:modelData&Qt.BottomEdge?parent.height-height:0
            cursorShape: !horizontal ? Qt.SizeVerCursor : !vertical ? Qt.SizeHorCursor
                         : modelData === (Qt.LeftEdge | Qt.TopEdge) || modelData === (Qt.RightEdge | Qt.BottomEdge)
                           ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor
            onPressed:ui.startSystemResize(modelData)
        }
    }
    GlassDialog {
        id:exitCheck;title:"正在处理文件";message:"将取消当前处理，确定退出吗？";confirmText:"退出";cancelText:"继续处理";danger:true
        onConfirmed:{processBridge.cancel();ui.forced=true;ui.close()}
    }
    GlassDialog {
        id:promptDialog
        backdrop:stage
        onConfirmed:Studio.dialogConfirm(ui.dialogKind)
        onCancelled:Studio.dialogCancel(ui.dialogKind)
    }
    onClosing: close=>{
        if(processBridge.processing&&!forced){close.accepted=false;exitCheck.visible=true;return}
        if(visibility===Window.Windowed)App.setWindowGeometry(x,y,width,height)
        App.saveConfig()
    }
    Component.onCompleted:{
        Studio.setGpu(gpu)
        Tokens.themeName=Qt.binding(() => settingsBridge.theme)
        Tokens.glassClarity=Qt.binding(() => settingsBridge.glassClarity)
        Tokens.lightTone=Qt.binding(() => settingsBridge.lightTone)
        Tokens.darkTone=Qt.binding(() => settingsBridge.darkTone)
        Tokens.appearanceMode=Qt.binding(() => ui.dark ? "dark" : "light")
        App.showStartupWindow(ui)
        Qt.callLater(showDependencyNotice)
    }
}
