import QtQuick
import glass

Rectangle {
    id: strip
    required property var bridge
    readonly property bool editing: jump.activeFocus
    property int revision: 0
    height: 90
    color: Tokens.surface
    Timer {
        id: viewport
        interval: 36
        onTriggered: {
            if (!strip.visible || !strip.bridge) return;
            var start = Math.max(0, Math.floor(list.contentX / 96) - 1);
            var end = Math.min(list.count, start + Math.ceil(list.width / 96) + 3);
            var ids = [];
            for (var i = start; i < end; i++) ids.push(strip.bridge.itemAt(i).mediaId);
            appBridge.mediaModel.setViewportIds(ids);
            for (var j = start; j < end; j++) {
                var cell = list.itemAtIndex(j);
                if (cell) cell.refresh();
            }
        }
    }
    function follow() {
        if (!visible || !bridge) return;
        list.positionViewAtIndex(bridge.currentIndex, ListView.Contain);
        if (!viewport.running) viewport.start();
        if (!editing) jump.text = String(bridge.currentIndex + 1);
    }
    function go() {
        if (!jump.acceptableInput) {
            appBridge.hint("请输入 1 到 " + bridge.count + " 之间的序号");
            jump.forceActiveFocus();
            jump.selectAll();
            return;
        }
        bridge.openIndex(Number(jump.text) - 1);
        strip.forceActiveFocus();
        follow();
    }
    onVisibleChanged: if (visible) Qt.callLater(follow)
    Connections {
        target: strip.bridge
        function onOrderChanged() { strip.revision++; }
        function onCurrentChanged(index) { if (strip.visible) Qt.callLater(strip.follow); }
    }
    ListView {
        id: list
        anchors.fill: parent
        anchors.margins: 6
        anchors.rightMargin: 152
        orientation: ListView.Horizontal
        onContentXChanged: if (!viewport.running) viewport.start()
        onWidthChanged: viewport.restart()
        spacing: 6
        clip: true
        model: strip.visible && strip.bridge ? strip.bridge.count : 0
        delegate: Rectangle {
            id: cell
            required property int index
            readonly property int mid: (strip.revision, Number(strip.bridge.itemAt(index).mediaId || 0))
            width: 90
            height: list.height
            radius: 6
            color: Tokens.bg
            border.color: strip.bridge.currentIndex === index ? Tokens.accent : Tokens.separator
            border.width: strip.bridge.currentIndex === index ? 3 : 1
            function refresh() {
                if (mid) thumb.source = appBridge.mediaModel.thumbUrl(mid) || appBridge.mediaModel.thumbUrlById(mid, 160);
            }
            onMidChanged: if (mid && !viewport.running) viewport.start()
            Connections {
                target: appBridge.mediaModel
                function onThumbUrlChanged(mediaId) { if (mediaId === cell.mid) cell.refresh(); }
            }
            Image {
                id: thumb
                anchors.fill: parent
                anchors.margins: 4
                asynchronous: true
                fillMode: Image.PreserveAspectFit
            }
            Text {
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.margins: 6
                text: cell.index + 1
                color: "white"
                style: Text.Outline
                styleColor: "black"
            }
            TapHandler { onTapped: strip.bridge.openIndex(cell.index) }
        }
        WheelHandler { orientation: Qt.Vertical; onWheel: event => list.contentX = Math.max(0, Math.min(list.contentWidth - list.width, list.contentX - event.angleDelta.y)) }
    }
    Row {
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6
        Rectangle {
            width: 66
            height: 34
            radius: 6
            color: Tokens.bg
            border.color: jump.activeFocus ? Tokens.accent : Tokens.separator
            TextInput {
                id: jump
                objectName: "jumpToNumber"
                anchors.fill: parent
                horizontalAlignment: TextInput.AlignHCenter
                verticalAlignment: TextInput.AlignVCenter
                selectByMouse: true
                color: Tokens.textPrimary
                validator: IntValidator { bottom: 1; top: strip.bridge ? strip.bridge.count : 1 }
                onActiveFocusChanged: if (activeFocus) selectAll()
                Keys.onEscapePressed: event => {
                    strip.forceActiveFocus();
                    strip.follow();
                    event.accepted = true;
                }
                onAccepted: strip.go()
            }
        }
        GlassButton { text: "跳转"; height: 34; horizontalPadding: 10; onClicked: strip.go() }
    }
}
