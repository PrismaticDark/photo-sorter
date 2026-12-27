import QtQuick
import QtQuick.Controls
import "Words.js" as Words
Rectangle {
    id: info
    color:"#121216"
    property var p:ui.cur
    property var hist:Studio.histogram
    function value(key,group){
        if(ui.o.hidden.includes(group+"."+key))return ""
        let e=p.edits||{}
        switch(key){
        case "folder":return p.folder||""
        case "date":return p.shotTime?Qt.formatDateTime(new Date(p.shotTime*1000),"yyyy-MM-dd hh:mm:ss.zzz"):""
        case "dimensions":return p.width?p.width+" × "+p.height:""
        case "bytes":return p.size>1048576?(p.size/1048576).toFixed(2)+" MB":p.size?Math.ceil(p.size/1024)+" KB":""
        case "duration":return p.duration?p.duration.toFixed(1)+" s":""
        case "hdr":return p.hdr==="SDR"?"":p.hdr
        case "aspect":return p.height?(p.width/p.height).toFixed(3):""
        case "angle":return e.angle?e.angle+"°":""
        case "rotation":return e.rotation?(90*e.rotation)+"°":""
        case "crop":return e.crop?e.crop.map(n=>Math.round(n*100)+"%").join("  "):""
        default:return p[key]||""
        }
    }
    Rectangle {width:1;height:parent.height;color:ui.line}
    Txt {x:14;y:91;width:parent.width-54;font.bold:true;font.pixelSize:14;text:info.p.name||""}
    Btn {x:264;y:86;icon:"tune";glyph:14;onHit:ui.settings(3)}
    Flickable {
        x:14;y:126;width:parent.width-28;height:parent.height-y;clip:true;contentHeight:col.height+20
        boundsBehavior:Flickable.StopAtBounds
        Column {
            id:col;width:parent.width;spacing:11
            Repeater {
                model:ui.o.modules
                Column {
                    id:section
                    required property string modelData
                    property string group:modelData
                    property var entries:ui.o.fields[group].filter(k=>!!info.value(k,group))
                    width:col.width;spacing:6
                    visible:!ui.o.hidden.includes(group)&&(group==="hist"||group==="tags"||entries.length)
                    Item {
                        visible:group==="hist";width:parent.width;height:19
                        Txt {height:parent.height;font.bold:true;text:ui.t("RGB 直方图","RGB histogram");font.pixelSize:12}
                        Txt {
                            anchors.right:parent.right;height:parent.height;font.pixelSize:11;color:"#ffcf60"
                            visible:!ui.o.hidden.includes("hist.clipping")
                            text:[info.hist.low?ui.t("暗部溢出","Shadows"):"",
                                  info.hist.high?ui.t("高光溢出","Highlights"):""].filter(Boolean).join("  ·  ")
                        }
                    }
                    Rectangle {
                        visible:group==="hist";width:parent.width;height:83;radius:10;color:"#09090b";border.color:"#222228"
                        Canvas {
                            id:plot;anchors.fill:parent;anchors.margins:4
                            property var bins:info.hist.bins||[]
                            onBinsChanged:requestPaint()
                            onPaint:{
                                let c=getContext("2d");c.reset()
                                if(!bins.length)return
                                c.globalCompositeOperation="lighter"
                                for(let k=0;k<3;k++){
                                    c.fillStyle=["#c93732","#27b957","#207dec"][k]
                                    c.beginPath();c.moveTo(0,height)
                                    for(let i=0;i<256;i++)c.lineTo(i*width/255,height*(1-bins[k][i]))
                                    c.lineTo(width,height);c.closePath();c.fill()
                                }
                            }
                        }
                        Repeater {
                            model:ui.o.hidden.includes("hist.clipping")?0:2
                            Rectangle {required property int index;width:8;height:8;radius:3;x:index?parent.width-15:7;y:7;color:(index?info.hist.high:info.hist.low)?"#ffda16":"#303036"}
                        }
                    }
                    Item {
                        visible:group!=="hist";width:parent.width;height:21
                        Txt {height:parent.height;font.bold:true;color:ui.muted;font.pixelSize:11;text:Words.moduleName(group,ui.o.english)}
                        Btn {visible:group==="tags";anchors.right:parent.right;label:"＋ "+ui.l("manage");height:22;tone:ui.muted;px:11;onHit:ui.pop("tags")}
                    }
                    Flow {
                        visible:group==="tags"&&!!(info.p.tags||[]).length;width:parent.width;spacing:4
                        Repeater {
                            model:info.p.tags||[]
                            Btn {
                                required property string modelData
                                property var tag:ui.o.tags[modelData]||{}
                                color:ui.tile;label:"    "+(tag.name||"");chip:true
                                Rectangle {x:10;anchors.verticalCenter:parent.verticalCenter;width:8;height:8;radius:4;color:parent.tag.color||ui.ink}
                                onHit:Studio.tag(modelData)
                            }
                        }
                    }
                    Rectangle {
                        visible:!["hist","tags"].includes(group);width:parent.width;height:rows.height+2
                        color:"#1c1c21";radius:12;border.color:"#2c2c32"
                        Column {
                            id:rows;width:parent.width
                            Repeater {
                                model:section.entries
                                Item {
                                    required property string modelData
                                    required property int index
                                    width:rows.width;height:Math.max(48,val.implicitHeight+29)
                                    Rectangle {width:parent.width-16;x:8;height:1;color:ui.line;visible:index>0}
                                    Txt {x:11;y:7;text:modelData==="folder"?ui.t("位置","Location"):ui.l(modelData);color:ui.muted;font.pixelSize:11}
                                    Txt {id:val;x:11;y:23;width:parent.width-22;text:info.value(modelData,section.group)||"";wrapMode:Text.Wrap}
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
