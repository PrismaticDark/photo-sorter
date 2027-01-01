import QtQuick
import glass
import QtQuick.Controls
import QtQuick.Window

Rectangle {
    property bool setup: false
    width:parent.width; height:36
    color:ui.viewing || setup?"transparent":ui.panel
    Rectangle {visible:!ui.viewing && !setup;y:parent.height-1;width:parent.width;height:1;color:Qt.alpha(ui.ink, .08)}
    MouseArea {
        anchors.fill:parent
        onPressed:ui.startSystemMove()
        onDoubleClicked:ui.maximize()
    }
    Rectangle {
        visible: !parent.setup
        x:ui.pageMargin;y:8;width:20;height:20;radius:5;color:ui.solidBlue
        Ico {anchors.centerIn:parent;icon:"image";width:16;tint:"white"}
    }
    Txt {visible: !parent.setup;x:ui.pageMargin+29;height:parent.height;text:ui.t("图片筛选器","Photo Sorter");font.bold:true;font.pixelSize:12}
    ListView {
        id:tabs
        x:156;y:4;width:parent.width-350;height:28;clip:true;orientation:ListView.Horizontal;spacing:4
        visible:count>0&&!ui.viewing&&!parent.setup;model:ui.nav.tabs
        currentIndex:ui.nav.tabs.findIndex(tab=>tab.root===ui.nav.root)
        onCurrentIndexChanged:if(currentIndex>=0)positionViewAtIndex(currentIndex,ListView.Contain)
        boundsBehavior:Flickable.StopAtBounds
        ScrollBar.horizontal:ScrollBar {height:4}
        delegate: Rectangle {
            id: tabItem
            required property var modelData
            property bool chosen:modelData.root===ui.nav.root
            height:28
            width:Math.max(124,Math.min(202,folderTitle.implicitWidth+66))
            radius:8
            PressMotion { id: tabPress; down: tabHit.pressed; strength: .035 }
            scale: tabPress.scale
            color:chosen?ui.tint:tabHit.containsMouse?ui.hover:"transparent"
            border.color:chosen?Qt.alpha(ui.blue,.18):"transparent"
            Ico {x:10;y:7;width:14;icon:"folder";tint:tabItem.chosen?ui.blue:ui.muted}
            Txt {id:folderTitle;x:31;height:28;width:parent.width-62;font.weight:tabItem.chosen?Font.DemiBold:Font.Normal;text:modelData.name;font.pixelSize:12;color:parent.chosen?ui.blue:ui.muted}
            MouseArea {
                id:tabHit;anchors.fill:parent;anchors.rightMargin:28;hoverEnabled:true;acceptedButtons:Qt.LeftButton|Qt.MiddleButton
                onClicked:e=>{if(e.button===Qt.MiddleButton)Studio.closeTab(tabItem.modelData.root);else if(!parent.chosen)Studio.open(modelData.root)}
                ToolTip.text:modelData.root;ToolTip.visible:containsMouse;ToolTip.delay:550
            }
            Btn {objectName:"closeTab";anchors.right:parent.right;anchors.rightMargin:4;y:3;icon:"dismiss";width:22;height:22;radius:6;glyph:12;tone:ui.muted;tip:ui.t("关闭标签页","Close tab");onHit:Studio.closeTab(tabItem.modelData.root)}
        }
    }

    component CaptionButton: ToolButton {
        id: control
        required property string actionName
        required property string tip
        readonly property bool closing: actionName === "close"
        readonly property bool restoring: actionName === "maximize" && ui.canRestore
        readonly property color stroke: closing && (hovered || down) ? "white"
                                        : hovered || down || ui.active ? ui.ink : ui.muted
        readonly property bool keyboardButton: true
        width: 42
        height: 26
        padding: 0
        hoverEnabled: true
        Accessible.name: tip
        ToolTip.text: tip
        ToolTip.visible: hovered && !down
        ToolTip.delay: 450
        Keys.onReturnPressed: click()
        Keys.onEnterPressed: click()
        background: Rectangle {
            radius: 7
            color: control.closing && (control.hovered || control.down)
                   ? (control.down ? "#b52536" : "#d93648")
                   : Qt.alpha(ui.ink, control.down ? .15 : control.hovered ? .09 : 0)
            border.width: control.visualFocus ? 2 : 0
            border.color: ui.blue
            Behavior on color { ColorAnimation { duration: 90 } }
        }
        contentItem: Item {
            Item {
                anchors.centerIn: parent
                width: 12
                height: 12
                scale: control.down ? .88 : 1
                Behavior on scale { NumberAnimation { duration: 90 } }
                Rectangle {
                    visible: control.actionName === "minimize"
                    anchors.centerIn: parent
                    width: 12; height: 1.5; radius: .75
                    color: control.stroke
                }
                Rectangle {
                    visible: control.restoring
                    x: 3; y: 0; width: 9; height: 9; radius: 2
                    color: "transparent"
                    border.color: control.stroke
                }
                Rectangle {
                    visible: control.actionName === "maximize"
                    x: control.restoring ? 0 : .5
                    y: control.restoring ? 3 : .5
                    width: control.restoring ? 9 : 11
                    height: width
                    radius: 2
                    color: control.restoring ? Qt.tint(ui.viewing ? "#17191e" : ui.panel, control.background.color) : "transparent"
                    border.color: control.stroke
                }
                Repeater {
                    model: control.closing ? [45, -45] : []
                    Rectangle {
                        required property int modelData
                        anchors.centerIn: parent
                        width: 15; height: 1.5; radius: .75
                        rotation: modelData
                        color: control.stroke
                    }
                }
            }
        }
    }

    Row {
        anchors.right: parent.right
        anchors.rightMargin: ui.canRestore ? 0 : 8
        y: 5
        spacing: 3
        CaptionButton {
            actionName: "minimize"
            tip: ui.t("最小化", "Minimize")
            onClicked: ui.showMinimized()
        }
        CaptionButton {
            actionName: "maximize"
            tip: restoring ? ui.t("还原", "Restore") : ui.t("最大化", "Maximize")
            onClicked: ui.maximize()
        }
        CaptionButton {
            actionName: "close"
            tip: ui.t("关闭", "Close")
            onClicked: ui.close()
        }
    }
}
