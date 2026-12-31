import QtQuick
import QtQuick.Controls
import viewer
import glass
Item {
    id:editor
    readonly property bool wall: overlay.kind === "filters"
    readonly property var defaults: ({ filter: "Original", light: 0, curve: [0,64,128,192,255], rotation: 0, crop: [0,0,1,1], angle: 0 })
    readonly property var original: Object.assign({}, defaults, ui.cur.edits || {})
    property var draft: Object.assign({}, original)
    readonly property bool dirty: Object.keys(defaults).some(k => JSON.stringify(original[k]) !== JSON.stringify(draft[k]))
    property bool confirming: false
    property string destination: ""
    property bool leveling: false
    function set(k, v) {
        let copy = Object.assign({}, draft)
        copy[k] = v
        draft = copy
        ui.draft = wall ? null : Object.assign({}, draft, {crop: [0,0,1,1]})
    }
    function save() {
        if (dirty) Studio.edits(draft, true)
        finish()
    }
    function finish() {
        if (destination) ui.pop(destination)
        else ui.leaveOverlay()
    }
    function requestClose(next) {
        if (confirming) { confirming = false; destination = ""; return }
        if (leveling && !next) { leveling = false; return }
        destination = next || ""
        if (dirty) { confirming = true; continueEditing.forceActiveFocus() }
        else finish()
    }
    Component.onCompleted: {
        if (!wall) set("angle", draft.angle)
        else filters.forceActiveFocus()
    }
    Shortcut {
        sequence: "Ctrl+S"
        enabled: ui.modal === "edit" && !editor.confirming
        onActivated: editor.save()
    }
    Item {
        id:frame
        visible:!editor.wall && !!ui.cur.width && !!ui.cur.height
        enabled: !editor.confirming
        property real aspect:draft.rotation%2?ui.cur.height/Math.max(1,ui.cur.width):ui.cur.width/Math.max(1,ui.cur.height)
        width:Math.min(editor.width-300,(editor.height-149)*aspect)
        height:width/Math.max(.01,aspect)
        x:(editor.width-300-width)/2
        y:86+(editor.height-149-height)/2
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
                    // Keep the full handle inside the photograph, including at its boundaries.
                    width:index===4?Math.max(1,box.width-48):24
                    height:index===4?Math.max(1,box.height-48):24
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
                            if(col===0)c[0]=Math.max(0,Math.min(c[2]-.02,c[0]+dx))
                            if(col===2)c[2]=Math.min(1,Math.max(c[0]+.02,c[2]+dx))
                            if(row===0)c[1]=Math.max(0,Math.min(c[3]-.02,c[1]+dy))
                            if(row===2)c[3]=Math.min(1,Math.max(c[1]+.02,c[3]+dy))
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
    Rectangle {anchors.fill:parent;visible:wall;color:"#f50c0c10"}
    Card {
        id: wallCard
        scale: .948 + .052 * overlay.progress
        transform: Translate { y: 36 * (1 - overlay.progress) }
        visible: editor.wall
        width: parent.width-48; height: parent.height-70; x:24; y:46
        readonly property string chosen: filters.model[filters.currentIndex] || "Original"
        readonly property string shown: compareMouse.pressed ? "Original" : chosen
        function title(name) {
            const names = {"Original":"无滤镜","Chrome":"经典正片","Warm Film":"暖调胶片",
                           "Nordic":"北欧冷调","Mono":"黑白","Faded":"褪色","Velvia":"鲜艳"}
            return ui.t(names[name] || name, name)
        }
        Txt { x:20; height:56; text:ui.l("wall")+"   /   "+wallCard.title(wallCard.shown); font.bold:true; font.pixelSize:17 }
        Btn {
            anchors.right: parent.right; anchors.rightMargin: 56; y: 12
            icon: "add"; label: ui.l("import"); onHit: Studio.importLook()
        }
        Btn {x:parent.width-44;y:12;icon:"dismiss";tip:ui.t("关闭","Close")+"  Esc";onHit:ui.leaveOverlay()}
        Rectangle {
            id: preview
            x:18; y:58; width: Math.round((parent.width-48)*.56); height:parent.height-y-68
            radius:10; color:"#101114"
            Image {
                id: largeLook
                objectName: "largeLook"
                anchors.fill:parent; anchors.margins:8
                fillMode:Image.PreserveAspectFit; smooth:true
                source: Studio.wall[wallCard.shown] || ""
            }
            Txt {
                visible: !largeLook.source.toString() || largeLook.status===Image.Error
                anchors.centerIn:parent; color:"white"
                text: Studio.wall._failed ? ui.t("无法读取当前照片，预览失败","Could not read this photo")
                    : Object.keys(Studio.wall).length ? ui.t("滤镜不可用，请重新导入","Look unavailable. Reimport the LUT.") : ui.t("正在生成预览…","Preparing previews…")
            }
        }
        GridView {
            id: filters
            opacity: motion.phase(.33, .92)
            transform: Translate { x: 38 * (1 - overlay.progress) }
            objectName: "lookGrid"
            x:preview.x+preview.width+12; y:preview.y; width:parent.width-x-12; height:preview.height
            clip:true; boundsBehavior:Flickable.StopAtBounds
            model: editor.wall ? (ui.o.looks || []) : []
            cellWidth:Math.floor((width-8)/Math.max(2,Math.floor(width/174)))
            cellHeight:Math.round(cellWidth*.65)+32
            currentIndex:Math.max(0,model.indexOf(editor.original.filter))
            highlightMoveDuration:0
            ScrollBar.vertical:ScrollBar {}
            function applyLook() {
                if (!Studio.wall[wallCard.chosen]) return
                if (wallCard.chosen !== editor.original.filter) Studio.setLook(wallCard.chosen)
                ui.showGradedPhoto()
                ui.leaveOverlay()
            }
            Keys.onReturnPressed: applyLook()
            Keys.onEnterPressed: applyLook()
            delegate: Rectangle {
                required property string modelData
                required property int index
                readonly property bool current: GridView.isCurrentItem
                width:GridView.view.cellWidth-8; height:GridView.view.cellHeight-8
                color:current||hover.containsMouse?ui.tint:ui.tile; radius:10
                PressMotion { id: lookPress; down: hover.pressed; strength: .04 }
                scale: lookPress.scale
                border.width:current?2:0; border.color:ui.blue
                Image {
                    x:6; y:6; width:parent.width-12; height:parent.height-36
                    fillMode:Image.PreserveAspectFit; source:Studio.wall[modelData]||""
                }
                Txt {
                    x:8; width:parent.width-16; horizontalAlignment:Text.AlignHCenter; y:parent.height-25
                    text:(Object.keys(Studio.wall).length && !Studio.wall[modelData] ? ui.t("不可用 · ","Unavailable · ") : "")+wallCard.title(modelData)
                    font.bold:parent.current; color:parent.current?ui.blue:ui.ink
                }
                MouseArea {
                    id:hover; anchors.fill:parent; hoverEnabled:true; cursorShape:Qt.PointingHandCursor
                    onClicked:{filters.currentIndex=index;filters.forceActiveFocus()}
                    onDoubleClicked:{filters.currentIndex=index;filters.applyLook()}
                }
            }
        }
        Rectangle {
            x:18; y:parent.height-51; width:154; height:34; radius:8
            color:compareMouse.pressed?ui.tint:ui.tile
            PressMotion { id: comparePress; down: compareMouse.pressed; strength: .045 }
            scale: comparePress.scale
            Txt {anchors.centerIn:parent;text:ui.t("按住对比无滤镜效果","Hold for no filter")}
            MouseArea {id:compareMouse;anchors.fill:parent;cursorShape:Qt.PointingHandCursor}
        }
        Txt {
            x:186; y:parent.height-50; height:32; width:parent.width-470
            text:ui.t("单击预览，双击或按 Enter 应用到当前照片","Click to preview, double-click or press Enter to apply")
            color:ui.muted; font.pixelSize:12
        }
        Row {
            anchors.right:parent.right; anchors.bottom:parent.bottom; anchors.margins:18; spacing:8
            Btn {label:ui.t("取消","Cancel");onHit:ui.leaveOverlay()}
            Btn {label:ui.t("应用滤镜","Apply look");solid:true;enabled:!!Studio.wall[wallCard.chosen];onHit:filters.applyLook()}
        }
    }

    Rectangle {
        visible: !editor.wall
        y: 36; height: 50; width: parent.width - 300; color: ui.panel
        transform: Translate { y: -22 * (1 - overlay.progress) }
        Txt {
            x: 20; height: parent.height; width: parent.width - toolbar.width - x - 22
            text: ui.cur.name || ""; font.bold: true; elide: Text.ElideMiddle
        }
        Row {
            id: toolbar
            anchors.right: parent.right; anchors.rightMargin: 12; y: 8; spacing: 6
            enabled: !editor.confirming
            Btn {
                icon: "rotate"; label: ui.l("rotate")
                onHit: {
                    editor.draft = Studio.rotatedEdits(editor.draft)
                    ui.draft = editor.wall ? null : Object.assign({}, editor.draft, {crop: [0,0,1,1]})
                }
            }
            Btn {
                label: editor.leveling ? ui.t("取消拉直", "Cancel leveling") : ui.t("水平仪", "Level")
                icon: "tune"; active: editor.leveling
                onHit: editor.leveling = !editor.leveling
            }
        }
    }
    Txt {
        visible: !editor.wall
        anchors.bottom: parent.bottom; height: 63; width: parent.width - 300
        color: editor.leveling ? ui.blue : ui.muted; horizontalAlignment: Text.AlignHCenter
        text: editor.leveling ? ui.t("沿画面中的水平线或垂直线拖动", "Draw along a horizontal or vertical edge")
            : ui.t("拖动边缘裁剪，拖动框内移动选区", "Drag edges to crop or drag inside to reposition")
    }
    Rectangle {
        visible: !editor.wall; enabled: !editor.confirming
        width: 300; height: parent.height; anchors.right: parent.right; color: ui.panel
        transform: Translate { x: 300 * (1 - overlay.progress) }
        Rectangle { width: 1; height: parent.height; color: ui.line }
        Txt { x: 18; y: 17; text: ui.l("edit"); font.bold: true; font.pixelSize: 16 }
        Btn { x: 252; y: 12; icon: "dismiss"; tip: ui.t("关闭", "Close") + "  Esc"; onHit: editor.requestClose() }
        Rectangle { y: 54; width: parent.width; height: 1; color: ui.line }
        Flickable {
            x: 18; y: 62; width: 270; height: parent.height - y - 106
            clip: true; boundsBehavior: Flickable.StopAtBounds; contentHeight: controls.height + 8
            ScrollBar.vertical: ScrollBar {}
            Column {
                id: controls
                opacity: motion.phase(.32, .95)
                transform: Translate { y: 32 * (1 - overlay.progress) }
                width: 264; spacing: 6
                Repeater {
                    model: ["light", "angle"]
                    Item {
                        required property string modelData
                        width: 264; height: 51
                        Txt { height: 24; text: ui.l(modelData) }
                        Txt {
                            anchors.right: parent.right; height: 24; color: ui.blue; font.bold: true
                            text: draft[modelData].toFixed(2) + (modelData === "light" ? " EV" : "°")
                        }
                        Skid {
                            y: 24; width: parent.width
                            from: -to; to: modelData === "light" ? 4 : 45
                            stepSize: 0.05; value: draft[modelData]
                            Accessible.name: ui.l(modelData)
                            onMoved: editor.set(modelData, value)
                        }
                    }
                }
                Item {
                    width: 264; height: 31
                    Txt { height: parent.height; text: ui.l("curve"); font.bold: true }
                    Btn {
                        anchors.right: parent.right; height: 28; px: 12; tone: ui.blue
                        label: ui.t("还原曲线", "Reset curve"); onHit: editor.set("curve", editor.defaults.curve)
                    }
                }
                Rectangle {
                    x:6;width:252;height:Math.min(145,Math.max(95,editor.height-540));color:"#09090a";radius:8
                    Canvas {
                        anchors.fill:parent
                        property var values:editor.draft.curve
                        onValuesChanged:requestPaint()
                        onPaint:{
                            let c=getContext("2d");c.reset();c.strokeStyle="#303036"
                            for(let i=1;i<4;i++){c.beginPath();c.moveTo(i*width/4,0);c.lineTo(i*width/4,height);c.moveTo(0,i*height/4);c.lineTo(width,i*height/4);c.stroke()}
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

                Item {
                    width: 264; height: 36
                    Txt { height: parent.height; text: ui.l("crop"); font.bold: true }
                    Btn {
                        anchors.right: parent.right; height: 28; y: 4; px: 12; tone: ui.blue
                        label: ui.t("还原裁剪", "Reset crop"); onHit: editor.set("crop", editor.defaults.crop)
                    }
                }
                Repeater {
                    model: ui.t(["左", "上", "右", "下"], ["Left", "Top", "Right", "Bottom"])
                    Row {
                        required property int index
                        required property string modelData
                        Txt { text: modelData; width: 54; height: 26; color: ui.muted; font.pixelSize: 12 }
                        Skid {
                            width: 164
                            from: index < 2 ? 0 : draft.crop[index - 2] + 0.02
                            to: index < 2 ? draft.crop[index + 2] - 0.02 : 1
                            stepSize: 0.005; value: draft.crop[index]
                            Accessible.name: modelData
                            onMoved: {
                                let c = draft.crop.slice()
                                c[index] = value
                                editor.set("crop", c)
                            }
                        }
                        Txt {
                            text: Math.round(draft.crop[index] * 100) + "%"; width: 45; height: 26
                            horizontalAlignment: Text.AlignRight; font.pixelSize: 12
                        }
                    }
                }
            }
        }
        Rectangle { y: parent.height - 99; width: parent.width; height: 1; color: ui.line }
        Txt {
            x: 18; y: parent.height - 88; width: 264; wrapMode: Text.Wrap; color: ui.muted; font.pixelSize: 12
            text: ui.t("调整保存到本地图库，原文件保持不变。", "Edits stay in your library. Originals are kept.")
        }
        Btn {
            x: 8; y: parent.height - 48; tone: ui.muted; label: ui.t("全部重置", "Reset all")
            onHit: { editor.draft = Object.assign({}, editor.defaults); editor.set("angle", 0) }
        }
        Row {
            anchors.right: parent.right; anchors.rightMargin: 16; y: parent.height - 48; spacing: 7
            Btn { label: ui.t("取消", "Cancel"); onHit: editor.requestClose() }
            Btn { solid: true; label: ui.l("save"); tip: "Ctrl+S"; width: 76; onHit: editor.save() }
        }
    }
    Rectangle {
        Reveal { id: confirmIn; shown: editor.confirming; enter: 300 }
        anchors.fill: parent; visible: editor.confirming || confirmIn.value > 0; color: "#8805080e"
        enabled: editor.confirming
        opacity: confirmIn.phase(0, .82)
        MouseArea { anchors.fill: parent }
        Card {
            anchors.centerIn: parent; width: 460; height: 166
            scale: .9 + .1 * confirmIn.value
            transform: Translate { y: 24 * (1 - confirmIn.value) }
            Txt {
                x: 20; y: 20; font.bold: true; font.pixelSize: 17
                text: ui.t("保存本次调整？", "Save your changes?")
            }
            Txt {
                x: 20; y: 57; width: parent.width - 40; wrapMode: Text.Wrap; color: ui.muted
                text: ui.t("放弃后，这次修改将丢失。", "Discarding will remove your unsaved edits.")
            }
            Btn {
                x: 12; y: parent.height - 53; label: ui.t("放弃修改", "Discard"); tone: ui.danger
                onHit: editor.finish()
            }
            Row {
                anchors.right: parent.right; anchors.rightMargin: 18; y: parent.height - 53; spacing: 10
                Btn {
                    id: continueEditing
                    label: ui.t("继续编辑", "Keep editing")
                    onHit: editor.requestClose()
                }
                Btn { solid: true; label: ui.l("save"); onHit: editor.save() }
            }
        }
    }
}
