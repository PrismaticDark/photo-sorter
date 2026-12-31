import QtQuick
import QtQuick.Controls
import glass

Item {
    id: lib
    readonly property int tileInset: 4
    readonly property bool searching: query.activeFocus
    readonly property bool menuOpen: libMenu.opened || stackPopup.visible
    readonly property bool filtered: Object.keys(ui.st.filters).length>0
    readonly property bool busy: App.mediaModel.loading || App.scanBusy
    readonly property int totalCount: ui.st.stats.total || 0
    readonly property int matchedCount: ui.st.visible
    readonly property int stackCount: ui.st.stacks
    readonly property bool ready: !!ui.nav.root && !App.mediaModel.loading
    readonly property bool browsing: !!ui.nav.root && !ui.viewing
    readonly property string location: ui.nav.root || ""
    onLocationChanged: if (arrival.ready && location && !ui.viewing) arrival.replay()
    Reveal { id: arrival; shown: lib.browsing; enter: 410 }
    Reveal { id: sidebar; shown: ui.o.sidebar && !!ui.nav.root; enter: 320 }
    Reveal { id: start; shown: !ui.nav.root; enter: 430 }
    function openPhoto(mid) {
        const members=Studio.stackMembers(mid)
        const mode=settingsBridge.classification.opening
        if (members.length<2 || members.includes(ui.st.expandedStack) || mode==="viewer") Studio.show(mid)
        else if(mode==="floating"){stackPopup.members=members;stackPopup.open()}
        else Studio.expandStack(mid,mode==="workspace")
    }
    Popup {
        id:stackPopup
        objectName:"stackPopup"
        property var members:[]
        anchors.centerIn:parent
        width:Math.min(720,lib.width-80);height:Math.min(480,lib.height-100)
        modal:true;focus:true
        onAboutToShow:Studio.overlay("stackPopup")
        onClosed:Studio.overlay(ui.modal)
        enter: Transition {
            NumberAnimation { property:"opacity"; from:0; to:1; duration:135 }
            NumberAnimation { property:"scale"; from:.87; to:1; duration:290; easing.type:Easing.OutBack; easing.overshoot:1.05 }
        }
        exit: Transition {
            NumberAnimation { property:"opacity"; to:0; duration:125 }
            NumberAnimation { property:"scale"; to:.94; duration:125; easing.type:Easing.InCubic }
        }
        background:Rectangle {color:ui.panel;radius:14;border.color:ui.line}
        contentItem:GridView {
            clip:true;model:stackPopup.members;cellWidth:Math.floor(width/4);cellHeight:132
            delegate:Item {
                required property int modelData
                width:GridView.view.cellWidth;height:132
                Thumb {anchors.fill:parent;anchors.margins:5;mid:parent.modelData}
                MouseArea {anchors.fill:parent;onClicked:{stackPopup.close();Studio.show(parent.modelData)}}
            }
        }
    }
    function closeMenu(){libMenu.close();stackPopup.close()}
    function search(){query.forceActiveFocus();query.selectAll()}
    function chips(){
        let list=[], f=ui.st.filters
        for(let k of Object.keys(f)){
            if(k==="search"){list.push({k:k,v:"",text:ui.t("搜索 · ","Search · ")+f[k]});continue}
            for(let v of k==="status"?[f[k]]:Array.from(f[k]))
                list.push({k:k,v:v,text:k==="status"?ui.l(v):k==="tags"?(ui.o.tags[v]||{}).name:k==="stars"?v+"★":ui.l(k)+" · "+v})
        }
        return list
    }
    function move(key){
        let extend=key.startsWith("Shift+")
        if(extend)key=key.slice(6)
        let i=Math.max(0,grid.model.indexOf(ui.st.focus))
        let page=grid.cols*Math.max(1,Math.floor((grid.height-grid.dockSpace)/grid.cellHeight))
        let targets={Left:i-1,Right:i+1,Up:i-grid.cols,Down:i+grid.cols,
                     Home:0,End:grid.count-1,PgUp:i-page,PgDown:i+page}
        if(targets[key]!==undefined)Studio.moveGrid(targets[key],extend)
    }

    Rectangle {
        width: parent.width; height: parent.height * 0.55
        opacity: ui.dark ? 0.08 : 0.45
        gradient: Gradient {
            GradientStop { position: 0; color: "white" }
            GradientStop { position: 1; color: "transparent" }
        }
    }
    StartPage {
        anchors.fill:parent; anchors.topMargin:36; visible:!ui.nav.root
        opacity: start.phase(0, .7)
        transform: Translate { y: 36 * (1 - start.value) }
    }
    Side {
        id:side;y:36;width:lib.width<1130?212:234;height:parent.height-y
        visible: !!ui.nav.root && (sidebar.shown || sidebar.value > 0)
        enabled: sidebar.shown
        z: 1
        x: -width * (1 - sidebar.value)
        opacity: sidebar.phase(0, .78)
    }
    Item {
        id:work;visible:!!ui.nav.root
        x:sidebar.shown?side.width:0;y:36;width:parent.width-x;height:parent.height-y
        // Reflow the grid only once, then move it as a unit.
        transform: Translate { x: (sidebar.shown ? sidebar.value - 1 : sidebar.value) * side.width * .24 }
        Rectangle {
            id:head;width:parent.width;height:60;color:ui.panel
            opacity: arrival.phase(0, .75)
            transform: Translate { y: -18 * (1 - arrival.value) }
            Btn {x:ui.pageMargin;y:14;icon:"panel";tone:ui.muted;tip:ui.l("sidebar")+"   "+ui.o.keys.sidebar;onHit:ui.toggle("sidebar")}
            Btn {
                id:up;x:ui.pageMargin+34;y:14;icon:"arrowup";glyph:16;visible:ui.nav.crumbs.length>1
                tip:ui.t("上一级文件夹","Parent folder")
                onHit:Studio.navigate(ui.nav.crumbs[ui.nav.crumbs.length-2].path)
            }
            Column {
                x:ui.pageMargin+(up.visible?75:42);anchors.verticalCenter:parent.verticalCenter;width:Math.max(1,tools.x-x-12);spacing:1
                Flickable {
                    id:pathBar
                    width:parent.width;height:23;clip:true;contentWidth:trail.width
                    boundsBehavior:Flickable.StopAtBounds
                    function end(){contentX=Math.max(0,contentWidth-width)}
                    onWidthChanged:end()
                    onContentWidthChanged:end()
                    Row {
                        id:trail;spacing:6
                        Repeater {
                            model:ui.nav.crumbs
                            Txt {
                                required property var modelData
                                required property int index
                                property bool last:index===ui.nav.crumbs.length-1
                                text:modelData.name+(last?"":"   ›")
                                width:Math.min(implicitWidth,pathBar.width);elide:Text.ElideMiddle
                                height:23;font.bold:last;font.pixelSize:last?16:13;color:hover.hovered&&!last?ui.blue:last?ui.ink:ui.muted
                                HoverHandler {id:hover;cursorShape:parent.last?Qt.ArrowCursor:Qt.PointingHandCursor}
                                ToolTip.text:modelData.path;ToolTip.visible:hover.hovered;ToolTip.delay:500
                                TapHandler {enabled:!parent.last;onTapped:{ui.focusStage();Studio.navigate(modelData.path)}}
                            }
                        }
                    }
                }
                Txt {
                    width:parent.width;height:17;color:ui.muted;font.pixelSize:11
                    text: App.mediaModel.loading ? ui.t("正在读取文件夹…","Loading folder…")
                        : App.scanBusy ? ui.t("正在扫描  ","Scanning  ")+App.scanProgress+"%"
                        : (lib.filtered?ui.t("匹配 ","Matched ")+lib.matchedCount+" / ":"")+lib.totalCount+ui.t(" 张"," photos")
                          +(ui.nav.folders.length?"   ·   "+ui.nav.folders.length+ui.t(" 个文件夹"," folders"):"")
                          +(lib.stackCount?"   ·   "+lib.stackCount+ui.t(" 组堆叠"," stacks"):"")
                          +(ui.o.flat?ui.t("   ·   包含子文件夹","   ·   With subfolders"):"")
                }
            }
            Row {
                id:tools;anchors.right:parent.right;anchors.rightMargin:ui.pageMargin;y:14;spacing:5
                Repeater {
                    model:settingsBridge.dockButtons
                    Btn {
                        required property string modelData
                        objectName:"dock_"+modelData
                        readonly property string action:({viewer:"enter",markDelete:"reject",selectAll:"all"})[modelData]||modelData
                        icon:({review:"checklist",viewer:"image",undo:"arrowleft",settings:"settings",markDelete:"dismiss",selectAll:"selectall"})[modelData]
                        tip:(settingsBridge.dockActions.find(a=>a.id===modelData)||{}).label||""
                        enabled:action==="undo"?ui.st.undo:action==="settings"||lib.ready
                        onHit:action==="settings" ? ui.settings(0,this) : ui.run(action)
                    }
                }
                Btn {visible:head.width>940;icon:"arrowright";enabled:ui.st.redo;tip:ui.l("redo")+"   "+ui.o.keys.redo;onHit:ui.run("redo")}
                Field {
                    id:query;objectName:"librarySearch"
                    width:Math.min(260,Math.floor(head.width*.21));height:32;search:true
                    placeholderText:ui.l("search");rightPadding:text?32:width>225?59:8
                    text:ui.st.filters.search||""
                    enabled:lib.ready
                    onTextEdited:Studio.filter("search",text)
                    onAccepted:ui.focusStage()
                    Txt {visible:!query.text && query.width>225;anchors.right:parent.right;anchors.rightMargin:12;height:32;color:ui.muted;text:ui.o.keys.search;font.pixelSize:11}
                    Btn {
                        objectName:"clearSearch";visible:!!query.text;anchors.right:parent.right
                        glyph:15;icon:"dismisscircle";tip:ui.t("清除搜索","Clear search")
                        onHit:{Studio.filter("search","");query.forceActiveFocus()}
                    }
                }
                Btn {icon:"pin";tip:ui.l("presets");onHit:ui.pop("presets",this)}

                Rectangle {width:1;height:20;y:6;color:ui.line}
                Btn {icon:"arrowupload";label:ui.l("export");solid:true;glyph:16;enabled:lib.ready&&!!ui.st.focus;tip:ui.l("export")+"   "+ui.o.keys.export;onHit:ui.pop("export",this)}
                Btn {icon:"more";tip:ui.t("更多操作","More actions");onHit:ui.pop("more",this)}
            }
            Rectangle {y:parent.height-1;width:parent.width;height:1;color:ui.line}
            Rectangle {visible:App.scanBusy;y:parent.height-2;width:parent.width*App.scanProgress/100;height:2;color:ui.blue}
        }
        Item {
            id:chipsBar;y:head.height;width:parent.width;height:lib.filtered?44:0;visible:lib.filtered
            Flickable {
                x:ui.pageMargin;y:9;height:34;width:Math.max(1,chipActions.x-x-6);clip:true;contentWidth:chips.width
                boundsBehavior:Flickable.StopAtBounds
                ScrollBar.horizontal:ScrollBar {height:5}
                Row {
                    id:chips;spacing:6
                    Repeater {
                        model:lib.filtered?lib.chips():[]
                        Btn {
                            required property var modelData
                            label:modelData.text+"    ×";tip:modelData.text;px:12;height:26;active:true
                            width:Math.min(240,implicitLabelWidth)
                            border.color:Qt.alpha(ui.blue,.24)
                            objectName:"filterChip";onHit:Studio.removeFilter(modelData.k,modelData.v)
                        }
                    }
                }
            }
            Row {
                id:chipActions;anchors.right:parent.right;anchors.rightMargin:ui.pageMargin;y:7
                Btn {icon:"add";glyph:13;label:ui.l("save");tone:ui.blue;height:30;px:12;onHit:ui.pop("preset",this)}
                Btn {label:ui.l("reset");height:30;px:12;onHit:Studio.filter("reset","")}
            }
        }
        FolderRail {
            id:gridHeader
            x:ui.pageMargin;y:chipsBar.y+chipsBar.height;width:parent.width-2*x
            visible:!lib.filtered && !!ui.nav.folders.length
        }
        Item {
            id:viewTools
            opacity: arrival.phase(.08, .78)
            transform: Translate { y: -12 * (1 - arrival.value) }
            x:ui.pageMargin;y:gridHeader.y+(gridHeader.visible?gridHeader.height:0);height:52;width:parent.width-2*x
            Row {
                y:10;spacing:4
                Btn {
                    visible:!ui.st.expandedStack;objectName:"gridAll";icon:"selectall";glyph:17;tip:ui.l("all")+"   "+ui.o.keys.all
                    enabled:lib.ready&&grid.count>0
                    onHit:Studio.select(0,3)
                }
                Btn {visible:!!ui.st.expandedStack;icon:"chevronleft";label:ui.t("收起","Close");onHit:Studio.expandStack(0,false)}
                Txt {
                    height:32;text:(lib.filtered?ui.t("筛选结果","Results"):ui.t("照片","Photos"))+"   "+grid.count
                    font.bold:true;font.pixelSize:14
                }
                Btn {
                    visible:lib.stackCount>0 && viewTools.width>875;icon:"stack";glyph:15
                    label:lib.stackCount+ui.t(" 组"," stacks");tone:ui.muted;px:12
                    tip:ui.t("双击封面查看组内照片，可在设置中关闭自动堆叠","Double-click a cover to browse the stack. Disable stacking in Settings.")
                    onHit:ui.settings(1,this)
                }
            }
            Row {
                id:actions;anchors.right:parent.right;y:10;spacing:3
                Btn {
                    objectName:"burstToggle";icon:"stack";glyph:16
                    label:viewTools.width>895?ui.t("自动合并连拍","Auto-stack"):""
                    active:ui.o.fold;tip:ui.l("fold")
                    onHit:ui.toggle("fold")
                }
                Btn {icon:"compare";label:viewTools.width>980?ui.l("compare"):"";enabled:lib.ready&&lib.matchedCount>1;tip:ui.l("compare")+"   "+ui.o.keys.compare;onHit:ui.run("compare")}
                Btn {icon:"filter";label:viewTools.width>1020?ui.l("wall"):"";enabled:lib.ready&&!!ui.st.focus&&ui.cur.kind!=="video";tip:ui.l("wall")+"   "+ui.o.keys.filters;onHit:ui.run("filters")}
                Rectangle {width:1;height:18;y:7;color:ui.line}
                Btn {
                    icon:[1,3,4,5].includes(ui.st.sort)?"sortdown":"sortup";glyph:16
                    label:ui.t(["文件名","文件名","拍摄时间","星级","大小","拍摄时间","星级","大小"],["Name","Name","Date","Rating","Size","Date","Rating","Size"])[ui.st.sort]
                    tip:ui.l("sort");onHit:ui.pop("sort",this)
                }
                Btn {icon:"fit";tip:ui.l("square");active:ui.o.square;onHit:ui.toggle("square")}
                Skid {
                    y:3;width:viewTools.width>860?112:84;from:115;to:346;value:ui.o.size
                    onMoved:ui.opt("size",Math.round(value))
                    Accessible.name:ui.t("缩略图大小","Thumbnail size")
                    ToolTip.visible:hovered||pressed;ToolTip.text:Math.round(value)+" px"
                }
            }
        }
        Item {
            id:viewport
            opacity: arrival.phase(.08, .78)
            transform: Translate { y: 24 * (1 - arrival.value) }
            readonly property int available: work.width-2*(ui.pageMargin-lib.tileInset)
            anchors.horizontalCenter:parent.horizontalCenter
            width:grid.cellWidth*grid.cols
            y:viewTools.y+viewTools.height
            height:Math.max(1,parent.height-y)
            enabled:lib.ready
            GridView {
                id:grid;objectName:"photoGrid";anchors.fill:parent
                readonly property int dockSpace:dock.visible ? dock.height+26 : 0
                footer:Item {width:grid.width;height:grid.dockSpace}
                // Burst metadata can replace the entire list while cached delegates are incubating.
                model:Studio.grid;clip:true;cacheBuffer:0;reuseItems:false
                visible:lib.ready && count>0
                readonly property int cols:Math.max(1,Math.round(viewport.available/Math.max(130,ui.o.size)))
                cellWidth:Math.floor(viewport.available/cols);cellHeight:ui.o.square?cellWidth+27:Math.round(cellWidth*.76)+34
                boundsBehavior:Flickable.StopAtBounds
                keyNavigationEnabled:false
                acceptedButtons:Qt.NoButton
                ScrollBar.vertical:ScrollBar {width:8}
                function report(){
                    if(!visible || !cellHeight)return
                    let first=Math.max(0,Math.floor((contentY-originY)/cellHeight)-1)*cols
                    App.mediaModel.setViewportIds(model.slice(first,first+cols*(Math.ceil(height/cellHeight)+4)))
                }
                function reveal(mid){
                    if(!visible)return
                    let i=model.indexOf(mid)
                    if(i<0)return
                    positionViewAtIndex(i,GridView.Contain)
                    // Keep keyboard navigation above the floating controls.
                    const edge=originY+(Math.floor(i/cols)+1)*cellHeight
                    if(edge>contentY+height-dockSpace)
                        contentY=edge-height+dockSpace
                }
                onContentYChanged:Qt.callLater(report)
                onModelChanged:Qt.callLater(report)
                onCellWidthChanged:Qt.callLater(report)
                onCellHeightChanged:Qt.callLater(report)
                onHeightChanged:Qt.callLater(report)
                onVisibleChanged:Qt.callLater(report)
                onMovingChanged:App.mediaModel.setScrolling(moving)
                Connections {
                    target:Studio
                    function onFocusGrid(mid){Qt.callLater(grid.reveal,mid)}
                }
                delegate: PhotoTile {
                    width:grid.cellWidth;height:grid.cellHeight
                    onContextRequested:(px,py)=>libMenu.popup(px,py)
                }
            }
            TapHandler {
                onTapped:(point,button)=>{
                    if(grid.indexAt(point.position.x+grid.contentX,point.position.y+grid.contentY)<0){
                        ui.focusStage();Studio.select(0,0)
                    }
                }
            }
            DragHandler {
                id:bandDrag;acceptedDevices:PointerDevice.Mouse;target:null
                property point start
                property point end
                property bool adding:false
                onActiveChanged:{
                    if(active){
                        ui.focusStage()
                        start=centroid.pressPosition;end=centroid.position
                        adding=!!(centroid.modifiers&Qt.ControlModifier)
                    }else if(grid.visible){
                        let ids=[]
                        let first=Math.max(0,Math.floor((grid.contentY-grid.originY)/grid.cellHeight)*grid.cols)
                        let last=Math.min(grid.count,first+(Math.ceil(grid.height/grid.cellHeight)+1)*grid.cols)
                        for(let i=first;i<last;i++){
                            let d=grid.itemAtIndex(i)
                            if(!d)continue
                            let pt=d.mapToItem(grid,0,0)
                            if(pt.x<box.x+box.width&&pt.y<box.y+box.height&&pt.x+d.width>box.x&&pt.y+d.height>box.y)ids.push(d.modelData)
                        }
                        Studio.band(ids,adding)
                    }
                }
                onCentroidChanged:if(active)end=centroid.position
            }
            Rectangle {
                id:box;visible:bandDrag.active && grid.visible
                x:Math.min(bandDrag.start.x,bandDrag.end.x);y:Math.min(bandDrag.start.y,bandDrag.end.y)
                width:Math.abs(bandDrag.start.x-bandDrag.end.x);height:Math.abs(bandDrag.start.y-bandDrag.end.y)
                color:Qt.alpha(ui.blue,.13);border.color:ui.blue;radius:4
            }
            Column {
                visible:!grid.visible;anchors.centerIn:parent;spacing:10
                Ico {icon:lib.filtered?"search":ui.nav.folders.length?"folder":"image";width:38;tint:ui.muted;anchors.horizontalCenter:parent.horizontalCenter}
                Txt {
                    anchors.horizontalCenter:parent.horizontalCenter;font.bold:true;font.pixelSize:16
                    text:lib.busy?ui.t("正在载入…","Loading…"):lib.filtered?ui.t("没有符合条件的照片","No matching photos"):ui.nav.folders.length?ui.t("照片位于子文件夹中","Photos are in subfolders"):ui.t("文件夹中没有可显示的照片","No supported media in this folder")
                }
                Btn {
                    visible:lib.filtered&&!lib.busy;anchors.horizontalCenter:parent.horizontalCenter;solid:true
                    label:ui.t("清除筛选","Clear filters");onHit:Studio.filter("reset","")
                }
                Btn {
                    visible:!lib.filtered&&!lib.busy;anchors.horizontalCenter:parent.horizontalCenter;solid:true
                    label:ui.nav.folders.length?ui.t("显示所有子文件夹照片","Include all subfolders"):ui.l("folder")
                    onHit:if(ui.nav.folders.length)ui.opt("flat",true);else Studio.choose(false)
                }
            }
        }
        SelectionBar {
            id:dock;objectName:"batchPill"
            reveal: arrival.value
            backdrop:viewport
            captionPitch:grid.cellHeight
            captionOffset:grid.contentY-grid.originY+y-viewport.y
            captionHeight:38
            anchors.horizontalCenter:parent.horizontalCenter
            y:parent.height-height-16;width:viewport.width-2*lib.tileInset
            visible:lib.ready && (grid.count>0||ui.st.hiddenSelected>0)
            height:visible?56:8
        }
    }
    GlassMenu {
        id:libMenu;menuWidth:218
        items:[
            {text:ui.t("打开大图","Open photo"),icon:"image"},
            {text:ui.l("pick"),icon:"checkmark",separatorBefore:true},
            {text:ui.l("reject"),icon:"dismiss",danger:true},
            {text:ui.l("clear"),icon:"unmarked"},
            {text:ui.l("tags"),icon:"tag"},
            {text:ui.l("compare"),icon:"compare",enabled:ui.st.visible>1},
            {text:ui.l("edit"),icon:"crop",enabled:ui.cur.kind!=="video",separatorBefore:true},
            {text:ui.t("用外部软件编辑副本","Edit a copy externally"),icon:"openfolder",enabled:ui.cur.kind!=="video"},
            {text:ui.l("export"),icon:"arrowupload"},
            {text:ui.t("合并所选","Group selection"),icon:"stack",separatorBefore:true,enabled:ui.st.selected>1&&!ui.o.flat},
            {text:ui.t("撤销分组","Undo grouping"),icon:"undo",enabled:(settingsBridge.classification.storage==="physical"||viewerBridge.classification.canUndo)&&!ui.o.flat}
            ,{text:ui.t("指定文件分类…","Assign category…"),icon:"folder",enabled:settingsBridge.categoryList.length>0}
        ]
        onTriggered:index=>{
            if(index===11){ui.pop("assignCategory");return}
            if(index===9)Studio.groupSelection()
            else if(index===10)Studio.undoGroup()
            else if(index===7)Studio.editCopy()
            else ui.run(["enter","pick","reject","clear","tags","compare","edit","","export"][index])
        }
    }
}
