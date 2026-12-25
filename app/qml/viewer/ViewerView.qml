import QtQuick
import QtQuick.Window
import glass

/*
 * ViewerView —— 沉浸式图片 / 视频查看器。
 *
 * 布局
 *   顶部信息条（返回、文件名、序号、元信息、缩放复位、标记徽标）
 *   中央圆环舞台（ViewerRing：当前图居中、左右露出邻图，切换时圆环连续转动；
 *     中心图支持滚轮缩放/拖拽/双击，视频在中心项播放；左右悬浮翻页箭头）
 *   底部悬浮操作条（上一张/下一张/删除/收藏/撤销/核对清单）
 *   中下轻提示（ViewerToast）
 *   空状态 / 解码失败 / 已看完浮层
 */
Item {
    id: root

    property var bridge: null
    property int markedCount: 0

    signal closeRequested()
    signal reviewRequested()

    readonly property bool isEmpty: !bridge || Number(bridge.count || 0) <= 0
    readonly property var currentInfo: bridge ? bridge.current : ({})
    readonly property string currentKind: currentInfo.kind ? String(currentInfo.kind) : "image"
    readonly property bool isVideo: currentKind === "video"
    readonly property int currentMediaId: bridge ? Number(bridge.currentMediaId) : 0
    readonly property string currentError: bridge ? String(bridge.errorText || "") : ""
    readonly property bool isFinished: bridge ? Boolean(bridge.finished) : false
    readonly property real activeZoom: ring.zoomScale
    property real reveal: 1
    readonly property real barReveal: Math.max(0, Math.min(1, (reveal - 0.26) / 0.70))
    property bool infoVisible: false
    property int pinIndex: -1
    readonly property bool comparing: pinIndex >= 0
    property bool timelineOpen: false
    property real cx: 0.5
    property real cy: 0.5
    property bool fullscreen: false
    property bool maximized: false
    property bool idle: false
    property int revision: 0
    readonly property bool shortcuts: visible && enabled && !isEmpty && !strip.editing
    readonly property bool controlsShown: !fullscreen || !idle || strip.editing || infoVisible
    function changeView(factor, nativeMode, x, y) {
        cx = x; cy = y;
        if (nativeMode) ring.showPixels();
        else {
            ring.actualPixels = false;
            ring.zoomScale = factor;
            ring.panX = ring.panY = 0;
        }
    }
    function resetView() {
        cx = cy = 0.5;
        ring.resetZoom();
    }
    function startComparison() {
        if (isVideo || bridge.count < 2) return;
        var first = bridge.currentIndex;
        var other = first;
        do {
            other = (other + 1) % bridge.count;
        } while (other !== first && bridge.itemAt(other).kind === "video");
        if (other === first) return;
        resetView();
        pinIndex = first;
        ring.enterDetail(false);
        bridge.openIndex(other);
    }
    function toggleFull() {
        var window = root.Window.window;
        if (!window) return;
        if (fullscreen) {
            fullscreen = false;
            if (maximized) window.showMaximized();
            else window.showNormal();
        } else {
            maximized = window.visibility === Window.Maximized;
            fullscreen = true;
            window.showFullScreen();
            wake();
        }
    }
    function wake() {
        if (!fullscreen) return;
        idle = false;
        hideTimer.restart();
    }
    function goBack() {
        if (strip.editing) root.forceActiveFocus();
        else if (infoVisible) infoVisible = false;
        else if (ring.actualPixels || ring.zoomScale !== 1) resetView();
        else if (comparing) pinIndex = -1;
        else if (fullscreen) toggleFull();
        else closeRequested();
    }
    function action(name) {
        wake();
        if (name === "pixels") {
            if (ring.actualPixels) resetView();
            else ring.showPixels();
        } else if (name === "compare" && !comparing) startComparison();
        else if (name === "strip") timelineOpen = !timelineOpen;
        else if (name === "full") toggleFull();
        else {
            pinIndex = -1;
            resetView();
            ring.setMode(name === "ring" ? "ring" : "detail", true);
        }
    }
    HoverHandler { enabled: root.fullscreen; onPointChanged: root.wake() }
    Timer { id: hideTimer; interval: 2400; onTriggered: root.idle = true }
    Shortcut { sequence: "F11"; enabled: root.shortcuts; onActivated: root.toggleFull() }

    // -------------------------------------------------------------- AI 审片建议
    property int aiVersion: 0
    readonly property string aiPath: currentInfo.path ? String(currentInfo.path) : ""
    // 单张查询：不再每次绑定都把整张 results / reasons 表搬到 JS 里再查一个键
    readonly property string aiLevel: (root.aiVersion,
        (root.aiPath !== "" && typeof aiBridge !== "undefined" && aiBridge)
            ? String(aiBridge.aiLevelOf(root.aiPath) || "") : "")
    readonly property string aiReason: (root.aiVersion,
        (root.aiPath !== "" && typeof aiBridge !== "undefined" && aiBridge)
            ? String(aiBridge.aiReasonOf(root.aiPath) || "") : "")

    Connections {
        target: (typeof aiBridge !== "undefined") ? aiBridge : null
        function onResultsChanged() { root.aiVersion += 1; }
        function onResultReady(path, level, reason) { root.aiVersion += 1; }
    }

    // -------------------------------------------------------------- 视口同步
    function syncViewport() {
        if (!bridge || width <= 0 || height <= 0)
            return;
        var dpr = Screen.devicePixelRatio || 1.0;
        bridge.requestImage(Math.round(width), Math.round(height), dpr);
    }

    onWidthChanged: viewportTimer.restart()
    onHeightChanged: viewportTimer.restart()
    onVisibleChanged: {
        if (visible) syncViewport();
        else {
            if (fullscreen) toggleFull();
            pinIndex = -1;
        }
    }

    Timer {
        id: viewportTimer
        interval: 80
        onTriggered: root.syncViewport()
    }

    // -------------------------------------------------------------- 舞台背景
    Rectangle {
        anchors.fill: parent
        color: Tokens.bg
        Rectangle {
            anchors.fill: parent
            color: "black"
            opacity: (1 - root.reveal) * 0.32
            visible: opacity > 0
        }
    }

    // -------------------------------------------------------------- 中央圆环舞台
    Item {
        id: stage
        scale: 0.91 + 0.09 * root.reveal
        opacity: root.reveal
        anchors.fill: parent
        anchors.topMargin: root.fullscreen ? 0 : topBar.height
        anchors.bottomMargin: root.fullscreen ? 0 : bottomBar.height + (strip.visible ? strip.height : 0)
        visible: !root.isEmpty
        clip: true
        readonly property int splitX: Math.floor(width / 2)

        ViewerRing {
            id: ring
            objectName: "viewerRing"
            anchors.fill: parent
            bridge: root.bridge
            active: visible && root.enabled && !root.isEmpty
            comparing: root.comparing
            // 双图对比时由左右两个 PixelPane 接管画面：圆环只保留状态（缩放/同步），
            // 视觉上完全隐藏，避免从 pane 缝隙或溢出区域透出来造成「穿模」。
            visible: !root.comparing
            enabled: visible
            onPanXChanged: if (!root.comparing && panX) root.cx = 0.5 - panX / Math.max(1, rightPhoto.dw)
            onPanYChanged: if (!root.comparing && panY) root.cy = 0.5 - panY / Math.max(1, rightPhoto.dh)
        }

        PixelPane {
            token: "reference"
            visible: root.comparing
            photo: (root.revision, root.comparing ? root.bridge.itemAt(root.pinIndex) : ({}))
            width: stage.splitX
            height: parent.height
            z: 8
            caption: "固定 · " + (photo.name || "")
            zoom: ring.zoomScale
            nativePixels: ring.actualPixels
            focusX: root.cx
            focusY: root.cy
            onChangeView: (factor, nativeMode, x, y) => root.changeView(factor, nativeMode, x, y)
        }
        PixelPane {
            id: rightPhoto
            token: "zoom"
            photo: root.currentInfo
            visible: !root.isVideo && (root.comparing || (ring.mode === "detail" && (ring.actualPixels || ring.zoomScale > 1.01)))
            anchors.right: parent.right
            width: root.comparing ? stage.width - stage.splitX - 1 : stage.width
            height: parent.height
            z: 8
            caption: root.comparing ? "当前 · " + (photo.name || "") : ""
            zoom: ring.zoomScale
            nativePixels: ring.actualPixels
            focusX: root.cx
            focusY: root.cy
            onChangeView: (factor, nativeMode, x, y) => root.changeView(factor, nativeMode, x, y)
        }
        // 分隔线独占一列，奇数宽度窗口也不会覆盖任一侧。
        Rectangle {
            visible: root.comparing
            x: stage.splitX
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 1
            color: Tokens.separator
            z: 9
        }

        // 左侧悬浮「上一张」按钮
        Item {
            id: prevHit
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Tokens.spaceL
            width: 44
            height: 76
            z: 12
            visible: root.bridge !== null && Number(root.bridge.count || 0) > 0

            Rectangle {
                anchors.centerIn: parent
                width: 40
                height: 40
                radius: 20
                color: Tokens.surface
                border.width: 1
                border.color: Tokens.separator
                opacity: prevMouse.containsMouse ? 0.96 : 0.48
                Behavior on opacity { NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic } }

                AppIcon {
                    anchors.centerIn: parent
                    name: "chevronLeft"
                    size: 20
                    color: Tokens.textPrimary
                }
            }

            MouseArea {
                id: prevMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: if (root.bridge) root.bridge.prev()
            }
        }

        // 右侧悬浮「下一张」按钮
        Item {
            id: nextHit
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.rightMargin: Tokens.spaceL
            width: 44
            height: 76
            z: 12
            visible: root.bridge !== null && Number(root.bridge.count || 0) > 0

            Rectangle {
                anchors.centerIn: parent
                width: 40
                height: 40
                radius: 20
                color: Tokens.surface
                border.width: 1
                border.color: Tokens.separator
                opacity: nextMouse.containsMouse ? 0.96 : 0.48
                Behavior on opacity { NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic } }

                AppIcon {
                    anchors.centerIn: parent
                    name: "chevronRight"
                    size: 20
                    color: Tokens.textPrimary
                }
            }

            MouseArea {
                id: nextMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: if (root.bridge) root.bridge.next()
            }
        }

        // 解码失败提示
        Rectangle {
            id: errBox
            visible: root.currentError !== "" && !root.isVideo
            anchors.centerIn: parent
            width: Math.min(440, parent.width - 64)
            height: errCol.implicitHeight + Tokens.spaceXL * 2
            radius: Tokens.radiusL
            color: Tokens.surface
            border.width: 1
            border.color: Tokens.separator
            z: 15

            Column {
                id: errCol
                anchors.centerIn: parent
                width: parent.width - Tokens.spaceXL * 2
                spacing: Tokens.spaceS

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "无法显示这张文件"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontHeadline
                    font.weight: Font.DemiBold
                    color: Tokens.textPrimary
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: root.currentError
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontFootnote
                    color: Tokens.textSecondary
                }
            }
        }
    }

    // -------------------------------------------------------------- AI 审片建议（右上角）
    Rectangle {
        id: aiCard
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: topBar.height + Tokens.spaceM
        anchors.rightMargin: root.infoVisible ? (300 + Tokens.spaceL * 2) : Tokens.spaceL
        Behavior on anchors.rightMargin {
            NumberAnimation { duration: Tokens.durMed; easing.type: Easing.BezierSpline; easing.bezierCurve: Tokens.easeOut }
        }
        width: Math.min(300, Math.max(200, aiCol.implicitWidth + Tokens.spaceM * 2))
        height: aiCol.implicitHeight + Tokens.spaceM * 2
        radius: Tokens.radiusL
        color: Tokens.surface
        border.width: 2
        border.color: root.aiLevel === "blue" ? "#3B82F6"
                      : (root.aiLevel === "green" ? "#22C55E" : "#EF4444")
        visible: root.aiLevel !== "" && !root.isVideo && !root.isEmpty
        z: 18

        Column {
            id: aiCol
            anchors.fill: parent
            anchors.margins: Tokens.spaceM
            spacing: 4

            Text {
                width: parent.width
                text: root.aiLevel === "blue" ? "AI 建议 · 值得收藏"
                      : (root.aiLevel === "green" ? "AI 建议 · 值得保留" : "AI 建议 · 建议删除")
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontCaption
                font.weight: Font.DemiBold
                color: root.aiLevel === "blue" ? "#3B82F6"
                       : (root.aiLevel === "green" ? "#22C55E" : "#EF4444")
            }
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                text: root.aiReason
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontFootnote
                color: Tokens.textSecondary
            }
        }
    }

    // -------------------------------------------------------------- 空状态（目录无媒体时）
    Item {
        anchors.fill: parent
        anchors.topMargin: topBar.height
        visible: root.isEmpty
        z: 5

        Column {
            anchors.centerIn: parent
            spacing: Tokens.spaceM

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "当前目录没有可查看的媒体"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontTitle
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "请先在「文件夹」页面选择一个包含图片或视频的目录"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontBody
                color: Tokens.textSecondary
            }

            GlassButton {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "返回文件夹"
                primary: true
                onClicked: root.closeRequested()
            }
        }
    }

    // -------------------------------------------------------------- 顶部信息条
    ViewerTopBar {
        id: topBar
        opacity: root.barReveal
        transform: Translate { y: -14 * (1 - root.barReveal) }
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        bridge: root.bridge
        zoomScale: root.activeZoom
        z: 15
        onBackRequested: root.closeRequested()
        visible: root.controlsShown
        detail: ring.mode === "detail"
        nativePixels: ring.actualPixels
        comparing: root.comparing
        timeline: root.timelineOpen
        fullscreen: root.fullscreen
        onAction: name => root.action(name)
        onResetZoomRequested: root.resetView()
        onInfoToggleRequested: root.infoVisible = !root.infoVisible
    }

    // -------------------------------------------------------------- EXIF / 信息浮层
    function formatSize(bytes) {
        var b = Number(bytes || 0);
        if (b <= 0) return "-";
        var units = ["B", "KB", "MB", "GB"];
        var i = 0;
        while (b >= 1024 && i < units.length - 1) { b /= 1024; i += 1; }
        return (i === 0 ? b.toFixed(0) : b.toFixed(1)) + " " + units[i];
    }

    function infoRows() {
        var i = root.currentInfo || {};
        var kind = root.currentKind === "video" ? "视频"
                  : (String(i.kind) === "raw" ? "RAW" : "图片");
        return [
            ["文件名", String(i.name || "")],
            ["路径", String(i.path || "")],
            ["格式", kind],
            ["分辨率", (Number(i.width || 0)) + " × " + (Number(i.height || 0))],
            ["大小", root.formatSize(i.size || 0)],
            ["拍摄时间", String(i.shotTimeText || "—")],
            ["相机", String(i.camera || "")]
        ];
    }

    Item {
        id: infoPanel
        anchors.top: topBar.bottom
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        width: 290
        z: 18
        visible: root.infoVisible || opacity > 0.01
        enabled: root.infoVisible
        opacity: root.infoVisible ? 1.0 : 0.0
        transform: Translate {
            x: root.infoVisible ? 0 : 22
            Behavior on x {
                NumberAnimation {
                    duration: Tokens.durMed
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.easeOut
                }
            }
        }
        Behavior on opacity {
            NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: Tokens.spaceS
            radius: Tokens.radiusL
            color: Tokens.surface
            opacity: 0.97
            border.width: 1
            border.color: Tokens.separator
        }

        Column {
            anchors.fill: parent
            anchors.margins: Tokens.spaceL
            anchors.topMargin: Tokens.spaceL
            spacing: Tokens.spaceS

            Item {
                width: parent.width
                height: 26

                Text {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    text: "信息"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontHeadline
                    font.weight: Font.DemiBold
                    color: Tokens.textPrimary
                }
                Item {
                    anchors.right: parent.right
                    width: 26
                    height: 26

                    AppIcon {
                        anchors.centerIn: parent
                        name: "close"
                        size: Tokens.iconSM
                        color: Tokens.textSecondary
                    }
                    TapHandler { onTapped: root.infoVisible = false }
                }
            }

            Repeater {
                model: root.infoRows()
                delegate: Item {
                    required property var modelData
                    width: 240
                    height: valueText.implicitHeight

                    Text {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        width: 64
                        text: modelData[0]
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontFootnote
                        color: Tokens.textTertiary
                    }
                    Text {
                        id: valueText
                        anchors.left: parent.left
                        anchors.leftMargin: 70
                        anchors.right: parent.right
                        anchors.top: parent.top
                        text: modelData[1]
                        elide: Text.ElideRight
                        font.family: modelData[0] === "路径" ? Tokens.fontMono : Tokens.fontFamily
                        font.pixelSize: Tokens.fontFootnote
                        color: Tokens.textPrimary
                    }
                }
            }
        }
    }

    // 空格：在「圆环粗选片」和「单张详细预览」之间切换（带过渡动画）
    Shortcut {
        sequence: "Space"
        enabled: root.shortcuts
        onActivated: root.action(ring.mode === "detail" ? "ring" : "detail")
    }

    // Delete / Backspace：把当前图片标记为待删除
    Shortcut {
        sequence: "Delete"
        enabled: root.shortcuts
        onActivated: if (root.bridge) root.bridge.markDelete()
    }
    Shortcut {
        sequence: "Backspace"
        enabled: root.shortcuts
        onActivated: if (root.bridge) root.bridge.markDelete()
    }

    // I 键开关信息浮层（仅看图器可见时生效，绝不拦截搜索框与设置输入）
    Shortcut {
        sequence: "I"
        enabled: root.shortcuts
        onActivated: root.infoVisible = !root.infoVisible
    }

    // -------------------------------------------------------------- 底部操作条
    Filmstrip {
        id: strip
        opacity: root.barReveal
        transform: Translate { y: 16 * (1 - root.barReveal) }
        visible: root.timelineOpen && root.controlsShown
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: bottomBar.top
        z: 14
        bridge: root.bridge
    }
    ViewerBottomBar {
        visible: root.controlsShown
        id: bottomBar
        opacity: root.barReveal
        transform: Translate { y: 16 * (1 - root.barReveal) }
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        bridge: root.bridge
        markedCount: root.markedCount
        z: 15
        onReviewRequested: root.reviewRequested()
    }

    // -------------------------------------------------------------- 轻提示条
    ViewerToast {
        id: toast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: strip.visible ? strip.top : bottomBar.top
        anchors.bottomMargin: Tokens.spaceM
        width: Math.max(160, toast.textWidth + Tokens.spaceL * 2)
        height: 36
        z: 20
    }

    // -------------------------------------------------------------- 已看完浮层
    Rectangle {
        id: finishedOverlay
        readonly property bool showFinished: root.isFinished && !root.isEmpty
                 && root.bridge !== null
                 && Number(root.bridge.currentIndex) >= Number(root.bridge.count) - 1
        visible: showFinished
        anchors.centerIn: parent
        width: 300
        height: 120
        radius: Tokens.radiusL
        color: Tokens.surface
        border.width: 1
        border.color: Tokens.separatorStrong
        z: 25

        Column {
            anchors.centerIn: parent
            spacing: Tokens.spaceS

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "已看完本文件夹全部内容"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontHeadline
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.markedCount > 0
                      ? ("共有 " + root.markedCount + " 项待处理，正在前往核对清单…")
                      : "未添加标记，正在返回文件夹…"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontFootnote
                color: Tokens.textSecondary
            }
        }
    }

    // -------------------------------------------------------------- 桥接信号连接
    Connections {
        target: root.bridge

        function onOrderChanged() { root.pinIndex = -1; }
        function onMetadataChanged() { if (root.comparing) root.revision++; }
        function onCurrentChanged(index) {
            if (root.bridge.itemAt(index).kind === "video") root.pinIndex = -1;
            if (!root.comparing) root.cx = root.cy = 0.5;
            root.syncViewport();
        }

        function onFeedback(text) {
            toast.message = String(text || "");
            toast.seq = toast.seq + 1;
        }

        function onLargeFileNotice(index, name) {
            toast.message = "大文件提醒：" + String(name || "") + "（超过阈值，删除时将跳过回收站）";
            toast.seq = toast.seq + 1;
        }
    }
}
