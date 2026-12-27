import QtQuick
import QtQuick.Controls
import glass
Item {
    id: lib
    property bool searching: query.activeFocus
    readonly property bool menuOpen: libMenu.opened
    function closeMenu(){libMenu.close()}
    function search(){query.forceActiveFocus();query.selectAll()}
    function chips(){
        let list=[], f=ui.st.filters
        for(let k of Object.keys(f)){
            if(k==="search"){list.push({k:k,v:"",text:ui.t("搜索 · ","Search · ")+f[k]});continue}
            for(let v of Array.isArray(f[k])?f[k]:[f[k]])
                list.push({k:k,v:v,text:k==="status"?ui.l(v):k==="tags"?(ui.o.tags[v]||{}).name:k==="stars"?v+"★":v})
        }
        return list
    }
    property bool analysisOpen: false
    readonly property bool filtered: {
        let f=(ui.st&&ui.st.filters)||{}
        return Object.keys(f).some(k=>Array.isArray(f[k])?f[k].length>0:!!f[k])
    }
    readonly property bool busy: App.mediaModel.loading || App.scanBusy
    readonly property int totalCount: (ui.st&&ui.st.stats&&ui.st.stats.total)||0
    readonly property int matchedCount: (ui.st&&ui.st.visible)||0
    readonly property int stackCount: (ui.st&&ui.st.stacks)||0
    readonly property var classifier: viewerBridge.classification
    Side {id:side;x:8;y:34;visible:ui.o.sidebar;width:232;height:parent.height-y-8}
    Item {
        x:side.visible?250:9;y:34;width:parent.width-x-10;height:parent.height-y
        Card {
            id:head;width:parent.width;z:2;height:52+(ui.o.hints?36:0)+(chipsRow.visible?41:0)+analysis.height
            Behavior on height {NumberAnimation {duration:185;easing.type:Easing.OutCubic}}
            Btn {x:11;y:10;icon:"panel";active:side.visible;tip:ui.t("收起/展开侧栏","Collapse / expand sidebar")+"  "+ui.o.keys.sidebar;onHit:ui.toggle("sidebar")}
            Column {
                x:49;y:8;width:Math.max(1,tools.x-x-8)
                Flickable {
                    width:parent.width;height:20;clip:true;contentWidth:trail.width
                    contentX:Math.max(0,contentWidth-width)
                    Row {
                        id:trail;spacing:4
                        Repeater {
                            model:ui.nav.crumbs
                            Txt {
                                required property var modelData
                                required property int index
                                property bool last:index===ui.nav.crumbs.length-1
                                text:modelData.name+(last?"":"  ›")
                                width:Math.min(implicitWidth,Math.max(45,trail.parent.parent.width))
                                height:20;font.bold:last;font.pixelSize:14;color:hover.hovered?ui.blue:last?ui.ink:ui.muted
                                HoverHandler {id:hover;cursorShape:Qt.PointingHandCursor}
                                TapHandler {onTapped:Studio.navigate(modelData.path)}
                            }
                        }
                        Txt {visible:!ui.nav.root;text:ui.l("library");font.bold:true}
                    }
                }
                Row {
                    width: parent.width
                    spacing: 6
                    Txt {
                        id: subtitle
                        width: Math.min(implicitWidth, parent.width-(lib.stackCount>0&&!lib.busy&&!lib.filtered?58:0))
                        color:ui.muted;font.pixelSize:11;elide:Text.ElideRight
                        text: lib.busy
                            ? (App.scanBusy
                                ? ui.t("正在扫描 ","Scanning ")+App.scanProgress+"%"+ui.t(" · 已载入 "," · loaded ")+ui.st.visible+ui.t(" 张"," photos")
                                : ui.t("正在载入…已显示 ","Loading… ")+ui.st.visible+ui.t(" 张"," photos"))
                            : lib.filtered
                            ? ui.t("匹配 ","Matched ")+lib.matchedCount+ui.t(" / 共 "," / ")+lib.totalCount+ui.t(" 张 · 已筛选"," photos · filtered")
                            : ui.st.visible+ui.t(" 张"," photos")
                              +(ui.nav.folders.length?" · "+ui.nav.folders.length+ui.t(" 个文件夹"," folders"):"")
                              +(lib.stackCount?" · "+ui.t("堆叠 ","stacks ")+lib.stackCount+ui.t(" 组",""):"")
                    }
                    Txt {
                        visible: lib.stackCount>0 && !lib.busy && !lib.filtered
                        height:20;text:ui.t("堆叠规则 ?","Stack rules ?");color:ui.blue;font.pixelSize:11
                        HoverHandler {cursorShape:Qt.PointingHandCursor}
                        TapHandler {onTapped:ui.toast(ui.t("堆叠规则：连拍/包围/像素偏移按拍摄时间与序列自动折叠；进入照片后在底部胶片条可逐张查看；设置→图库可关闭折叠。","Stack rules: bursts/brackets/pixel-shift are folded by capture time and sequence. Open a photo and use the filmstrip to see each member; disable folding in Settings → Library."),7000)}
                    }
                }
            }
            Row {
                id:tools;anchors.right:parent.right;anchors.rightMargin:10;y:10;spacing:4
                Field {
                    id:query;width:Math.max(110,Math.min(218,head.width-740));search:true;placeholderText:ui.l("search");rightPadding:width>170?58:8
                    text:ui.st.filters.search||""
                    onTextEdited:Studio.filter("search",text)
                    onAccepted:lib.forceActiveFocus()
                    Txt {visible:!query.text && query.width>170;anchors.right:parent.right;anchors.rightMargin:11;height:30;color:ui.muted;text:ui.o.keys.search;font.pixelSize:10;font.bold:true}
                }
                Btn {label:ui.o.keys.palette;px:11;width:60;color:ui.tile;chip:true;tone:ui.muted;bold:true;onHit:ui.pop("palette")}
                Skid {y:2;width:head.width>860?105:65;from:115;to:346;value:ui.o.size;onMoved:ui.opt("size",Math.round(value))}
                Btn {icon:"fit";tip:ui.l("square");active:ui.o.square;onHit:ui.toggle("square")}
                Btn {icon:"pin";visible:head.width>845;tip:ui.l("presets");onHit:ui.pop("presets")}
                Btn {icon:"sort";label:head.width>900?ui.l("sort"):"";tip:ui.l("sort");onHit:ui.pop("sort")}
                Btn {icon:"filter";label:head.width>900?ui.l("wall"):"";tip:ui.l("wall")+"  "+ui.o.keys.filters;onHit:ui.run("filters")}
                Btn {icon:"tag";label:head.width>900?ui.l("tags"):"";active:ui.modal==="tags";tip:ui.l("tags")+"  "+ui.o.keys.tags;onHit:ui.pop("tags")}
                Btn {icon:"compare";visible:head.width>860;tip:ui.l("compare")+"  "+ui.o.keys.compare;onHit:Studio.compare()}
                Btn {
                    objectName:"localAnalysisToggle"
                    label:head.width>815?ui.t("AI 分析","AI"):"AI";px:12
                    active:lib.analysisOpen;tip:ui.t("本地相似照片分析（整个文件夹，仅在本机）","Local similarity analysis (whole folder, on-device)")
                    onHit:lib.analysisOpen=!lib.analysisOpen
                }
                Btn {icon:"arrowupload";label:ui.l("export");chip:true;solid:true;glyph:14;tip:ui.l("export")+"  "+ui.o.keys.export;onHit:ui.pop("export")}
                Btn {icon:"more";tip:ui.t("更多：找回 RAW、预设、设置","More: Recover RAW, presets, settings");onHit:ui.pop("more")}
            }
            Rectangle {x:10;y:49;width:parent.width-20;height:1;color:ui.line}
            Row {
                visible:ui.o.hints;x:14;y:56;spacing:head.width>830?18:10
                Repeater {
                    model:["pick","reject","star1","star0","tags","compare"]
                    Row {
                        required property string modelData
                        spacing:7
                        Rectangle {
                            width:keyText.width+12;height:22;radius:5;color:ui.tile;border.color:ui.line
                            Txt {id:keyText;anchors.centerIn:parent;text:modelData==="star1"&&ui.o.keys.star1==="1"?"1–5":ui.o.keys[modelData];font.pixelSize:11;font.bold:true}
                        }
                        Txt {height:22;text:modelData==="star1"?ui.t("打星","Rate"):ui.l(modelData);color:ui.muted;font.pixelSize:12}
                    }
                }
            }
            Btn {visible:ui.o.hints;anchors.right:parent.right;anchors.rightMargin:11;y:52;icon:"dismiss";glyph:12;tone:ui.muted;onHit:ui.toggle("hints")}
            Rectangle {visible:chipsRow.visible;x:10;y:chipsRow.y-8;width:parent.width-20;height:1;color:ui.line}
            Flickable {
                id:chipsRow;x:13;y:ui.o.hints?93:57;height:28;width:parent.width-26;clip:true;contentWidth:chips.width;visible:!!filters.count
                Row {
                    id:chips;spacing:5
                    Repeater {
                        id:filters;model:lib.chips()
                        Btn {required property var modelData;label:modelData.text+"  ×";px:12;height:24;chip:true;active:true;border.color:"#55007aff";onHit:Studio.filter(modelData.k,modelData.v)}
                    }
                    Btn {label:"＋ "+ui.l("save");tone:ui.blue;height:24;px:12;onHit:ui.pop("preset")}
                    Btn {label:ui.l("reset");tone:ui.muted;height:24;px:12;onHit:Studio.filter("reset","")}
                }
            }
            Column {
                id:analysis
                visible:lib.analysisOpen
                x:14;y:52+(ui.o.hints?36:0)+(chipsRow.visible?41:0)
                width:parent.width-28;spacing:4
                height:lib.analysisOpen?(lib.classifier.summary?63:41):0
                Row {
                    spacing:8
                    Btn {
                        label:lib.classifier.progress>=0?ui.t("取消 ","Cancel ")+lib.classifier.progress+"%":ui.t("本地识别","Analyze")
                        enabled:lib.classifier.ready && !ui.o.flat && !!ui.st.stats.total && (lib.classifier.progress>=0 || !lib.filtered)
                        tip:lib.filtered?ui.t("请先清除筛选：识别针对整个文件夹的全部照片","Clear filters first: analysis covers the whole folder")
                            :ui.t("将分析当前文件夹全部 ","Will analyze all ")+(ui.st.analyzable||lib.totalCount)+ui.t(" 张照片（含 RAW/JPG 配对，仅在本机，不上传）"," files on this device (paired RAW/JPG included, local only)")
                        color:ui.tile;chip:true;onHit:Studio.analyze()
                    }
                    Btn {
                        label:ui.t("查看分组","Show groups");active:ui.st.aiGroups
                        enabled:lib.classifier.hasEdits&&!ui.o.flat
                        tip:lib.classifier.hasEdits?ui.t("在网格中折叠显示相似照片分组","Fold similar groups in the grid"):ui.t("尚无相似分组：先运行本地识别","No groups yet: run Analyze first")
                        onHit:Studio.toggleGroups()
                    }
                    Btn {label:ui.t("合并所选","Group selection");enabled:ui.st.selected>1&&!ui.o.flat;onHit:Studio.groupSelection()}
                    Btn {label:ui.t("撤销分组","Undo");enabled:lib.classifier.canUndo&&!ui.o.flat;onHit:lib.classifier.edit("undo",[])}
                    Txt {
                        visible:!lib.classifier.summary
                        height:30;color:ui.muted;font.pixelSize:12
                        text:ui.o.flat?ui.t("请切换到树状图库","Switch to tree mode")
                            :lib.filtered?ui.t("范围：当前文件夹 · 请先清除筛选","Scope: current folder · clear filters first")
                            :ui.t("范围：当前文件夹 · 将分析 ","Scope: current folder · will analyze ")+(ui.st.analyzable||lib.totalCount)+ui.t(" 张 · 仅在本机"," files · on-device only")
                    }
                }
                Txt {
                    visible:!!lib.classifier.summary
                    width:parent.width;height:22;elide:Text.ElideRight;color:ui.muted;font.pixelSize:11
                    text:lib.classifier.summary||""
                }
            }
        }
        GridView {
            id:grid
            y:head.height+10;width:parent.width;height:parent.height-y
            model:Studio.grid;clip:true;cacheBuffer:Math.max(0,height*0.55);reuseItems:true
            property int cols:Math.max(1,Math.round(width/ui.o.size))
            cellWidth:Math.floor(width/cols);cellHeight:ui.o.square?cellWidth+24:Math.round(cellWidth*.80)+28
            displaced:Transition {NumberAnimation{properties:"x,y";duration:245;easing.type:Easing.OutCubic}}
            boundsBehavior:Flickable.StopAtBounds
            interactive:!bandDrag.active
            DragHandler {
                id:bandDrag
                acceptedDevices:PointerDevice.Mouse
                target:null
                property point start
                property point end
                onActiveChanged:{
                    if(active){start=centroid.pressPosition;end=centroid.position}
                    else {
                        let ids=[]
                        for(let i=0;i<grid.count;i++){
                            let d=grid.itemAtIndex(i)
                            if(!d)continue
                            let pt=d.mapToItem(grid,0,0)
                            if(pt.x<box.x+box.width&&pt.y<box.y+box.height&&pt.x+d.width>box.x&&pt.y+d.height>box.y)ids.push(grid.model[i])
                        }
                        Studio.band(ids,!!(centroid.modifiers&Qt.ControlModifier))
                    }
                }
                onCentroidChanged:if(active)end=centroid.position
            }
            Rectangle {
                id:box;parent:grid;z:12;visible:bandDrag.active
                x:Math.min(bandDrag.start.x,bandDrag.end.x);y:Math.min(bandDrag.start.y,bandDrag.end.y)
                width:Math.abs(bandDrag.start.x-bandDrag.end.x);height:Math.abs(bandDrag.start.y-bandDrag.end.y)
                color:"#25007aff";border.color:ui.blue;radius:4
            }
            ScrollBar.vertical:ScrollBar{}
            function report(){
                if(!visible)return
                let first=Math.max(0,Math.floor((contentY-originY)/cellHeight)-1)*cols
                App.mediaModel.setViewportIds(model.slice(first,first+cols*(Math.ceil(height/cellHeight)+4)))
            }
            onContentYChanged:report()
            onModelChanged:Qt.callLater(report)
            onWidthChanged:Qt.callLater(report)
            onVisibleChanged:Qt.callLater(report)
            onMovingChanged:App.mediaModel.setScrolling(moving)
            Connections {
                target:Studio
                function onFocusGrid(mid){
                    let i=grid.model.indexOf(mid)
                    if(i>=0)grid.positionViewAtIndex(i,GridView.Contain)
                }
            }
            header: Item {
                width:grid.width;height:lib.filtered?(ui.st.visible>0?42:2):(ui.nav.folders.length?135:2)
                visible:height>2
                Txt {visible:!lib.filtered;x:6;y:8;text:ui.t("文件夹  ","Folders  ")+ui.nav.folders.length;color:ui.muted;font.pixelSize:12}
                ListView {
                    visible:!lib.filtered
                    x:4;y:30;width:parent.width-8;height:65;orientation:ListView.Horizontal;spacing:8;clip:true;model:ui.nav.folders
                    delegate: Rectangle {
                        required property var modelData
                        width:Math.min(245,(grid.width-32)/Math.min(3,ui.nav.folders.length));height:64;radius:12;color:hit.containsMouse?ui.hover:ui.panel;border.color:ui.line
                        RoundedImage {x:8;y:8;width:48;height:48;radius:8
                            Image {id:cover;anchors.fill:parent;fillMode:Image.PreserveAspectCrop;clip:true}
                        }
                        Ico {x:12;y:39;icon:"folder";tint:"white";width:13}
                        Txt {x:66;y:13;width:parent.width-x-6;text:modelData.name;font.bold:true}
                        Txt {x:66;y:34;text:modelData.mediaTotal+ui.t(" 张"," photos");color:ui.muted;font.pixelSize:11}
                        function request(){App.mediaModel.requestFolderPreview(modelData.path,1,112)}
                        Component.onCompleted:request()
                        Connections {
                            target:App.mediaModel
                            function onFolderPreviewReady(path,count,size,urls){if(path===modelData.path && urls.length)cover.source=urls[0]}
                        }
                        MouseArea {id:hit;anchors.fill:parent;hoverEnabled:true;onClicked:Studio.navigate(modelData.path)}
                    }
                }
                Txt {visible:!lib.filtered;x:6;y:107;text:ui.t("照片  ","Photos  ")+ui.st.visible;color:ui.muted;font.pixelSize:12}
                Row {
                    visible:lib.filtered
                    x:8;y:8;height:26;spacing:8
                    Txt {
                        height:26;color:ui.muted;font.pixelSize:12
                        text:ui.t("筛选结果 ","Filtered ")+lib.matchedCount+ui.t(" 张 · 本文件夹共 "," photos · folder total ")+lib.totalCount+ui.t(" 张"," photos")
                    }
                    Btn {height:24;chip:true;px:11;label:ui.t("清除筛选","Clear filter");tone:ui.blue;onHit:Studio.filter("reset","")}
                    Txt {height:26;color:ui.muted;font.pixelSize:11;text:ui.t("文件夹导航仍在左侧栏","Folders remain in the sidebar")}
                }
            }
            delegate: Item {
                required property int modelData
                property var photo:{ui.st.revision;return Studio.photo(modelData)}
                property string recipe:JSON.stringify(photo.edits||{})
                onRecipeChanged:if(recipe!=="{}")editTimer.restart()
                onModelDataChanged:if(recipe!=="{}")editTimer.restart()
                Timer {id:editTimer;interval:32;onTriggered:if(recipe!=="{}")Studio.editedThumb(modelData)}
                property bool stack:photo.stack>1
                width:grid.cellWidth;height:grid.cellHeight
                Rectangle {
                    anchors.fill:parent;anchors.margins:3;radius:12
                    border.width:photo.selected?2:1.4
                    border.color:photo.selected?ui.blue:ui.st.focus===modelData||click.containsMouse?Qt.alpha(ui.blue,.62):ui.line
                    color:photo.selected?ui.tint:ui.panel
                    Behavior on color {ColorAnimation{duration:140}}
                }
                Item {
                    id:mount;anchors.horizontalCenter:parent.horizontalCenter
                    property real ratio:ui.o.square?1:photo.width&&photo.height?photo.width/photo.height:1.5
                    property real available:parent.height-(stack?53:45)
                    width:Math.min(parent.width-(stack?38:22),available*ratio)
                    height:width/ratio
                    y:(stack?19:11)+(available-height)/2
                    scale:click.pressed?.965:click.containsMouse?1.016:1
                    Behavior on scale {NumberAnimation {duration:click.pressed?70:310;easing.type:Easing.OutBack;easing.overshoot:2.1}}
                    Rectangle {visible:stack;x:10;y:-10;width:parent.width;height:parent.height;radius:7;color:"#20000000"}
                    Rectangle {visible:stack;x:5;y:-5;width:parent.width;height:parent.height;radius:7;color:"#28000000"}
                    RoundedImage {
                        anchors.fill:parent;radius:7
                        Thumb {visible:!photo.developed;anchors.fill:parent;mid:modelData;clip:true;fillMode:ui.o.square?Image.PreserveAspectCrop:Image.PreserveAspectFit}
                        Image {visible:!!photo.developed;anchors.fill:parent;source:photo.developed||"";clip:true;fillMode:ui.o.square?Image.PreserveAspectCrop:Image.PreserveAspectFit}
                    }
                    component Badge: Rectangle {
                        property string text
                        color:"#bb09090c";radius:9;width:Math.min(mount.width,txt.implicitWidth+14);height:18
                        Txt {id:txt;anchors.centerIn:parent;width:parent.width-14;text:parent.text;color:"white";font.bold:true;font.pixelSize:10}
                    }
                    Badge {visible:stack||photo.kind==="video"||!!photo.pair||!!photo.live;anchors.right:parent.right;anchors.bottom:parent.bottom;anchors.margins:5;text:stack?"    "+photo.stack:photo.kind==="video"?"▶":photo.live?"◎":"RAW+"
                        Ico {x:5;y:4;icon:"stack";visible:stack;tint:"white";width:10}
                    }
                    Column {
                        spacing:3;anchors.bottom:parent.bottom;anchors.left:parent.left;anchors.margins:5
                        Repeater {
                            model:(photo.tags||[]).slice(0,Math.max(0,Math.floor(mount.height/22)-2))
                            Badge {required property string modelData;property var tag:ui.o.tags[modelData]||{};text:"    "+(tag.name||"");Rectangle{x:5;y:5;width:8;height:8;radius:4;color:parent.tag.color||"transparent"}}
                        }
                        Badge {visible:!!photo.stars||["pick","reject"].includes(photo.status);text:(photo.status==="pick"?"✓ ":photo.status==="reject"?"✕ ":"")+(photo.stars?photo.stars+" ★":"")}
                    }
                }
                Txt {
                    x:13;y:parent.height-31;width:parent.width-26;height:23
                    font.pixelSize:12;font.weight:Font.Medium
                    text:photo.name||"";elide:Text.ElideMiddle
                }
                MouseArea {
                    id:click;anchors.fill:parent;hoverEnabled:true;cursorShape:Qt.PointingHandCursor
                    acceptedButtons:Qt.LeftButton|Qt.RightButton
                    onClicked:e=>{
                        if(e.button===Qt.RightButton){
                            if(!photo.selected)Studio.band([modelData],false)
                            let p=click.mapToItem(lib,e.x,e.y)
                            libMenu.popup(p.x,p.y)
                            return
                        }
                        if(e.modifiers&Qt.ShiftModifier)Studio.select(modelData,2)
                        else if((e.modifiers&Qt.ControlModifier)||ui.st.selected||e.x<34&&e.y<34)Studio.select(modelData,1)
                        else Studio.show(modelData)
                    }
                    onDoubleClicked:Studio.show(modelData)
                }
                Rectangle {
                    visible:ui.st.selected>0||click.containsMouse;x:11;y:11;width:22;height:22;radius:11
                    color:photo.selected?ui.solidBlue:ui.dark?"#c01c202b":"#eaffffff"
                    border.color:photo.selected||click.containsMouse?ui.blue:ui.dark?"#afbbce":"#93a2ba"
                    border.width:1.5
                    scale:photo.selected?1:click.containsMouse?.95:.81
                    Behavior on scale { NumberAnimation { duration:260;easing.type:Easing.OutBack;easing.overshoot:2.6 } }
                    Ico {anchors.centerIn:parent;icon:"checkmark";width:14;tint:"white";visible:!!photo.selected}
                }
            }
            footer:Item {width:1;height:86}
        }
        Column {
            visible:!grid.count&&(lib.filtered||!ui.nav.folders.length);anchors.centerIn:parent;spacing:16
            Ico {icon:lib.filtered?"filter":"folder";width:48;tint:ui.muted;anchors.horizontalCenter:parent.horizontalCenter}
            Txt {text:lib.busy?ui.t("正在载入…","Loading…"):lib.filtered?ui.t("当前筛选没有匹配的照片","No photos match the filter"):ui.nav.root?ui.t("没有匹配的照片","No matching photos"):ui.t("拖入照片、视频或文件夹","Drop photos, videos or a folder");color:ui.muted}
            Btn {visible:lib.filtered&&!lib.busy;anchors.horizontalCenter:parent.horizontalCenter;solid:true;chip:true;label:ui.t("清除筛选","Clear filter");onHit:Studio.filter("reset","")}
            Btn {visible:!lib.filtered;anchors.horizontalCenter:parent.horizontalCenter;solid:true;chip:true;label:ui.l("folder");onHit:Studio.choose(false)}
        }
        LiquidCapsule {
            id:batchPill
            objectName:"batchPill"
            backdrop:grid
            legibility:0.89
            captionPitch:grid.cellHeight
            captionHeight:36
            captionOffset:y+grid.contentY-grid.originY
            property real reveal:ui.st.selected>0?1:0
            Behavior on reveal { NumberAnimation {duration:ui.st.selected?345:145;easing.type:ui.st.selected?Easing.OutBack:Easing.InCubic;easing.overshoot:1.7} }
            visible:reveal>0
            enabled:ui.st.selected>0
            opacity:Math.min(1,reveal*2)
            scale:.93+.07*reveal
            anchors.horizontalCenter:parent.horizontalCenter
            y:parent.height-74+28*(1-reveal);height:56;width:batch.width+28
            Row {
                id:batch;anchors.centerIn:parent;spacing:3
                Btn {icon:"dismiss";glyph:14;onHit:Studio.select(0,0)}
                Txt {text:ui.t("本次勾选 ","Selected ")+ui.st.selected+ui.t(" 张","");font.bold:true;height:30}
                Btn {label:ui.l("all");visible:head.width>815;tone:ui.muted;onHit:Studio.select(0,3)}
                Stars {rating:ui.cur.stars||0}
                Btn {icon:"checkmark";label:head.width>680?ui.l("pick"):"";tip:ui.l("pick")+"  "+ui.o.keys.pick;solid:true;color:"#168047";chip:true;onHit:ui.run("pick")}
                Btn {icon:"dismiss";label:head.width>680?ui.l("reject"):"";tip:ui.l("reject")+"  "+ui.o.keys.reject;solid:true;color:"#c73932";chip:true;onHit:ui.run("reject")}
                Btn {label:"⊘";tip:ui.l("clear")+"  "+ui.o.keys.clear;width:32;px:18;tone:ui.muted;onHit:ui.run("clear")}
                Repeater {
                    model:["tags","rotate","compare","paste","export","review"]
                    Btn {required property int index;required property string modelData;icon:["tag","rotate","compare","tune","arrowupload","checklist"][index];label:(index===0||index===2)&&head.width>870?ui.l(modelData):"";tip:ui.l(modelData)+"  "+(ui.o.keys[modelData]||"");onHit:ui.run(modelData)}
                }
            }
        }
    }
    // 缩略图右键菜单：玻璃风浮层（替代每个格子各自创建的原生 Menu）
    GlassMenu {
        id:libMenu
        menuWidth:200
        items:[
            {text:ui.l("pick")},
            {text:ui.l("reject")},
            {text:ui.l("tags")},
            {text:ui.l("compare")},
            {text:ui.l("edit")},
            {text:ui.l("editor")},
            {text:ui.l("export")}
        ]
        onTriggered:function(index){
            if(index===0)ui.run("pick")
            else if(index===1)ui.run("reject")
            else if(index===2)ui.run("tags")
            else if(index===3)ui.run("compare")
            else if(index===4)ui.run("edit")
            else if(index===5)Studio.editCopy()
            else if(index===6)ui.run("export")
        }
    }
}
