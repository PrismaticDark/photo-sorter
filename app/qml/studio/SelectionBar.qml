import QtQuick
import QtQuick.Controls
import glass

ActionDock {
    id:dock
    readonly property bool selected:ui.st.selected>0
    readonly property string currentFlag: selected ? (ui.st.selectedFlag || "") : (ui.cur.status || "")
    readonly property bool wide:width>935
    Row {
        opacity: dock.inkIn
        transform: Translate { x: 26 * (1 - dock.inkIn) }
        visible:dock.selected;x:12;y:12;spacing:4
        PillButton {icon:"dismiss";glyph:15;tip:ui.t("取消选择","Deselect")+"   Esc";onHit:Studio.select(0,0)}
        Txt {
            id: selectedCount
            layer.enabled: !!dock.liquidTexture
            layer.effect: LiquidInk { subject: selectedCount; host: dock; role: 3 }
            text:ui.t("已选 ","Selected ")+ui.st.selected+ui.t(" 张","")
            color:ui.blue;font.bold:true;height:32
        }
        PillButton {visible:dock.wide;label:ui.l("all");tone:ui.ink;onHit:Studio.select(0,3)}
    }
    Column {
        id: fileInfo
        opacity: dock.inkIn
        layer.enabled: !!dock.liquidTexture
        layer.effect: LiquidInk { subject: fileInfo; host: dock; role: 0 }
        visible:!dock.selected;x:16;anchors.verticalCenter:parent.verticalCenter;width:Math.max(1,commands.x-x-8);spacing:2
        Txt {
            width:parent.width;elide:Text.ElideMiddle;height:21;font.bold:true
            text:ui.st.hiddenSelected?ui.t("筛选外保留 ","Outside filters · ")+ui.st.hiddenSelected+ui.t(" 张"," photos")
                :ui.t("当前  ","Current  ")+(ui.cur.name||"")
        }
        Txt {
            visible:ui.o.hints;height:16;width:parent.width;color:ui.ink;font.pixelSize:11
            text:ui.st.hiddenSelected?ui.t("仅对当前结果操作","Only visible results are affected"):ui.t("单击选中，双击或 Enter 打开","Click to select · Double-click or Enter to open")
        }
    }
    Row {
        id:commands;anchors.right:parent.right;anchors.rightMargin:16;y:12;spacing:dock.wide?6:3
        opacity: dock.inkIn
        transform: Translate { x: -26 * (1 - dock.inkIn) }
        visible:!!ui.st.focus
        PillButton {
            icon:"eye";label:dock.wide?ui.t("打开","Open"):"";glyph:16
            tip:ui.t("打开当前照片","Open current photo")+"   Enter";onHit:ui.run("enter")
        }
        Rectangle {width:1;height:20;y:6;color:ui.line}
        Stars {
            emptyTone:ui.ink
            y:(32-size)/2;size:dock.wide?28:24
            multiple:ui.st.selected>1;rating:dock.selected?ui.st.rating:ui.cur.stars||0
        }
        PillButton {
            visible:dock.selected;label:"0";width:25;px:12;tone:ui.ink
            tip:ui.l("star0")+"   "+ui.o.keys.star0;onHit:ui.run("star0")
        }
        Rectangle {width:1;height:20;y:6;color:ui.line}
        FlagButton {
            flag:"pick";active:dock.currentFlag===flag
            label:ui.l("pick")+(dock.wide&&ui.o.hints?"  "+ui.o.keys.pick:"");px:12;glyph:15;bold:true
            tip:ui.l("pick")+"   "+ui.o.keys.pick;onHit:ui.run("pick")
        }
        FlagButton {
            flag:"reject";active:dock.currentFlag===flag
            label:ui.l("reject")+(dock.wide&&ui.o.hints?"  "+ui.o.keys.reject:"");px:12;glyph:14;bold:true
            tip:ui.l("reject")+"   "+ui.o.keys.reject;onHit:ui.run("reject")
        }
        PillButton {icon:"unmarked";tip:ui.l("clear")+"   "+ui.o.keys.clear;onHit:ui.run("clear")}
        PillButton {icon:"tag";label:dock.wide?ui.l("tags"):"";tip:ui.l("tags")+"   "+ui.o.keys.tags;onHit:ui.pop("tags",this)}
        PillButton {objectName:"gridRotate";visible:dock.selected;icon:"rotate";tip:ui.l("rotate")+"   "+ui.o.keys.rotate;onHit:ui.run("rotate")}
        PillButton {visible:dock.selected;icon:"tune";tip:ui.l("paste")+"   "+ui.o.keys.paste;onHit:ui.run("paste")}
        PillButton {visible:ui.st.selected>1;icon:"compare";label:dock.wide?(ui.st.selected>4?ui.t("淘汰赛","Playoff"):ui.l("compare")):"";tip:ui.l("compare")+"   "+ui.o.keys.compare;onHit:ui.run("compare")}
    }
    PillButton {
        opacity: dock.inkIn
        visible:ui.st.hiddenSelected>0&&!ui.st.selected&&!ui.st.focus
        anchors.verticalCenter:parent.verticalCenter;anchors.right:parent.right;anchors.rightMargin:16
        label:ui.t("取消全部选择","Deselect all");onHit:Studio.select(0,0)
    }
}
