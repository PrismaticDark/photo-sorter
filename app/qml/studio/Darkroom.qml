import QtQuick
import QtQuick.Controls
import QtMultimedia
import viewer
import glass
Item {
    id: room
    readonly property bool single: ui.v.mode==="single"
    readonly property bool pk: ui.v.mode==="pk"
    readonly property bool burst: single&&ui.cur.stack>1
    property real factor:1
    property bool nativeMode:false
    property real cx:0.5
    property real cy:0.5
    property string motion:""
    property bool asleep:false
    property bool hidden:asleep && ui.o.autoHide && ui.visibility===Window.FullScreen && !ui.modal
    HoverHandler {onPointChanged:{room.asleep=false;idle.restart()}}
    Timer {id:idle;running:true;interval:2600;onTriggered:room.asleep=true}
    property int mid:ui.v.mid
    property var pane: {panels.count;return panels.itemAt(ui.v.active)}
    readonly property bool menuOpen: liveMenu.opened
    function closeMenu(){liveMenu.close()}
    function zoom(){
        if (!single && !ui.linked && pane) {
            pane.localNative=!pane.localNative
            pane.localZoom=1
            pane.localX=pane.localY=0.5
        } else {nativeMode=!nativeMode;factor=1;cx=cy=0.5}
    }
    function space(){
        if(movie.source.toString())movie.playbackState===MediaPlayer.PlayingState?movie.pause():movie.play()
        else zoom()
    }
    function zoomText(){
        let p=room.pane
        if(!p || !p.iw) return "…"
        let pct=Math.round(p.ratio*100*ui.factor*Screen.devicePixelRatio)
        if(p.nativePixels) return "1:1 100%"
        if(Math.abs(p.zoom-1)<0.015) return ui.t("适合 ","Fit ")+pct+"%"
        return ui.t("缩放 ","Zoom ")+pct+"%"
    }
    function follow(){
        let i=Studio.strip.indexOf(mid)
        if(i>=0){
            film.positionViewAtIndex(i,ListView.Center)
            App.mediaModel.setViewportIds(Studio.strip.slice(Math.max(0,i-12),i+13))
        }
    }
    onMidChanged:{
        motion=""
        if(single){nativeMode=false;factor=1;cx=cy=0.5}

        Qt.callLater(follow)
    }
    Component.onCompleted:{Qt.callLater(follow);syncSize()}
    function syncSize(){viewerBridge.requestImage(Math.round(stage.width),Math.round(stage.height),Screen.devicePixelRatio*ui.factor)}
    onWidthChanged:Qt.callLater(syncSize)
    Connections {
        target:Studio
        function onMotionReady(id,url){if(room.mid===id)room.motion=url}
    }
    Item {
        id: stage
        // Reflect the active photograph only in the glass. The viewing surface stays neutral.
        Rectangle {
            id:stageBase
            anchors.fill:parent
            property var tones:Studio.histogram.tones || []
            gradient: Gradient {
                orientation:Gradient.Horizontal
                GradientStop {position:0;color:stageBase.tones[0]||"#18202e";Behavior on color{ColorAnimation{duration:260}}}
                GradientStop {position:.5;color:stageBase.tones[1]||"#253048";Behavior on color{ColorAnimation{duration:260}}}
                GradientStop {position:1;color:stageBase.tones[2]||"#18202e";Behavior on color{ColorAnimation{duration:260}}}
            }
            Rectangle {anchors.fill:parent;color:"#a5090b10"}
        }
        Rectangle {anchors.fill:parent;color:"#090b10"}
        width:parent.width-(ui.o.info||ui.modal==="edit"?300:0);height:parent.height
        Repeater {
            id:panels
            model:ui.v.slots.length
            PixelPane {
                id: paneItem
                required property int index
                property int count:ui.v.slots.length
                property int cols:count>3?2:count
                property int media:Number(ui.v.slots[index]||0)
                property var dataMap:{ui.st.revision;return Studio.photo(media)}
                property bool selected:ui.v.active===index
                property bool pinned:ui.v.pins.includes(index)
                property bool share:ui.linked||room.single
                property real localZoom:1
                property real localX:0.5
                property real localY:0.5
                property bool localNative:false
                token:"studio"+index
                photo:dataMap
                studioMode:true
                uiScale:ui.factor
                edits:selected && ui.draft?ui.draft:(dataMap.edits||{})
                gpu:ui.gpu
                lookup:Studio.atlases[edits.filter]||{}
                peaking:ui.peaking
                property bool showPoints:ui.showAF && media>0 && dataMap.kind!=="video"
                function readAF(){if(showPoints)Studio.focusPoints(media)}
                onShowPointsChanged:Qt.callLater(readAF)
                onMediaChanged:Qt.callLater(readAF)
                points:showPoints?(dataMap.af||[]):[]
                rendered:gpu && (!ui.o.hdr || !dataMap.hdr || dataMap.hdr==="SDR")?"":dataMap.rendered||""
                enlarge:ui.o.enlarge||ui.modal==="edit"
                wheelMode:ui.o.wheel
                doubleBack:ui.o.double===1
                onBack:Studio.leave()
                onTurn:delta=>room.single?Studio.step(delta):room.pk?undefined:Studio.swap(index,delta)
                color:"#070709"
                x:(index%cols)*width
                y:82+Math.floor(index/cols)*height
                width:stage.width/cols
                height:(stage.height-(ui.o.strip?218:145))/(count>3?2:1)
                zoom:ui.modal==="edit"?1:share?room.factor:localZoom
                nativePixels:ui.modal==="edit"?false:share?room.nativeMode:localNative
                focusX:share?room.cx:localX
                focusY:share?room.cy:localY
                onActivated:if(!selected)Studio.activate(index)
                onChangeView:(z,n,fx,fy)=>{
                    if(share){room.factor=z;room.nativeMode=n;room.cx=fx;room.cy=fy}
                    else{localZoom=z;localNative=n;localX=fx;localY=fy}
                }
                Repeater {
                    model:ui.guides?2:0
                    Item {
                        required property int index
                        x:paneItem.offsetX;y:paneItem.offsetY;width:paneItem.dw;height:paneItem.dh
                        Rectangle{x:parent.width*(index+1)/3;width:1;height:parent.height;color:"#99ffffff"}
                        Rectangle{y:parent.height*(index+1)/3;height:1;width:parent.width;color:"#99ffffff"}
                    }
                }
                Rectangle {
                    visible:!room.single;anchors.fill:parent;color:"transparent"
                    border.color:paneItem.selected?"#80007aff":ui.line;border.width:paneItem.selected?2:1
                }
                Card {
                    x:9;y:6;visible:!room.single
                    width:Math.min(parent.width-18,324);height:31;radius:16;color:"#ed121217"
                    border.color:paneItem.selected?ui.blue:ui.line
                    Row {
                        anchors.centerIn:parent;spacing:3
                        Btn {width:23;height:23;label:String(index+1);chip:true;color:paneItem.selected?ui.blue:ui.hover;onHit:Studio.activate(index)}
                        Btn {icon:"pin";glyph:13;width:25;height:24;active:paneItem.pinned;enabled:!room.pk;onHit:Studio.pin(index)}
                        Txt {text:paneItem.dataMap.name||"";width:Math.max(18,parent.parent.width-(room.pk?110:165));height:24;font.bold:true;font.pixelSize:12;elide:Text.ElideMiddle
                            MouseArea {anchors.fill:parent;enabled:!room.pk&&!paneItem.pinned;cursorShape:Qt.PointingHandCursor;onClicked:{Studio.activate(paneItem.index);ui.pop("replace")}}
                        }
                        Txt {text:paneItem.dataMap.stars?"★"+paneItem.dataMap.stars:"";width:26;height:24;color:"#ffd524"}
                        Btn {visible:!room.pk;icon:"chevronleft";glyph:13;enabled:!paneItem.pinned;height:24;onHit:Studio.swap(index,-1)}
                        Btn {visible:!room.pk;icon:"chevronright";glyph:13;enabled:!paneItem.pinned;height:24;onHit:Studio.swap(index,1)}
                        Btn {visible:room.pk;icon:"checkmark";height:24;active:true;onHit:Studio.chooseWinner(index)}
                    }
                }
            }
        }
        AnimatedImage {anchors.fill:parent;anchors.topMargin:81;anchors.bottomMargin:134;source:room.single?viewerBridge.animationSource:"";fillMode:Image.PreserveAspectFit;playing:visible;asynchronous:true;cache:false}
        VideoOutput {id:video;anchors.fill:parent;anchors.topMargin:81;anchors.bottomMargin:134;visible:!!movie.source.toString()}
        MediaPlayer {
            id:movie;videoOutput:video;audioOutput:AudioOutput{id:sound}
            source:room.single?(room.motion||viewerBridge.videoSource):""
            autoPlay:true
            onErrorOccurred:(error,reason)=>ui.toast(reason)
            onMediaStatusChanged:if(mediaStatus===MediaPlayer.EndOfMedia&&room.motion)room.motion=""
        }
        Row {
            visible:video.visible&&!room.hidden;y:stage.height-166;anchors.horizontalCenter:parent.horizontalCenter
            function time(ms){let n=Math.floor(ms/1000);return Math.floor(n/60)+":"+String(n%60).padStart(2,"0")}
            Btn {label:movie.playbackState===MediaPlayer.PlayingState?"Ⅱ":"▶";onHit:room.space()}
            Skid {width:Math.min(340,stage.width-360);from:0;to:Math.max(1,movie.duration);value:movie.position;onMoved:movie.position=value}
            Txt {height:28;text:parent.time(movie.position)+" / "+parent.time(movie.duration)}
            Btn {label:sound.muted?"×":"♫";onHit:sound.muted=!sound.muted}
            Skid {width:76;value:sound.volume;onMoved:sound.volume=value}
            Btn {label:movie.playbackRate+"×";onHit:movie.playbackRate=movie.playbackRate>=2?.5:movie.playbackRate+.5}
        }
        Txt {
            visible:room.pk && stage.width>640;anchors.horizontalCenter:parent.horizontalCenter;y:44
            text:ui.v.slots.length===1?ui.t("Enter 确认胜出","Enter to confirm"):
                ui.t("第 ","Round ")+ui.v.round+ui.t(" 轮    ← / →  选胜者     Ctrl+Z  撤回     Esc  暂停","   ← / →  Choose    Esc  Pause")
            color:ui.muted;font.pixelSize:12
        }
        Btn {x:12;y:40;icon:"chevronleft";tip:ui.t("返回网格","Back to grid")+"  "+ui.o.keys.grid;onHit:Studio.leave()}
        Txt {x:48;y:39;text:ui.cur.name||"";font.bold:true;width:room.pk?Math.max(80,parent.width/2-245):parent.width-340}
        Txt {x:48;y:56;text:(ui.v.index+1)+" / "+ui.st.visible;font.pixelSize:11;color:ui.muted}
        Btn {
            visible:ui.playing;anchors.horizontalCenter:parent.horizontalCenter;y:40;chip:true;color:ui.tile
            label:ui.t("Ⅱ  暂停播放   P","Ⅱ  Pause   P");onHit:ui.playing=false
        }
        Repeater {
            model:room.single?2:0
            Btn {required property int index;x:index?stage.width-54:14;y:stage.height/2-20;width:42;height:42;chip:true;color:"#bd212126";border.color:ui.line;icon:index?"chevronright":"chevronleft";tip:(index?ui.l("next")+"  "+ui.o.keys.next:ui.l("prev")+"  "+ui.o.keys.prev);onHit:Studio.step(index?1:-1)}
        }
        LiquidCapsule {
            id:stripBox;backdrop:stageBase;legibility:.78
            Component.onCompleted:stripIn.start()
            NumberAnimation {id:stripIn;target:stripBox;property:"scale";from:.95;to:1;duration:330;easing.type:Easing.OutBack}
            visible:ui.o.strip&&!room.hidden
            anchors.horizontalCenter:parent.horizontalCenter;y:stage.height-129
            height:64;width:Math.min(stage.width-30,room.burst?1000:Math.max(120,Studio.strip.length*68+52))
            Ico {x:20;y:25;width:14;visible:room.burst;icon:"stack"}
            Txt {x:39;height:64;visible:room.burst;text:(ui.cur.series==="AI"?"AI":ui.cur.series==="Bracket"?"包围":ui.cur.series==="Pixel Shift"?"偏移":ui.l("burst"))+"  "+(Studio.strip.indexOf(room.mid)+1)+"/"+Studio.strip.length;font.pixelSize:12}
            ListView {
                id:film;y:7;x:room.burst?132:24
                width:parent.width-x-(room.burst?actions.width+24:24);height:50
                boundsBehavior:Flickable.StopAtBounds
                WheelHandler {
                    onWheel:e=>{
                        film.contentX=Math.max(0,Math.min(film.contentWidth-film.width,film.contentX-(e.angleDelta.y||e.angleDelta.x)))
                        e.accepted=true
                    }
                }
                model:Studio.strip;orientation:ListView.Horizontal;clip:true;cacheBuffer:180
                onCountChanged:Qt.callLater(room.follow)
                delegate:Item {
                    required property int modelData
                    required property int index
                    width:68;height:50
                    RoundedImage {
                        anchors.centerIn:parent;width:63;height:46
                        Thumb {anchors.fill:parent;mid:modelData;edge:160;fillMode:Image.PreserveAspectCrop;clip:true}
                    }
                    Rectangle {anchors.fill:parent;color:"transparent";border.width:2;radius:8;border.color:modelData===room.mid?ui.blue:"transparent"}
                    Txt {x:3;y:29;text:ui.v.score[modelData]!==undefined?ui.v.score[modelData]+"%":"";font.bold:true}
                    MouseArea {anchors.fill:parent;onClicked:room.single?Studio.show(modelData):Studio.activate(ui.v.slots.indexOf(modelData))}
                }
            }
            Row {
                id:actions;visible:room.burst;anchors.right:parent.right;anchors.rightMargin:20;y:17;spacing:6
                Btn {icon:"focus";label:ui.l("best");color:ui.tile;onHit:Studio.sharpest()}
                Btn {label:ui.l("all");color:ui.tile;onHit:Studio.select(0,4)}
                Btn {id:liveBtn;visible:stage.width>890;label:"◎ "+ui.l("live");color:ui.tile;onHit:{let p=liveBtn.mapToItem(room,0,liveBtn.height+4);liveMenu.popup(p.x,p.y)}}
            }
        }
        Row {
            id:bottom;visible:!room.hidden;anchors.horizontalCenter:parent.horizontalCenter;y:parent.height-56;spacing:8
            property real reveal:0
            Component.onCompleted:reveal=1
            Behavior on reveal {NumberAnimation {duration:380;easing.type:Easing.OutBack;easing.overshoot:2}}
            scale:Math.min(1,(stage.width-16)/width)*(.91+.09*reveal)
            opacity:Math.min(1,reveal*2)
            LiquidCapsule {
                backdrop:stageBase;legibility:.80
                height:46;width:rating.width+22
                Row {
                    id:rating;anchors.centerIn:parent;spacing:4
                    Stars {rating:ui.cur.stars||0;size:28}
                    Btn {icon:"checkmark";label:ui.l("pick");tip:ui.l("pick")+"  "+ui.o.keys.pick;active:ui.cur.status==="pick";tone:"#65e5a2";onHit:ui.run(active?"clear":"pick")}
                    Btn {icon:"dismiss";label:ui.l("reject");tip:ui.l("reject")+"  "+ui.o.keys.reject;active:ui.cur.status==="reject";tone:"#ff8277";onHit:ui.run(active?"clear":"reject")}
                    Btn {icon:"tag";tip:ui.l("tags")+"  "+ui.o.keys.tags;onHit:ui.pop("tags")}
                }
            }
            LiquidCapsule {
                backdrop:stageBase;legibility:.80
                height:46;width:controls.width+20
                Row {
                    id:controls;anchors.centerIn:parent;spacing:4
                    Btn {icon:"list";tip:ui.t("按状态筛选","Filter by flag");onHit:ui.pop("selection")}
                    Btn {icon:"focus";tip:ui.l("af")+"  "+ui.o.keys.af;active:ui.showAF;onHit:ui.run("af")}
                    Btn {icon:"tune";tip:ui.t("峰值对焦","Focus peaking");active:ui.peaking;enabled:ui.gpu;onHit:ui.peaking=!ui.peaking}
                    Btn {icon:"eye";tip:ui.l("zoom")+"  "+ui.o.keys.zoom;active:room.pane?room.pane.nativePixels:false;onHit:room.zoom()}
                    Btn {icon:"grid";tip:ui.t("构图参考线","Composition guides");active:ui.guides;onHit:ui.guides=!ui.guides}
                    Repeater {
                        model:["filters","edit","rotate","compare"]
                        Btn {required property string modelData;required property int index;icon:["filter","exposure","rotate","compare"][index];label:stage.width>965&&index===1?ui.t("调色","Edit"):"";tip:ui.l(modelData)+"  "+(ui.o.keys[modelData]||"");active:index===3&&!room.single;onHit:ui.run(modelData)}
                    }
                    Btn {visible:!!ui.cur.live;label:"◎";onHit:Studio.playMotion(room.mid)}
                }
            }
            LiquidCapsule {
                backdrop:stageBase;legibility:.80
                visible:!room.single;height:46;width:extra.width+18
                Row {
                    id:extra;anchors.centerIn:parent
                    Btn {icon:"link";tip:ui.t("联动缩放与平移","Link zoom and pan");active:ui.linked;onHit:ui.linked=!ui.linked}
                    Btn {visible:!room.pk;label:ui.t("退出对比","Exit");active:true;onHit:Studio.show(room.mid)}
                    Btn {visible:room.pk&&ui.v.slots.length>1;label:ui.t("←  左胜","←  Left");color:ui.tile;onHit:Studio.chooseWinner(0)}
                    Btn {visible:room.pk&&ui.v.slots.length>1;label:ui.t("右胜  →","Right  →");color:ui.tile;onHit:Studio.chooseWinner(1)}
                    Btn {visible:room.pk&&ui.v.slots.length===1;label:ui.t("确认胜出 ↵","Confirm ↵");solid:true;onHit:Studio.confirmWinner()}
                }
            }
        }
    }
    Loader {width:300;anchors.right:parent.right;height:parent.height;source:"Inspector.qml";active:ui.o.info}
    Card {
        visible:!room.hidden;anchors.right:parent.right;anchors.rightMargin:12;y:38;height:35;width:row.width+12;radius:18;color:"#ee121217"
        Row {
            id:row;anchors.centerIn:parent
            Btn {visible:ui.gpu&&ui.o.hdr&&["Gain map","PQ","HLG"].includes(ui.cur.hdr);label:"HDR";height:30;tip:ui.t("在 HDR 屏幕预览原片","View original on an HDR display");onHit:Studio.openHdr()}
            Btn {chip:true;color:ui.tile;label:room.zoomText();tip:ui.t("点击切换适合窗口与 1:1 实际像素","Click to toggle fit / 1:1 actual pixels")+"  "+ui.o.keys.zoom;px:12;height:30;onHit:room.zoom()}
            Btn {icon:"search";tip:ui.l("palette")+"  "+ui.o.keys.palette;px:16;width:32;height:30;onHit:ui.pop("palette")}
            Btn {icon:"arrowupload";height:30;width:32;tip:ui.l("export")+"  "+ui.o.keys.export;onHit:ui.pop("export")}
            Btn {icon:"film";height:30;width:32;active:ui.o.strip;tip:ui.l("film")+"  "+ui.o.keys.film;onHit:ui.toggle("strip")}
            Btn {icon:"panel";height:30;width:32;active:ui.o.info;tip:ui.l("info")+"  "+ui.o.keys.info;onHit:ui.toggle("info")}
            Btn {icon:"more";height:30;width:32;tip:ui.t("更多：找回 RAW、预设、设置","More: Recover RAW, presets, settings");onHit:ui.pop("more")}
        }
    }
    // Live Photo 合成菜单：玻璃风浮层（替代系统原生 Menu）
    GlassMenu {
        id:liveMenu
        menuWidth:252
        items:[
            {text:"Apple Live Photo · JPEG + MOV"},
            {text:"Android Motion Photo · JPEG"}
        ]
        onTriggered:function(index){
            if(index===0)Studio.compose(true)
            else if(index===1)Studio.compose(false)
        }
    }
}
