import QtQuick
import glass
import QtQuick.Controls
Rectangle {
    id: side
    property var stats: ui.st.stats||{}
    property int total: stats.total||0
    readonly property int libraryCount: ui.nav.libraryTotal || total
    property int selected: stats.pick||0
    property int rejected: stats.reject||0
    property int marked: selected+rejected
    property string pctText: total?(100*marked/total).toFixed(1)+"%":"0.0%"
    property bool expanded: false
    readonly property bool filtered: {
        let f=(ui.st&&ui.st.filters)||{}
        return Object.keys(f).some(k=>Array.isArray(f[k])?f[k].length>0:!!f[k])
    }
    readonly property int matchedCount: (ui.st&&ui.st.visible)||0
    color:ui.rail
    Rectangle {x:parent.width-1;width:1;height:parent.height;color:ui.line}
    component Line: Rectangle {
        property string label
        property string count: ""
        property string icon
        property string dot
        property int pad: 10
        property bool chosen: false
        property color hue: chosen?ui.blue:ui.ink
        signal hit()
        width: side.width-20;height:33;radius:10;x:10
        color:chosen?ui.tint:hov.containsMouse?ui.hover:"transparent"
        // 不做背景色过渡，避免深色切换瞬间深色文字/浅色文字与旧底色叠在一起。
        PressMotion { id: rowPress; down: hov.pressed; strength: .038 }
        scale: rowPress.scale
        Ico {x:parent.pad;width:13;icon:parent.icon;tint:parent.hue; anchors.verticalCenter:parent.verticalCenter}
        Rectangle {x:parent.pad+2;y:(parent.height-height)/2;width:8;height:8;radius:4;color:parent.dot||"transparent";border.color:parent.dot?Qt.alpha(ui.ink,.16):"transparent"}
        Txt {x:parent.pad+22;width:Math.max(1,parent.width-x-Math.max(36,countLabel.width+14));height:parent.height;color:parent.hue;font.bold:parent.chosen;text:parent.label}
        Txt {id:countLabel;anchors.right:parent.right;anchors.rightMargin:9;height:parent.height;color:parent.chosen?ui.blue:ui.muted;text:parent.count;font.pixelSize:12}
        MouseArea {id:hov;anchors.fill:parent;hoverEnabled:true;cursorShape:Qt.PointingHandCursor;onClicked:{ui.focusStage();parent.hit()}}
    }
    component Heading: Txt {x:16;height:31;font.bold:true;font.pixelSize:12;color:ui.muted}
    Btn {
        x:12;y:14;width:parent.width-62;height:32;icon:"openfolder";label:ui.l("folder")
        tone:ui.blue;color:ui.tint;bold:true;tip:ui.o.keys.folder;onHit:Studio.choose(false)
    }
    Btn {x:parent.width-44;y:14;icon:"image";tip:ui.l("file")+"   "+ui.o.keys.file;onHit:Studio.choose(true)}
    Rectangle {
        x:12;y:60;width:parent.width-24;height:64;radius:9;color:reviewHit.containsMouse?ui.hover:ui.tile
        PressMotion { id: reviewPress; down: reviewHit.pressed; strength: .035 }
        scale: reviewPress.scale
        Txt {x:10;y:7;height:20;text:ui.t("核对全部标记","Review all flags");font.bold:true;font.pixelSize:12}
        Ico {anchors.right:parent.right;anchors.rightMargin:10;y:10;icon:"checklist";width:15;tint:ui.blue}
        Txt {x:10;y:27;height:17;width:parent.width-20;text:side.marked+" / "+side.total+"    ·    "+side.pctText;color:ui.muted;font.pixelSize:11}
        Rectangle {
            x:10;y:49;width:parent.width-20;height:4;radius:2;color:ui.dark?"#414752":"#d4dce8"
            Rectangle {id:green;width:parent.width*side.selected/Math.max(side.total,1);height:4;color:ui.success;radius:2}
            Rectangle {x:green.width;width:parent.width*side.rejected/Math.max(side.total,1);height:4;color:ui.danger;radius:2}
        }
        MouseArea {id:reviewHit;anchors.fill:parent;enabled:!App.mediaModel.loading;hoverEnabled:true;cursorShape:Qt.PointingHandCursor
            onClicked:ui.run("review");ToolTip.visible:containsMouse;ToolTip.delay:500;ToolTip.text:ui.l("review")+"  "+ui.o.keys.review}
    }
    Flickable {
        y:132;width:parent.width;height:parent.height-y-47;clip:true;contentHeight:sections.height+14;boundsBehavior:Flickable.StopAtBounds
        ScrollBar.vertical:ScrollBar{}
        Column {
            id:sections;width:parent.width;spacing:1
            Repeater {
                model:ui.o.rounds?["total","pick","unmarked","reject","new","pending"]:["total","pick","unmarked","reject"]
                Line {
                    required property string modelData
                    required property int index
                    label:ui.l(modelData);count:String(side.stats[modelData]||0)
                    chosen:(ui.st.filters.status||"total")===modelData
                    icon:index===0?"grid":""
                    dot:["","#2dca50","#bcbec4","#ff3b30","#0a84ff","#ffad16"][index]
                    onHit:Studio.filter("status",index?modelData:"")
                    Btn {visible:index>3;anchors.right:parent.right;anchors.rightMargin:38;icon:"play";glyph:12;height:27;onHit:ui.run(index===4?"first":"second")}
                }
            }
            Heading{text:ui.t("星级","Ratings")}
            Grid {
                x:12;columns:4;spacing:4
                Repeater {
                    model:7
                    Btn {
                        required property int index
                        width:(side.width-42)/4;height:28;chip:true
                        label:index?(index-1)+"★":ui.t("全部","All")
                        solid:index?(ui.st.filters.stars||[]).includes(index-1):!ui.st.filters.stars
                        tone:solid?"white":ui.muted;color:solid?ui.solidBlue:ui.tile
                        px:12;onHit:Studio.filter("stars",index?index-1:null)
                    }
                }
            }
            Item {width:1;height:6}
            Heading{text:ui.t("文件夹","Folders");width:side.width-28
                Btn {visible:ui.o.flat;anchors.right:parent.right;label:ui.t("返回树状","Tree view");tone:ui.blue;px:11;onHit:ui.opt("flat",false)}
            }
            Line {label:ui.nav.name||ui.l("library");pad:22;icon:"folder";chosen:ui.nav.folder===ui.nav.root;count:String(side.libraryCount);onHit:Studio.navigate(ui.nav.root)}
            Repeater {
                model:ui.nav.tree
                Line {required property var modelData;label:modelData.name;count:String(modelData.mediaTotal);icon:"folder";pad:Math.min(80,22+12*modelData.depth);chosen:ui.nav.folder===modelData.path;onHit:Studio.navigate(modelData.path)
                    Btn {visible:modelData.hasChildren;x:parent.pad-22;width:22;height:28;icon:modelData.opened?"chevrondown":"chevronright";glyph:11;onHit:Studio.expand(modelData.path,!modelData.opened)}
                }
            }
            Heading{text:ui.l("tags")}
            Repeater {
                model:Object.keys(ui.o.tags)
                Line {required property string modelData;property var tag:ui.o.tags[modelData]||{};dot:tag.color||"";label:tag.name||"";count:String(ui.st.counts[modelData]||0);chosen:(ui.st.filters.tags||[]).includes(modelData);onHit:Studio.filter("tags",modelData)}
            }
            Btn {x:8;label:"＋  "+ui.l("addTag");tone:ui.muted;px:12;onHit:ui.pop("tags",this)}
            Heading {
                text:ui.t("参数与机型","Metadata");width:side.width-26
                Btn {anchors.right:parent.right;label:side.expanded?ui.t("收起","Less"):ui.t("显示全部","More");tone:ui.blue;px:11;onHit:side.expanded=!side.expanded}
            }
            Repeater {
                model:Object.keys(ui.st.facets||{}).sort((a,b)=>a==="camera"?-1:b==="camera"?1:0)
                Column {
                    required property string modelData
                    property string field:modelData
                    Heading{text:ui.l(parent.field);height:23}
                    Repeater {
                        model: (ui.st.facets[field]||[]).slice(0,side.expanded?10000:4)
                        Line {
                            required property var modelData
                            label:modelData.label;count:String(modelData.count);icon:field==="camera"?"camera":""
                            pad:field==="camera"?10:0
                            chosen:(ui.st.filters[field]||[]).includes(modelData.label)
                            onHit:Studio.filter(field,modelData.label)
                        }
                    }
                }
            }
        }
    }
    Rectangle {width:parent.width;y:parent.height-47;height:1;color:ui.line}
    Row {
        x:6;y:parent.height-39
        Btn {width:(side.width-12)/2;label:ui.l("palette");tone:ui.muted;px:12;onHit:ui.pop("palette",this)}
        Btn {width:(side.width-12)/2;label:ui.l("settings");tone:ui.muted;icon:"settings";glyph:14;px:12;onHit:ui.settings(0,this)}
    }
}
