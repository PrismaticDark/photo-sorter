import QtQuick
import glass
import QtQuick.Controls

Item {
    id:tile
    required property int modelData
    readonly property var photo:{ui.st.revision;return Studio.photo(modelData)}
    readonly property bool stack:photo.stack>1 && (!ui.st.expandedStack || !Studio.stackMembers(modelData).includes(ui.st.expandedStack))
    readonly property bool natural: settingsBridge.classification.stack==="natural"
    NumberAnimation {
        target:mount;property:"scale";from:0.91;to:1
        running:tile.stack && settingsBridge.classification.animation!=="off"
        duration:settingsBridge.classification.animation==="fast"?110:240
        easing.type:Easing.OutCubic
        onStopped:mount.scale=1
    }
    readonly property bool chosen:!!photo.selected
    readonly property bool focused:ui.st.focus===modelData
    readonly property bool over:pointer.hovered
    // Quarter turns can reuse the current texture without decoding the file again.
    readonly property bool simple: Object.keys(photo.edits || {}).every(k => k === "rotation")
    readonly property int turns: photo.edits?.rotation || 0
    readonly property string recipe: simple ? "{}" : JSON.stringify(photo.edits || {})
    signal contextRequested(real px,real py)
    onRecipeChanged:if(recipe!=="{}")editTimer.restart()
    onModelDataChanged:if(recipe!=="{}")editTimer.restart()
    Timer {id:editTimer;interval:32;onTriggered:if(tile.recipe!=="{}")Studio.editedThumb(tile.modelData)}

    Accessible.name:photo.name||""
    Accessible.role:Accessible.ListItem
    Accessible.selected:chosen
    Accessible.onPressAction:Studio.select(modelData,5)
    HoverHandler {id:pointer}
    Rectangle {
        anchors.fill:parent;anchors.margins:lib.tileInset;radius:14
        border.width:tile.chosen?2:1
        border.color:tile.chosen?ui.blue:tile.focused?Qt.alpha(ui.blue,.78):tile.over?Qt.alpha(ui.blue,.5):ui.outline
        color:tile.chosen?ui.tint:tile.over?ui.hover:Qt.alpha(ui.panel,.92)
    }
    Item {
        id:mount
        x:11;y:11;width:parent.width-22;height:parent.height-46
        Rectangle {
            visible:tile.stack;rotation:tile.natural?-3:0;x:4;y:0;width:parent.width-8;height:parent.height-6
            radius:5;color:Qt.alpha(ui.muted,.22)
        }
        Ico {
            visible:pic.status===Image.Error||pic.status===Image.Null
            anchors.centerIn:parent;icon:pic.status===Image.Error?"warning":"image";tint:ui.muted;width:25
        }
        RoundedImage {
            width:parent.width;height:parent.height-y;y:tile.stack?5:0;radius:9
            Thumb {
                id:pic
                objectName:"gridThumb"
                visible:!tile.photo.developed
                anchors.centerIn:parent
                mid:tile.modelData
                rotation:tile.turns*90
                width:tile.turns%2?parent.height:parent.width
                height:tile.turns%2?parent.width:parent.height
                clip:true;fillMode:ui.o.square?Image.PreserveAspectCrop:Image.PreserveAspectFit
            }
            Image {
                visible:!!tile.photo.developed;anchors.fill:parent;source:tile.photo.developed||""
                clip:true;fillMode:ui.o.square?Image.PreserveAspectCrop:Image.PreserveAspectFit
            }
        }
        Row {
            anchors.right:parent.right;anchors.rightMargin:5;y:5;spacing:4
            Rectangle {
                visible:!!tile.photo.pairConflict
                width:21;height:21;radius:6;color:"#ca6416"
                Ico {anchors.centerIn:parent;icon:"warning";width:15;tint:"white"}
            }
            Rectangle {
                visible:tile.stack||tile.photo.kind==="video"||!!tile.photo.live||!!tile.photo.pair&&ui.o.merge
                height:21;width:badge.width+12;radius:6;color:"#dc101720"
                Row {
                    id:badge;anchors.centerIn:parent;spacing:3
                    Ico {visible:tile.stack||tile.photo.kind==="video";icon:tile.stack?"stack":"play";width:13;tint:"white";anchors.verticalCenter:parent.verticalCenter}
                    Txt {
                        visible:!!text;color:"white";font.pixelSize:11;font.bold:true
                        text:tile.stack?(tile.photo.selectedInStack?tile.photo.selectedInStack+"/":"")+tile.photo.stack:tile.photo.kind==="video"?"":tile.photo.live?"LIVE":"RAW+"
                    }
                }
            }
        }
        Row {
            x:5;y:parent.height-height-5;spacing:4
            Rectangle {
                visible:["pick","reject"].includes(tile.photo.status)
                width:22;height:22;radius:6;color:tile.photo.status==="pick"?"#087951":"#b53139"
                Ico {anchors.centerIn:parent;icon:tile.photo.status==="pick"?"checkmark":"dismiss";width:15;tint:"white"}
            }
            Rectangle {
                visible:!!tile.photo.stars
                width:35;height:22;radius:6;color:"#df101720"
                Txt {anchors.centerIn:parent;text:(tile.photo.stars||0)+" ★";font.pixelSize:12;font.bold:true;color:"#ffda79"}
            }
        }
    }
    Txt {
        x:14;y:parent.height-34;height:28;width:Math.max(1,tagRow.x-x-5)
        font.pixelSize:12;font.weight:tile.chosen?Font.DemiBold:Font.Medium
        color:tile.chosen?ui.blue:ui.ink
        text:tile.photo.name||"";elide:Text.ElideMiddle
    }
    Row {
        id:tagRow;anchors.right:parent.right;anchors.rightMargin:14;y:parent.height-24;spacing:3
        Repeater {
            model:(tile.photo.tags||[]).slice(0,tile.width<160?2:4)
            Rectangle {required property string modelData;width:8;height:8;radius:4;color:(ui.o.tags[modelData]||{}).color||"transparent"}
        }
    }
    MouseArea {
        id:click;objectName:"tileClick"
        anchors.fill:parent;anchors.margins:3
        acceptedButtons:Qt.LeftButton|Qt.RightButton
        onClicked:e=>{
            ui.focusStage()
            if(e.button===Qt.RightButton){
                Studio.band([tile.modelData],tile.chosen)
                let p=click.mapToItem(lib,e.x,e.y)
                tile.contextRequested(p.x,p.y)
                return
            }
            let ctrl=!!(e.modifiers&Qt.ControlModifier)
            let shift=!!(e.modifiers&Qt.ShiftModifier)
            Studio.select(tile.modelData,shift?(ctrl?6:2):ctrl?1:5)
        }
        onDoubleClicked:e=>{
            if(e.button===Qt.LeftButton && e.modifiers===Qt.NoModifier){
                ui.focusStage()
                lib.openPhoto(tile.modelData)
            }
        }
    }
    MouseArea {
        id:check;objectName:"tileCheckbox";x:8;y:8;width:32;height:32
        visible:tile.chosen||tile.over||ui.st.selected>0
        hoverEnabled:true;cursorShape:Qt.PointingHandCursor
        onClicked:e=>{
            ui.focusStage()
            Studio.select(tile.modelData,e.modifiers&Qt.ShiftModifier?6:1)
        }
        onDoubleClicked:e=>{e.accepted=true}
        Rectangle {
            anchors.centerIn:parent;width:20;height:20;radius:6
            PressMotion { id: markPress; down: check.pressed; strength: .17 }
            scale: markPress.scale
            color:tile.chosen?ui.solidBlue:ui.dark?"#df15191f":"#efffffff"
            border.color:tile.chosen||check.containsMouse?ui.blue:ui.dark?"#b6c3d6":"#8697ad"
            Ico {anchors.centerIn:parent;icon:"checkmark";width:15;tint:"white";visible:tile.chosen}
        }
    }
    ToolTip.visible:over && !click.pressed && !check.pressed && !lib.menuOpen && !ui.modal
    ToolTip.delay:700
    ToolTip.text:(photo.name||"")+(photo.tags&&photo.tags.length?"\n"+photo.tags.map(t=>(ui.o.tags[t]||{}).name).join(" · "):"")
        +(photo.pairConflict?ui.t("\n配对标记不一致，请在核对清单中分别检查","\nPaired files have different flags. Review both files."):"")
        +(stack?ui.t("\n双击封面查看组内照片","\nDouble-click to browse the stack"):"")
}
