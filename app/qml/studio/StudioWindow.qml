import QtQuick
import QtQuick.Controls
import "Words.js" as Words
import QtQuick.Window
import QtQuick.Effects
import glass
import settings
import review
ApplicationWindow {
    id: ui
    title: "图片筛选器"
    HdrWindow {}
    visible: true
    width: 1340; height: 850
    minimumWidth: 1000; minimumHeight: 640
    flags: Qt.Window | Qt.FramelessWindowHint | Qt.WindowMinMaxButtonsHint | Qt.WindowSystemMenuHint
    readonly property real factor: Math.min(1.12, Math.max(1, Math.min(width/1530,height/920)))
    readonly property var o: Studio.options
    readonly property var st: Studio.state
    readonly property var v: Studio.view
    readonly property var nav: Studio.nav
    readonly property bool viewing: v.mode!=="grid"
    readonly property bool dark: viewing || (o.theme===0 ? o.systemDark : o.theme===2)
    readonly property color ink: dark ? "#f3f3f7" : "#17171d"
    readonly property color muted: dark ? "#b4b9c6" : "#535e72"
    readonly property color blue: dark ? "#74b5ff" : "#075bcf"
    readonly property color solidBlue: dark ? "#1562ce" : "#075bcf"
    readonly property color panel: dark ? "#191c24" : "#fcfdff"
    readonly property color tile: dark ? "#292e39" : "#e9eef6"
    readonly property color hover: dark ? "#38383f" : "#dedfe6"
    readonly property color tint: dark ? "#153555" : "#dfedff"
    readonly property color line: dark ? "#33333a" : "#dedee5"
    readonly property var cur: { st.revision; return Studio.photo(viewing ? v.mid : st.focus) }
    property string modal: ""
    property string dialogKind: ""
    property var pendingDialog: null
    property int page: 0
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
    color: viewing ? "#070709" : dark ? "#101014" : "#eef2f8"
    function t(a,b){return o.english ? b : a}
    function l(k){return Words.name(k,o.english)}
    function opt(k,val){Studio.option(k,val)}
    function toggle(k){opt(k,!o[k])}
    function pop(k){modal=k}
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
    function maximize(){ if(visibility===Window.Maximized)showNormal();else showMaximized() }
    function settings(n){page=n; pop("settings")}
    function leaveOverlay(){pop(""); stage.forceActiveFocus()}
    // 快速指令统一由窗口上下文执行：指令面板会随 leaveOverlay() 被销毁，
    // 不能在面板自己的函数里先关闭再继续执行，否则后续调用全部失效。
    function runCommand(key){
        let i=key.indexOf(":")
        if(i<0){run(key);return}
        let field=key.slice(0,i),value=key.slice(i+1)
        if(field==="page"){settings(["general","library","viewer","info","shortcuts","filters","editor","storage","about"].indexOf(value));return}
        leaveOverlay()
        if(field==="replace")Studio.replaceSlot(Number(value))
        else if(field==="external")Studio.editCopy()
        else if(field==="peaking"){peaking=!peaking;if(!viewing)Studio.show(0)}
        else if(field==="stars"){Studio.leave();Studio.filter(field,Number(value))}
        else if(field==="file")Studio.goFile(Number(value))
        else if(field==="look")Studio.setLook(value)
        else if(field==="opt")toggle(value)
        else{Studio.leave();Studio.filter(field,value)}
    }
    function run(k){
        if(promptDialog.visible){ if(k==="back")promptDialog.cancel(); return }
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
        if(modal==="advanced"){if(k==="back")advanced.close();return}
        if(k==="back"){
            if(modal){leaveOverlay();return}
            if(library.item && library.item.searching){stage.forceActiveFocus();return}
            if(playing){playing=false;return}
            if(viewing){if(v.mode==="pk")toast(t("已暂停淘汰赛，按 C 继续","Paused · C to resume"));Studio.leave();return}
            if(st.selected)Studio.select(0,0)
            else if(nav.crumbs.length>1)Studio.navigate(nav.crumbs[nav.crumbs.length-2].path)
            return
        }
        leaveOverlay()
        if(k.startsWith("star")){Studio.rate("stars",Number(k.slice(4)));return}
        switch(k){
        case "folder":Studio.choose(false);break
        case "file":Studio.choose(true);break
        case "refresh":Studio.refresh();break
        case "tab":Studio.nextTab();break
        case "settings":settings(0);break
        case "shortcuts":settings(4);break
        case "advanced":pop(k);advanced.open("performance");break
        case "review":processBridge.setReviewVisible(true);processBridge.refresh();pop(k);break
        case "search":if(viewing)Studio.leave();library.item.search();break
        case "prev":case "next":Studio.step(k==="next"?1:-1);break
        case "after":case "before":Studio.groupStep(k==="after"?1:-1);break
        case "pick":case "reject":case "clear":Studio.rate(k,0);break
        case "all":Studio.select(0,viewing?4:3);break
        case "undo":case "redo":Studio.undo(k==="redo");break
        case "compare":playing=false;if(v.mode==="compare")Studio.show(v.mid);else Studio.compare();break
        case "resume":Studio.select(0,0);Studio.compare();break
        case "first":case "second":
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
            else if(room.item)room.item.space()
            break
        case "play":if(v.mode==="pk"||v.mode==="compare")break;if(!viewing)Studio.show(0);playing=viewing&&!playing;break
        case "zoom":if(!viewing)Studio.show(0);if(room.item)room.item.zoom();break
        case "grid":Studio.leave();break
        case "filterSelection": Studio.leave();pop("selection");break
        case "info":toggle("info");break
        case "sidebar":toggle("sidebar");break
        case "film":toggle("strip");break
        case "af":if(!viewing)Studio.show(0);if(viewing)showAF=!showAF;break
        case "full":if(visibility===Window.FullScreen)visibility=previousView;else{previousView=visibility;showFullScreen()}break
        case "copy":Studio.copyEdits();break
        case "rotate":Studio.rotate();break
        case "raw":Studio.findRaw();break
        case "align":if(Studio.alignment().target)pop("align");else Studio.align();break
        case "edit":case "filters":if(!viewing || v.mode!=="single")Studio.show(viewing?v.mid:0);if(viewing)pop(k);else toast(t("请先打开一张照片","Open a photo first"));break
        default:pop(k)
        }
    }
    onModalChanged: Studio.overlay(modal)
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
    Timer {running: ui.playing && !ui.modal; interval: ui.o.seconds*1000; repeat:true; onTriggered: {if(ui.v.index+1>=ui.st.visible)ui.playing=false;else Studio.step(1)}}
    Item {
        id: stage
        width: ui.width/ui.factor; height: ui.height/ui.factor
        scale: ui.factor; transformOrigin: Item.TopLeft
        Item {
            id: body
            anchors.fill: parent
            enabled: !ui.modal
            Loader {id: library; anchors.fill: parent; source:"Library.qml"; visible: !ui.viewing}
            Loader {id: room; anchors.fill: parent; source:"Darkroom.qml"; active: ui.viewing}
            Item {
                width: parent.width; height: 33
                MouseArea {
                    anchors.fill: parent
                    onPressed: ui.startSystemMove()
                    onDoubleClicked: ui.maximize()
                }
                Txt { x:13; height:parent.height; text:"S";font.pixelSize:17;font.bold:true;color:ui.blue
                    Rectangle {width:3;height:3;radius:2;color:"#65cb75";x:8;y:11} }
                Txt {x:31;height:parent.height;text:"图片筛选器";color:ui.muted;font.pixelSize:12}
                ListView {
                    x:110;width:parent.width-275;height:32;clip:true;orientation:ListView.Horizontal;spacing:3
                    visible:count>1&&!ui.viewing;model:ui.nav.tabs
                    delegate: Rectangle {
                        required property var modelData
                        height:27;y:3;width:144;radius:7;color:modelData.root===ui.nav.root?ui.panel:"transparent"
                        Txt {x:10;height:27;width:103;text:modelData.name}
                        MouseArea {anchors.fill: parent;onClicked:Studio.open(modelData.root)}
                        Btn {anchors.right:parent.right;icon:"dismiss";height:27;glyph:12;onHit:Studio.closeTab(modelData.root)}
                    }
                }
                Row {
                    anchors.right:parent.right
                    Btn {label:"−";width:46;height:32;onHit:ui.showMinimized()}
                    Btn {label:ui.visibility===Window.Maximized?"❐":"□";width:46;height:32;onHit:ui.maximize()}
                    Btn {icon:"dismiss";glyph:13;width:46;height:32;onHit:ui.close()}
                }
            }
        }
        Loader {anchors.fill:parent;active:!!ui.modal&&!["review","advanced"].includes(ui.modal);source:"Overlay.qml"}
        Rectangle {
            z:100;visible:fade.running;anchors.horizontalCenter:parent.horizontalCenter;y:parent.height-128
            color:"#ed212126";radius:13;width:notice.width+36;height:notice.height+20
            Txt {id:notice;anchors.centerIn:parent;width:Math.min(implicitWidth,stage.width-80);wrapMode:Text.Wrap;color:"white"}
            Timer{id:fade;interval:3200}
        }
        DropArea {
            anchors.fill:parent;enabled:!ui.modal
            onDropped: d=>{if(d.hasUrls)for(let f of d.urls)Studio.open(String(f))}
        }
    }
    SettingsDialog {id:advanced;onClosed:ui.leaveOverlay()}
    ReviewDialog {
        id:review;bridge:processBridge;visible:ui.modal==="review";enabled:visible
        onClosed:{
            processBridge.setReviewVisible(false)
            ui.leaveOverlay()
            if(["done","cancelled","failed"].includes(processBridge.stage))Studio.refresh()
        }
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
            cursorShape:horizontal?(vertical?Qt.SizeFDiagCursor:Qt.SizeHorCursor):Qt.SizeVerCursor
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
        Tokens.appearanceMode=Qt.binding(() => ui.dark ? "dark" : "light")
        let g=App.windowGeometry()
        if(g && g.width>0){x=g.x;y=g.y;width=g.width;height=g.height}
        if(o.deps && o.deps.length)
            ui.toast(t("缺少可选组件：","Missing optional components: ")+o.deps.map(d=>d.name+"（"+(d.impact||d.desc)+"）→ "+d.install).join("；"),9000)
    }
}
