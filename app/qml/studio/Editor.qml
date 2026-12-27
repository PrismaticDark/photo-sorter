import QtQuick
import QtQuick.Controls
import viewer
Item {
    id:editor
    property bool wall:ui.modal==="filters"
    Thumb {id:reference;visible:false;mid:wall?ui.v.mid:0;edge:512}
    property var draft:Object.assign({filter:"Original",light:0,curve:[0,64,128,192,255],rotation:0,crop:[0,0,1,1],angle:0},ui.cur.edits||{})
    function set(k,v){
        let copy=Object.assign({},draft)
        copy[k]=v;draft=copy
        ui.draft=wall?null:Object.assign({},draft,{crop:[0,0,1,1]})
    }
    Component.onCompleted:if(!wall)set("angle",draft.angle)
    Component.onDestruction:ui.draft=null
    property bool leveling:false
    Item {
        id:frame
        visible:!editor.wall
        property real aspect:draft.rotation%2?ui.cur.height/Math.max(1,ui.cur.width):ui.cur.width/Math.max(1,ui.cur.height)
        width:Math.min(editor.width-300,(editor.height-(ui.o.strip?218:145))*aspect)
        height:width/Math.max(.01,aspect)
        x:(editor.width-300-width)/2
        y:82+(editor.height-(ui.o.strip?218:145)-height)/2
        Rectangle {
            id:box
            x:draft.crop[0]*frame.width;y:draft.crop[1]*frame.height
            width:(draft.crop[2]-draft.crop[0])*frame.width;height:(draft.crop[3]-draft.crop[1])*frame.height
            color:"transparent";border.color:"white"
            Repeater {
                model:2
                Item {
                    required property int index
                    anchors.fill:parent
                    Rectangle {height:parent.height;width:1;x:parent.width*(index+1)/3;color:"#aaffffff"}
                    Rectangle {width:parent.width;height:1;y:parent.height*(index+1)/3;color:"#aaffffff"}
                }
            }
            Rectangle {height:frame.height;width:box.x;x:-width;y:-box.y;color:"#88000000"}
            Rectangle {height:frame.height;width:frame.width-box.x-box.width;x:box.width;y:-box.y;color:"#88000000"}
            Rectangle {width:box.width;height:box.y;y:-height;color:"#88000000"}
            Rectangle {width:box.width;height:frame.height-box.y-box.height;y:box.height;color:"#88000000"}
            Repeater {
                model:9
                MouseArea {
                    required property int index
                    property int col:index%3
                    property int row:Math.floor(index/3)
                    // 手柄必须完整落在图片框内：贴边时半截手柄落在遮罩上会被
                    // 当成「点击外部」直接关闭编辑器（左上角最明显）。
                    width:index===4?Math.max(1,box.width-24):24
                    height:index===4?Math.max(1,box.height-24):24
                    x:index===4?Math.max(0,(box.width-width)/2):col===0?0:col===2?box.width-width:Math.max(0,(box.width-width)/2)
                    y:index===4?Math.max(0,(box.height-height)/2):row===0?0:row===2?box.height-height:Math.max(0,(box.height-height)/2)
                    z:5
                    preventStealing:true
                    cursorShape:index===4?Qt.SizeAllCursor:row===1?Qt.SizeHorCursor:col===1?Qt.SizeVerCursor:row===col?Qt.SizeFDiagCursor:Qt.SizeBDiagCursor
                    Rectangle {
                        visible:index!==4
                        width:10;height:10;radius:3;color:"#26000000";border.color:"white";border.width:1.5
                        x:col===0?4:col===2?parent.width-width-4:parent.width/2-width/2
                        y:row===0?4:row===2?parent.height-height-4:parent.height/2-height/2
                    }
                    property var start
                    property var initial
                    onPressed:m=>{start=mapToItem(frame,m.x,m.y);initial=draft.crop.slice()}
                    onPositionChanged:m=>{
                        if(!pressed)return
                        let p=mapToItem(frame,m.x,m.y),dx=(p.x-start.x)/frame.width,dy=(p.y-start.y)/frame.height,c=initial.slice()
                        if(index===4){
                            dx=Math.max(-c[0],Math.min(1-c[2],dx));dy=Math.max(-c[1],Math.min(1-c[3],dy))
                            c=[c[0]+dx,c[1]+dy,c[2]+dx,c[3]+dy]
                        } else {
                            if(col===0)c[0]=Math.max(0,Math.min(c[2]-.03,c[0]+dx))
                            if(col===2)c[2]=Math.min(1,Math.max(c[0]+.03,c[2]+dx))
                            if(row===0)c[1]=Math.max(0,Math.min(c[3]-.03,c[1]+dy))
                            if(row===2)c[3]=Math.min(1,Math.max(c[1]+.03,c[3]+dy))
                        }
                        editor.set("crop",c)
                    }
                }
            }
        }
        MouseArea {
            anchors.fill:parent;enabled:editor.leveling;cursorShape:Qt.CrossCursor
            property point start
            onPressed:m=>start=Qt.point(m.x,m.y)
            Rectangle {
                visible:parent.pressed;x:parent.start.x;y:parent.start.y;height:2;color:"#ffcf24"
                width:Math.hypot(parent.mouseX-x,parent.mouseY-y)
                transformOrigin:Item.Left;rotation:Math.atan2(parent.mouseY-y,parent.mouseX-x)*180/Math.PI
            }
            onReleased:m=>{
                let a=Math.atan2(m.y-start.y,m.x-start.x)*180/Math.PI
                if(Math.hypot(m.y-start.y,m.x-start.x)>15)editor.set("angle",Math.max(-45,Math.min(45,draft.angle-((a+225)%90-45))))
                editor.leveling=false
            }
        }
    }
    Btn {visible:!wall;x:(parent.width-width-300)/2;y:32;label:leveling?ui.t("沿水平线拖动","Trace horizon"):ui.t("水平仪","Level");active:leveling;color:ui.tile;onHit:editor.leveling=!editor.leveling}
    Rectangle {anchors.fill:parent;visible:wall;color:"#f50c0c10"}
    Card {
        visible:wall;width:parent.width-60;height:parent.height-78;x:30;y:52
        Txt{x:18;y:16;text:ui.l("wall");font.bold:true;font.pixelSize:17}
        Btn {x:parent.width-182;y:10;label:ui.l("import");onHit:ui.settings(5)}
        Btn {x:parent.width-44;y:10;icon:"dismiss";onHit:ui.leaveOverlay()}
        GridView {
            x:14;y:54;width:parent.width-28;height:parent.height-65;clip:true
            model:ui.o.looks||[];cellWidth:Math.floor(width/4);cellHeight:cellWidth*0.72+40
            delegate: Rectangle {
                required property string modelData
                readonly property bool current: modelData===(((ui.cur.edits||{}).filter)||"Original")
                width:GridView.view.cellWidth-8;height:GridView.view.cellHeight-8
                color:current||hover.containsMouse?ui.tint:ui.tile;radius:10
                border.width:current?2:0;border.color:ui.blue
                Image {visible:!ui.gpu;x:6;y:6;width:parent.width-12;height:parent.height-38;fillMode:Image.PreserveAspectFit;source:Studio.wall[modelData]||""}
                Grade {
                    visible:ui.gpu
                    source:reference
                    settings:Object.assign({},editor.draft,{filter:modelData})
                    lookup:Studio.atlases[modelData]||{}
                    aspect:settings.rotation%2?ui.cur.height/Math.max(1,ui.cur.width):ui.cur.width/Math.max(1,ui.cur.height)
                    property real shape:aspect*(bounds[2]-bounds[0])/(bounds[3]-bounds[1])
                    width:Math.min(parent.width-12,(parent.height-38)*shape)
                    height:width/Math.max(.01,shape);x:(parent.width-width)/2;y:(parent.height-32-height)/2
                }
                Txt {anchors.horizontalCenter:parent.horizontalCenter;y:parent.height-26;text:(parent.current?"✓ ":"")+modelData;font.bold:parent.current;color:parent.current?ui.blue:ui.ink}
                MouseArea {id:hover;anchors.fill:parent;hoverEnabled:true;onClicked:{Studio.setLook(modelData);ui.leaveOverlay()}}
            }
        }
    }
    Card {
        visible:!wall;width:300;height:parent.height;anchors.right:parent.right;radius:0
        MouseArea {anchors.fill:parent}
        Txt {x:18;y:24;text:ui.l("edit");font.bold:true;font.pixelSize:15}
        Btn {x:251;y:20;icon:"dismiss";onHit:ui.leaveOverlay()}
        Column {
            x:18;y:75;width:264;spacing:9
            Repeater {
                model:["light","angle"]
                Row {
                    required property string modelData
                    Txt {width:55;height:26;text:ui.l(modelData)}
                    Skid {width:151;from:-to;to:modelData==="light"?4:25;stepSize:.05;value:draft[modelData];onMoved:editor.set(modelData,value)}
                    Txt {height:26;text:draft[modelData].toFixed(2);color:ui.muted}
                }
            }
            Txt {text:ui.l("curve");color:ui.muted}
            Rectangle {
                width:264;height:120;color:"#09090a";radius:8
                Canvas {
                    anchors.fill:parent
                    property var values:editor.draft.curve
                    onValuesChanged:requestPaint()
                    onPaint:{
                        let c=getContext("2d");c.reset();c.strokeStyle="#303036"
                        for(let i=1;i<4;i++){c.beginPath();c.moveTo(i*width/4,0);c.lineTo(i*width/4,height);c.stroke()}
                        c.strokeStyle="#eeeeef";c.lineWidth=2;c.beginPath()
                        for(let j=0;j<=4;j++)c.lineTo(j*width/4,height*(1-values[j]/255))
                        c.stroke()
                    }
                }
                Repeater {
                    model:5
                    Rectangle {required property int index;width:9;height:9;radius:5;color:ui.blue;x:parent.width*index/4-4;y:parent.height*(1-draft.curve[index]/255)-4}
                }
                MouseArea {
                    anchors.fill:parent;property int point
                    onPressed:e=>{point=Math.round(4*e.x/width);change(e.y)}
                    onPositionChanged:e=>{if(pressed)change(e.y)}
                    function change(y){let c=draft.curve.slice();c[point]=Math.round(255*Math.max(0,Math.min(1,1-y/height)));editor.set("curve",c)}
                }
            }
            Txt {text:ui.l("crop");color:ui.muted}
            Repeater {
                model:["←","↑","→","↓"]
                Row {
                    required property int index
                    required property string modelData
                    Txt {text:modelData;width:28;height:26}
                    Skid {width:183;from:index<2?0:draft.crop[index-2]+.02;to:index<2?draft.crop[index+2]-.02:1;stepSize:.005;value:draft.crop[index];onMoved:{let c=draft.crop.slice();c[index]=value;editor.set("crop",c)}}
                    Txt {text:Math.round(draft.crop[index]*100)+"%";height:26}
                }
            }
            Txt {
                width:264;wrapMode:Text.Wrap;color:ui.muted;font.pixelSize:11
                text:ui.t("保存只写入本地图库记录（裁剪、曝光、曲线），不会改动原文件；未保存直接关闭会放弃本次调整。","Save writes crop, exposure and curve to the local library record only — originals are not modified. Closing without saving discards these edits.")
            }
            Row {
                Btn {icon:"rotate";label:ui.l("rotate");onHit:editor.set("rotation",(draft.rotation+1)%4)}
                Btn {label:ui.t("重置","Reset");onHit:{draft={filter:"Original",light:0,curve:[0,64,128,192,255],rotation:0,crop:[0,0,1,1],angle:0};editor.set("angle",0)}}
                Btn {solid:true;label:ui.l("save");onHit:{Studio.edits(draft,true);ui.leaveOverlay()}}
            }
        }
    }
}
