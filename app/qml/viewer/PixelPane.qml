import QtQuick
import QtQuick.Window
import glass

// 画面坐标始终相对旋转后的原图。平移时移动旧区域，停稳后按新视口补像素。
Rectangle {
    id: pane
    objectName: token + "Pane"
    required property string token
    required property var photo
    property var service: viewerBridge.inspector
    property real zoom: 1
    property bool nativePixels: false
    property real focusX: 0.5
    property real focusY: 0.5
    property string caption: ""
    property bool interactive: true
    signal changeView(real factor, bool nativeMode, real cx, real cy)

    readonly property int mid: photo ? Number(photo.mediaId || 0) : 0
    readonly property real iw: Number((photo && photo.width) || 0)
    readonly property real ih: Number((photo && photo.height) || 0)
    readonly property real dpr: Screen.devicePixelRatio || 1
    readonly property real fitted: iw && ih ? Math.min(width * 0.94 / iw, height * 0.90 / ih) : 1
    readonly property real ratio: nativePixels ? 1 / dpr : fitted * zoom
    readonly property real dw: iw * ratio
    readonly property real dh: ih * ratio
    readonly property real offsetX: Math.round((dw <= width ? (width - dw) / 2 :
        Math.max(width - dw, Math.min(0, width / 2 - focusX * dw))) * dpr) / dpr
    readonly property real offsetY: Math.round((dh <= height ? (height - dh) / 2 :
        Math.max(height - dh, Math.min(0, height / 2 - focusY * dh))) * dpr) / dpr
    readonly property bool detailed: iw > 0 && ih > 0 && (nativePixels || zoom > 1.01) && photo.kind !== "video"
    property var region: []
    property string error: ""
    property bool loading: false
    property int requestedEdge: 0
    color: Tokens.bg
    clip: true

    function reload() {
        if (visible && mid > 0) {
            loading = true;
            fetch.restart();
        }
    }
    function resetImage() {
        fetch.stop();
        requestedEdge = 0;
        base.source = visible && mid > 0 ? viewerBridge.cachedUrl(mid) : "";
        tile.source = "";
        error = "";
        region = [];
        if (service) {
            service.release(token);
            service.release(token + "-base");
        }
        reload();
    }
    onMidChanged: if (visible) resetImage()
    onVisibleChanged: resetImage()
    onOffsetXChanged: reload()
    onOffsetYChanged: reload()
    onDwChanged: reload()
    onDhChanged: reload()
    onDetailedChanged: reload()
    onWidthChanged: reload()
    onHeightChanged: reload()
    Component.onCompleted: reload()

    Timer {
        id: fetch
        interval: 55
        onTriggered: {
            if (!pane.visible || pane.mid <= 0 || !pane.service) return;
            var edge = Math.ceil(Math.max(pane.width, pane.height) * pane.dpr);
            if ((pane.detailed && !pane.requestedEdge && !base.source.toString()) ||
                    (!pane.detailed && edge > pane.requestedEdge * 1.1)) {
                pane.requestedEdge = pane.detailed ? Math.min(720, edge) : edge;
                pane.service.request(pane.token + "-base", pane.mid, 0, 0, 0, 0, pane.requestedEdge);
            }
            if (!pane.detailed) {
                pane.loading = false;
                tile.source = "";
                pane.region = [];
                return;
            }
            var x = Math.max(0, Math.floor(-pane.offsetX / pane.ratio));
            var y = Math.max(0, Math.floor(-pane.offsetY / pane.ratio));
            var w = Math.min(pane.iw, Math.ceil((pane.width - pane.offsetX) / pane.ratio)) - x;
            var h = Math.min(pane.ih, Math.ceil((pane.height - pane.offsetY) / pane.ratio)) - y;
            pane.service.request(pane.token, pane.mid, x, y, w, h, edge + 4);
        }
    }

    Connections {
        target: pane.service
        function onReady(id, mediaId, url, rect, message) {
            if (mediaId !== pane.mid || !pane.visible) return;
            if (id === pane.token + "-base") {
                if (url) base.source = url;
                if (!pane.detailed) pane.error = message;
            } else if (id === pane.token && pane.detailed) {
                pane.error = message;
                pane.region = rect;
                tile.source = url;
                pane.loading = false;
            }
        }
    }

    Image {
        id: base
        // 高清区覆盖视口后只显示一层，透明像素不会叠加预览底图。
        visible: !(tile.visible && tile.status === Image.Ready
                   && tile.x <= Math.max(0, pane.offsetX)
                   && tile.y <= Math.max(0, pane.offsetY)
                   && tile.x + tile.width >= Math.min(pane.width, pane.offsetX + pane.dw)
                   && tile.y + tile.height >= Math.min(pane.height, pane.offsetY + pane.dh))
        x: pane.iw ? pane.offsetX : 0
        y: pane.ih ? pane.offsetY : 0
        width: pane.dw || pane.width
        height: pane.dh || pane.height
        fillMode: Image.PreserveAspectFit
        cache: false
    }
    Image {
        id: tile
        objectName: pane.token + "Tile"
        x: pane.offsetX + (pane.region[0] || 0) * pane.ratio
        y: pane.offsetY + (pane.region[1] || 0) * pane.ratio
        width: (pane.region[2] || 0) * pane.ratio
        height: (pane.region[3] || 0) * pane.ratio
        smooth: pane.ratio * pane.dpr < 1
        cache: false
        visible: pane.detailed && pane.region.length === 4
    }
    MouseArea {
        anchors.fill: parent
        enabled: pane.interactive
        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
        property real startX
        property real startY
        property real originX
        property real originY
        onPressed: function(mouse) {
            startX = mouse.x; startY = mouse.y;
            originX = pane.width / 2 - pane.offsetX;
            originY = pane.height / 2 - pane.offsetY;
        }
        onPositionChanged: function(mouse) {
            if (!pressed || !pane.dw || !pane.dh) return;
            pane.changeView(pane.zoom, pane.nativePixels,
                Math.min(1, Math.max(0, (originX + startX - mouse.x) / pane.dw)),
                Math.min(1, Math.max(0, (originY + startY - mouse.y) / pane.dh)));
        }
        onDoubleClicked: function(mouse) {
            if (!pane.iw || pane.photo.kind === "video") return;
            if (pane.detailed) pane.changeView(1, false, 0.5, 0.5);
            else pane.changeView(1, true, (mouse.x - pane.offsetX) / pane.dw, (mouse.y - pane.offsetY) / pane.dh);
        }
        onWheel: function(wheel) {
            if (!pane.iw || !pane.ih || pane.photo.kind === "video") return;
            var factor = pane.ratio / pane.fitted * (wheel.angleDelta.y > 0 ? 1.18 : 1 / 1.18);
            factor = Math.max(0.25, Math.min(Math.max(8, 2 / pane.dpr / pane.fitted), factor));
            var x = (wheel.x - pane.offsetX) / pane.dw - (wheel.x - pane.width / 2) / (pane.iw * pane.fitted * factor);
            var y = (wheel.y - pane.offsetY) / pane.dh - (wheel.y - pane.height / 2) / (pane.ih * pane.fitted * factor);
            pane.changeView(factor, false, x, y);
            wheel.accepted = true;
        }
    }
    Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: 12
        radius: 6
        color: Tokens.surface
        width: Math.min(parent.width - 24, label.implicitWidth + 20)
        height: 28
        visible: label.text !== ""
        Text {
            id: label
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideMiddle
            color: Tokens.textPrimary
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontData
            text: pane.error || (pane.loading && pane.detailed ? "正在读取原图…" : pane.caption)
        }
    }
}
