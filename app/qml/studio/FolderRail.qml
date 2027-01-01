import QtQuick
import glass
import QtQuick.Controls

Item {
    id:rail
    objectName:"folderRail"
    property bool expanded:true
    height: 36 + 62 * folderMotion.value
    clip: folderMotion.value < 1
    Reveal { id: folderMotion; shown: rail.expanded; enter: 280 }
    Btn {
        x:-4;y:5;height:30;icon:expanded?"chevrondown":"chevronright";glyph:13;px:12;bold:true
        label:ui.t("文件夹  ","Folders  ")+ui.nav.folders.length;tone:ui.muted
        onHit:rail.expanded=!rail.expanded
    }
    Row {
        anchors.right:parent.right;y:5;spacing:4
        Btn {
            label:ui.t("包含子文件夹","Include subfolders");px:12;height:28
            tone:ui.blue;icon:"stack";glyph:14;onHit:ui.opt("flat",true)
        }
        Btn {height:28;width:28;visible:rail.expanded&&folders.contentWidth>folders.width;enabled:!folders.atXBeginning
            icon:"chevronleft";glyph:13;tip:ui.t("上一页","Previous page");onHit:folders.page(-1)}
        Btn {height:28;width:28;visible:rail.expanded&&folders.contentWidth>folders.width;enabled:!folders.atXEnd
            icon:"chevronright";glyph:13;tip:ui.t("下一页","Next page");onHit:folders.page(1)}
    }
    ListView {
        id:folders;y:38;width:parent.width;height:60;orientation:ListView.Horizontal;spacing:8;clip:true
        visible:rail.expanded || folderMotion.value > 0
        opacity:folderMotion.phase(.08, .85)
        enabled:rail.expanded
        model:visible?ui.nav.folders:[]
        boundsBehavior:Flickable.StopAtBounds
        readonly property int columns:Math.max(1,Math.floor((width+8)/198))
        readonly property real span:Math.floor((width+8)/columns)
        function page(dir){
            contentX=Math.max(originX,Math.min(originX+contentWidth-width,contentX+dir*span*columns))
        }
        delegate: Rectangle {
            required property var modelData
            property var covers:[]
            readonly property int previewCount:settingsBridge.classification.folder==="tiles"?9:1
            function requestCover(){App.mediaModel.requestFolderPreview(modelData.path,previewCount,112)}
            onPreviewCountChanged:Qt.callLater(requestCover)
            width:folders.span-8;height:56;radius:8
            PressMotion { id: tilePress; down: hit.pressed; strength: .045 }
            scale: tilePress.scale
            color:hit.containsMouse?ui.hover:ui.panel;border.color:hit.containsMouse?ui.blue:ui.line
            Rectangle {
                x:7;y:7;width:42;height:42;color:ui.tile;radius:5
                Ico {anchors.centerIn:parent;icon:"folder";tint:ui.muted;width:21}
                RoundedImage {
                    anchors.fill:parent;radius:5
                    Grid {
                        columns:previewCount===9?3:1
                        Repeater {
                            model:covers
                            Image {required property string modelData;source:modelData;width:previewCount===9?14:42;height:width;fillMode:Image.PreserveAspectCrop;clip:true}
                        }
                    }
                }
            }
            Txt {x:59;y:8;width:parent.width-x-24;height:21;text:modelData.name;font.bold:true;elide:Text.ElideMiddle}
            Txt {x:59;y:29;width:parent.width-x-24;height:17;text:modelData.mediaTotal+ui.t(" 张"," photos");color:ui.muted;font.pixelSize:11}
            Ico {anchors.right:parent.right;anchors.rightMargin:9;anchors.verticalCenter:parent.verticalCenter;icon:"chevronright";width:12;tint:ui.muted}
            Component.onCompleted:requestCover()
            Connections {
                target:App.mediaModel
                function onFolderPreviewReady(path,count,size,urls){if(path===modelData.path&&count===previewCount)covers=urls}
            }
            MouseArea {
                id:hit;anchors.fill:parent;hoverEnabled:true;cursorShape:Qt.PointingHandCursor
                onClicked:{ui.focusStage();Studio.navigate(modelData.path)}
                ToolTip.text:modelData.path;ToolTip.visible:containsMouse;ToolTip.delay:650
            }
        }
    }
}
