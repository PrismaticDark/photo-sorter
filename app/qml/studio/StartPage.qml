import QtQuick
import glass
import QtQuick.Controls

Item {
    Row {
        anchors.right:parent.right;anchors.rightMargin:ui.pageMargin;y:16;spacing:6
        Btn {icon:"settings";label:ui.l("settings");onHit:ui.settings(0,this)}
    }
    Column {
        width:Math.min(690,parent.width-96);anchors.centerIn:parent;spacing:24
        Card {
            width:parent.width;height:382;radius:22;color:ui.panel;border.color:ui.outline
            Column {
                anchors.centerIn:parent;spacing:14
                Item {
                    width:200;height:104;anchors.horizontalCenter:parent.horizontalCenter
                    Repeater {
                        model:3
                        Rectangle {
                            required property int index
                            width:80;height:86;radius:10
                            x:14+index*46;y:index===1?0:11;rotation:(index-1)*13;z:index===1?1:0
                            transform: Rotation {
                                origin.x: 40; origin.y: 86
                                angle: (1 - index) * 28 * (1 - start.value)
                            }
                            color:ui.panel;border.color:ui.line
                            Rectangle {
                                x:5;y:5;width:70;height:62;radius:6;clip:true
                                gradient:Gradient {
                                    GradientStop {position:0;color:["#e9ad95","#6699ed","#86bcb5"][index]}
                                    GradientStop {position:1;color:["#ffdfb1","#d3eaff","#d9efe5"][index]}
                                }
                                Rectangle {x:40;y:10;width:15;height:15;radius:8;color:"#fcf1c6"}
                                Rectangle {x:-16;y:36;width:72;height:52;radius:26;rotation:22;color:["#be7566","#3a75d4","#42877c"][index]}
                                Rectangle {x:24;y:39;width:70;height:48;radius:24;rotation:-18;color:["#874f46","#214e9a","#23564e"][index]}
                            }
                            Rectangle {x:7;y:73;width:37;height:4;radius:2;color:ui.line}
                            Ico {x:60;y:70;width:11;icon:"checkmark";tint:ui.blue;visible:index===1}
                        }
                    }
                }
                Txt {anchors.horizontalCenter:parent.horizontalCenter;text:ui.t("开始选片","Start reviewing photos");font.pixelSize:25;font.bold:true}
                Txt {
                    anchors.horizontalCenter:parent.horizontalCenter
                    text:ui.t("把照片、视频或文件夹拖到窗口中","Drop photos, videos or a folder anywhere in this window")
                    color:ui.muted;font.pixelSize:14
                }
                Item {width:1;height:1}
                Row {
                    spacing:12;anchors.horizontalCenter:parent.horizontalCenter
                    Btn {height:42;width:168;icon:"openfolder";label:ui.l("folder");solid:true;tip:ui.o.keys.folder;onHit:Studio.choose(false)}
                    Btn {height:42;width:146;icon:"image";label:ui.l("file");color:ui.tile;tip:ui.o.keys.file;onHit:Studio.choose(true)}
                }
            }
        }
        Row {
            anchors.horizontalCenter:parent.horizontalCenter;spacing:22
            Repeater {
                model:["folder","file","palette","shortcuts"]
                Row {
                    required property string modelData
                    spacing:7
                    Rectangle {
                        height:23;width:key.implicitWidth+14;color:ui.panel;radius:5;border.color:ui.line
                        Txt {id:key;anchors.centerIn:parent;text:ui.o.keys[modelData];font.pixelSize:11}
                    }
                    Txt {height:23;text:ui.l(modelData);color:ui.muted;font.pixelSize:12}
                    HoverHandler {cursorShape:Qt.PointingHandCursor}
                    PressMotion { id: hintPress; down: hintTap.pressed }
                    scale: hintPress.scale
                    TapHandler {id:hintTap;onTapped:ui.run(modelData)}
                }
            }
        }
    }
}
