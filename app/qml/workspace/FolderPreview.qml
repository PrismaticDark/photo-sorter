import QtQuick
import glass

Item {
    id: folder
    required property string path
    required property var media
    required property bool tiled
    property var urls: []
    readonly property int count: tiled ? 9 : 1
    readonly property int edge: Math.max(48, Math.min(512, Math.ceil(width * Screen.devicePixelRatio * (tiled ? .48 : .88) / 32) * 32))
    onPathChanged: { urls = []; delay.restart() }
    onEdgeChanged: delay.restart()
    onCountChanged: delay.restart()
    Timer {
        id: delay
        interval: 75
        running: true
        onTriggered: if (folder.path && folder.media)
            folder.media.requestFolderPreview(folder.path, folder.count, folder.edge)
    }
    Connections {
        target: folder.media
        function onFolderPreviewReady(dir, n, size, results) {
            if (dir === folder.path && n === folder.count && size === folder.edge)
                folder.urls = results
        }
    }
    Item {
        id: shape
        width: Math.min(parent.width * .92, parent.height * 1.12)
        height: width * .81
        anchors.centerIn: parent
        readonly property real corner: width * .068
        readonly property color base: folder.tiled ? Tokens.accent : "#efa934"
        Rectangle {
            width: parent.width * .44; height: parent.height * .4
            radius: shape.corner; color: shape.base
        }
        Rectangle {
            anchors.fill: parent; anchors.topMargin: parent.height * .12
            radius: shape.corner; color: shape.base
        }
        Rectangle {
            visible: !folder.tiled && photo.status === Image.Ready
            width: parent.width * .81; height: parent.height * .82
            x: parent.width * .09; y: parent.height * .07
            rotation: -5; radius: shape.corner * .5
            color: "#fffdf9"
            Image {
                id: photo
                anchors.fill: parent; anchors.margins: parent.width * .035
                source: !folder.tiled && folder.urls.length ? folder.urls[0] : ""
                asynchronous: true; fillMode: Image.PreserveAspectCrop; clip: true
            }
        }
        Rectangle {
            width: parent.width; height: parent.height * (folder.tiled ? .82 : .48)
            anchors.bottom: parent.bottom
            radius: shape.corner
            border.width: 1; border.color: "#55ffffff"
            gradient: Gradient {
                GradientStop { position: 0; color: folder.tiled ? Qt.lighter(shape.base, 1.52) : "#ffe596" }
                GradientStop { position: 1; color: folder.tiled ? Qt.lighter(shape.base, 1.13) : "#ffc34b" }
            }
            Grid {
                anchors.centerIn: parent
                columns: folder.urls.length <= 1 ? 1 : folder.urls.length <= 4 ? 2 : 3
                spacing: shape.width * .018
                Repeater {
                    model: folder.tiled ? folder.urls : []
                    delegate: Rectangle {
                        required property string modelData
                        width: shape.width * .79 / parent.columns
                        height: width * .68
                        radius: 2; color: "#abffffff"
                        Image {
                            anchors.fill: parent; anchors.margins: 1
                            asynchronous: true; clip: true
                            fillMode: Image.PreserveAspectCrop; source: modelData
                        }
                    }
                }
            }
        }
    }
}
