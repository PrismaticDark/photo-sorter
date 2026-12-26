import QtQuick
import glass

Item {
    id: deck
    required property int amount
    required property bool natural
    required property bool hovered
    required property string front
    required property var members
    required property var media
    required property int mid
    required property int edge
    property real spread: (hovered ? .108 : .078) * width
    Behavior on spread { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
    function flip(direction) {
        if (!front) return
        let rapid = turn.running
        turn.stop()
        turn.duration = rapid ? 105 : 235
        leaf.source = front
        leaf.dir = direction
        turn.restart()
    }
    Repeater {
        model: Math.min(3, deck.amount)
        delegate: Item {
            id: sheet
            required property int index
            readonly property int depth: index
            readonly property int other: {
                if (!index || !deck.members.length) return 0
                return deck.members[(deck.members.indexOf(deck.mid) + index) % deck.members.length]
            }
            property string thumb: ""
            function request() {
                thumb = other > 0 ? deck.media.thumbUrlById(other, deck.edge) : ""
            }
            onOtherChanged: request()
            onEdgeChanged: request()
            property int edge: deck.edge
            Component.onCompleted: request()
            Connections {
                target: sheet.other ? deck.media : null
                function onThumbUrlChanged(id) {
                    if (id === sheet.other) sheet.thumb = deck.media.thumbUrl(id)
                }
            }
            z: -depth
            width: deck.width * .846; height: deck.height * .852
            x: (deck.width - width) / 2 + (depth === 1 ? 1 : depth ? -1 : 0) * deck.spread * .55
            y: deck.height * .133 - depth * deck.spread * .49
            rotation: !deck.natural ? 0 : (depth === 1 ? 1 : depth ? -1 : 0) * deck.spread / deck.width * 70
            Rectangle {
                anchors.fill: parent; anchors.margins: -2
                y: 2
                radius: 7; color: "#26000000"
            }
            Rectangle {
                anchors.fill: parent; radius: 5
                color: Tokens.dark ? "#d0d1d4" : "#ffffff"
                border.color: "#25000000"
                Image {
                    anchors.fill: parent; anchors.margins: 3
                    fillMode: Image.PreserveAspectCrop; clip: true
                    asynchronous: true; cache: true
                    source: sheet.depth && sheet.thumb ? sheet.thumb : deck.front
                }
            }
        }
    }
    Image {
        id: leaf
        property int dir: 1
        width: parent.width * .846; height: parent.height * .852
        fillMode: Image.PreserveAspectCrop; clip: true
        visible: turn.running
        property real t: 0
        z: t < .52 ? 3 : -1.5
        x: parent.width * (.077 + dir * .38 * Math.sin(Math.PI * t))
        y: parent.height * (.133 - .12 * t)
        rotation: dir * 15 * Math.sin(Math.PI * t)
        scale: 1 - .09 * t
        opacity: Math.min(1, (1 - t) * 4)
        NumberAnimation on t {
            id: turn; running: false; from: 0; to: 1; duration: 246; easing.type: Easing.OutQuad
        }
    }
}
