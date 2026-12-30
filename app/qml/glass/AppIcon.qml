import QtQuick
import glass

/*
 * AppIcon —— 统一矢量图标。
 *
 * 通过 Python 侧 SvgIconProvider（image://icon/<name>/<hex>）按目标颜色实时栅格化
 * Fluent UI System Icons（icons/*.svg），不依赖 Qt5Compat.GraphicalEffects：
 *   * 深浅色主题、GPU / 软件渲染后端下图标颜色完全一致；
 *   * sourceSize 按 devicePixelRatio 放大，高分屏边缘锐利；
 *   * 未登记图标名时回退到 Canvas 占位圆点。
 */
Item {
    id: root

    property string name: ""
    property color color: Tokens.textSecondary
    property real size: Tokens.iconMD
    property bool filled: false

    width: size
    height: size

    readonly property string iconFile: resolveIcon(root.name)
    readonly property bool hasSvg: iconFile !== ""
    readonly property string colorHex: String(root.color).replace("#", "")

    function resolveIcon(name) {
        switch (name) {
        case "": return "";
        case "checkmark":
        case "tag":
        case "compare":
        case "crop":
        case "openfolder":
        case "arrowupload":
        case "stack":
        case "rotate":
            return name;
        case "folder": return "folder";
        case "openFolder": return "openfolder";
        case "grid": return "grid";
        case "unmarked": return "unmarked";
        case "pending": return "pending";
        case "image":
        case "viewer": return "image";
        case "review":
        case "check": return "checkmark";
        case "selectAll":
        case "selectall": return "selectall";
        case "settings": return "settings";
        case "close":
        case "dismiss": return "dismiss";
        case "dismissCircle": return "dismisscircle";
        case "star":
        case "starFilled": return "star";
        case "play": return "play";
        case "trash":
        case "delete": return "delete";
        case "list": return "list";
        case "info": return "info";
        case "search": return "search";
        case "apps": return "apps";
        case "more": return "more";
        case "add": return "add";
        case "warning": return "warning";
        case "arrowUp": return "arrowup";
        case "arrowDown": return "arrowdown";
        case "arrowLeft":
        case "undo": return "arrowleft";
        case "arrowRight": return "arrowright";
        case "refresh": return "refresh";
        case "chevronLeft": return "chevronleft";
        case "chevronRight": return "chevronright";
        case "chevronUp": return "chevronup";
        case "chevronDown": return "chevrondown";
        case "sortUp": return "sortup";
        case "sortDown": return "sortdown";
        case "zoom":
        case "zoomIn": return "zoomin";
        case "zoomOut": return "zoomout";
        case "upload": return "arrowupload";
        default:
            console.warn("[AppIcon] 未登记的图标名：", name);
            return "";
        }
    }

    Image {
        id: svgImg
        anchors.fill: parent
        source: root.hasSvg ? ("image://icon/" + root.iconFile + "/" + root.colorHex) : ""
        sourceSize: Qt.size(Math.max(1, Math.round(root.size * Screen.devicePixelRatio)),
                             Math.max(1, Math.round(root.size * Screen.devicePixelRatio)))
        fillMode: Image.PreserveAspectFit
        smooth: true
        asynchronous: false
        cache: true
        visible: root.hasSvg
    }

    Canvas {
        id: canvasFallback
        anchors.fill: parent
        visible: !root.hasSvg && root.name !== ""
        canvasSize: Qt.size(Math.max(1, size * 2), Math.max(1, size * 2))

        onPaint: {
            var ctx = getContext("2d");
            var w = canvasSize.width;
            var h = canvasSize.height;
            ctx.clearRect(0, 0, w, h);
            ctx.save();
            ctx.scale(w / 24, h / 24);
            ctx.strokeStyle = root.color;
            ctx.fillStyle = root.color;
            ctx.lineWidth = 1.6;
            ctx.lineCap = "round";
            ctx.lineJoin = "round";
            ctx.beginPath();
            ctx.arc(12, 12, 3.2, 0, Math.PI * 2);
            ctx.fill();
            ctx.restore();
        }
    }

    onNameChanged: canvasFallback.requestPaint()
    onColorChanged: canvasFallback.requestPaint()
    onSizeChanged: canvasFallback.requestPaint()
    onFilledChanged: canvasFallback.requestPaint()
}
