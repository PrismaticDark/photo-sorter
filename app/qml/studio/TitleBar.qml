import QtQuick
import QtQuick.Controls
import QtQuick.Window

Rectangle {
    width:parent.width; height:36
    color:ui.viewing?"transparent":ui.panel
    Rectangle {visible:!ui.viewing;y:parent.height-1;width:parent.width;height:1;color:ui.line}
    MouseArea {
        anchors.fill:parent
        onPressed:ui.startSystemMove()
        onDoubleClicked:ui.maximize()
    }
    Rectangle {
        x:ui.pageMargin;y:8;width:20;height:20;radius:5;color:ui.solidBlue
        Ico {anchors.centerIn:parent;icon:"image";width:16;tint:"white"}
    }
    Txt {x:ui.pageMargin+29;height:parent.height;text:ui.t("图片筛选器","Photo Sorter");font.bold:true;font.pixelSize:12}
    ListView {
        id:tabs
        x:156;y:4;width:parent.width-350;height:28;clip:true;orientation:ListView.Horizontal;spacing:4
        visible:count>0&&!ui.viewing;model:ui.nav.tabs
        currentIndex:ui.nav.tabs.findIndex(tab=>tab.root===ui.nav.root)
        onCurrentIndexChanged:if(currentIndex>=0)positionViewAtIndex(currentIndex,ListView.Contain)
        boundsBehavior:Flickable.StopAtBounds
        ScrollBar.horizontal:ScrollBar {height:4}
        delegate: Rectangle {
            id: tabItem
            required property var modelData
            property bool chosen:modelData.root===ui.nav.root
            height:28;width:154;radius:6;color:chosen?ui.tint:tabHit.containsMouse?ui.hover:"transparent"
            Txt {x:10;height:28;width:110;text:modelData.name;font.pixelSize:12;color:parent.chosen?ui.blue:ui.muted}
            MouseArea {
                id:tabHit;anchors.fill:parent;anchors.rightMargin:28;hoverEnabled:true;acceptedButtons:Qt.LeftButton|Qt.MiddleButton
                onClicked:e=>{if(e.button===Qt.MiddleButton)Studio.closeTab(tabItem.modelData.root);else if(!parent.chosen)Studio.open(modelData.root)}
                ToolTip.text:modelData.root;ToolTip.visible:containsMouse;ToolTip.delay:550
            }
            Btn {objectName:"closeTab";anchors.right:parent.right;icon:"dismiss";width:28;height:28;glyph:12;tip:ui.t("关闭标签页","Close tab");onHit:Studio.closeTab(tabItem.modelData.root)}
        }
    }
    Row {
        anchors.right:parent.right
        Btn {label:"−";width:46;height:34;radius:0;tip:ui.t("最小化","Minimize");onHit:ui.showMinimized()}
        Btn {label:ui.visibility===Window.Maximized?"❐":"□";width:46;height:34;radius:0;tip:ui.visibility===Window.Maximized?ui.t("还原","Restore"):ui.t("最大化","Maximize");onHit:ui.maximize()}
        Btn {icon:"dismiss";glyph:14;width:46;height:34;radius:0;tip:ui.t("关闭","Close");onHit:ui.close()}
    }
}
