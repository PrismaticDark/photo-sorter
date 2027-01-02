import QtQuick
import QtQuick.Controls
import QtMultimedia
import viewer
import glass

Item {
    id: room
    objectName: "studioDarkroom"
    readonly property bool single: ui.v.mode === "single"
    readonly property bool pk: ui.v.mode === "pk"
    readonly property bool finalRound: pk && ui.v.slots.length === 1
    readonly property bool videoFile: ui.cur.kind === "video"
    readonly property bool editing: ui.modal === "edit"
    readonly property bool chrome: !editing
    readonly property bool narrow: width < 1000
    readonly property int mid: ui.v.mid
    readonly property var pane: {
        const active = panels.count && panels.itemAt(ui.v.active)
        return active ? active.viewer : null
    }
    readonly property bool menuOpen: liveMenu.opened
    readonly property bool stripVisible: film.visible
    property bool detail: false
    // Only mode changes drive these transitions. Neither mid nor the viewer's
    // frame index is an animation trigger.
    readonly property string layoutMode: ui.v.mode + (detail ? "-detail" : "")
    onLayoutModeChanged: if (chromeIn.ready && ui.viewing) chromeIn.replay()
    Reveal { id: chromeIn; shown: room.chrome; enter: 395 }
    Reveal { id: infoIn; shown: !room.ringMode && room.chrome && ui.o.info; enter: 340 }
    readonly property bool ringMode: single && !detail && !editing && !motion && !ui.playing
    readonly property real detailWidth: width - (editing ? 300 : chrome && ui.o.info ? inspector.width : 0)
    readonly property real bodyWidth: width - (editing ? 300 : chrome && !ringMode && ui.o.info ? inspector.width : 0)
    // 圆环 <-> 单张详情的共享进度：0 完全圆环，1 完全详情。
    // ViewerRing 的卡片形变与 PixelPane / 视频画面的淡入共用这一条曲线。
    property real detailMix: 0
    property bool mixReady: false
    readonly property bool ringLayerOn: single ? (ringMode || detailMix < 0.999) : false
    NumberAnimation {
        id: mixAnim
        target: room
        property: "detailMix"
        duration: 320
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [0.22, 0.61, 0.36, 1, 1, 1]
    }
    function syncMix() {
        if (!mixReady) return
        const target = single && ringMode ? 0 : 1
        if (!single) {
            mixAnim.stop()
            detailMix = target
            return
        }
        if (detailMix === target) {
            mixAnim.stop()
            return
        }
        mixAnim.stop()
        mixAnim.from = detailMix
        mixAnim.to = target
        mixAnim.start()
    }
    onRingModeChanged: {
        if (mixReady) syncMix()
    }
    onEditingChanged: if (editing) openDetail()
    function resetFit() {
        nativeMode = false
        factor = 1
        cx = cy = 0.5
    }
    function openDetail() {
        if (!detail && single) resetFit()
        detail = true
    }
    Timer { id: openingClick; interval: Qt.styleHints.mouseDoubleClickInterval }
    function returnToRing() {
        if (!single || !detail) return false
        resetFit()
        detail = false
        return true
    }
    Connections {
        target: ui
        function onGuidesChanged() { if (ui.guides) room.openDetail() }
        function onPeakingChanged() { if (ui.peaking) room.openDetail() }
        function onShowAFChanged() { if (ui.showAF) room.openDetail() }
    }
    property string motion: ""
    property real factor: 1
    property bool nativeMode: false
    property real cx: 0.5
    property real cy: 0.5
    property bool animationPaused: false

    // 所有标记过场动画只在圆环模式播放；单张详细模式直接硬切，无任何动画。
    // 标记不改变浏览序列，已标记图片仍留在前后顺序里并可常驻角标。
    function fitGhostBox(aspect, W, H) {
        let w = W * 0.94
        let h = w / aspect
        if (h > H * 0.90) {
            h = H * 0.90
            w = h * aspect
        }
        return [w, h]
    }
    function markKindFrom(info) {
        const mark = String(info.mark || "")
        if (mark === "delete") return "delete"
        if (mark === "pending") return "pending"
        if (Number(info.stars || 0) > 0) return "fav"
        if (mark.startsWith("fav:") && mark !== "fav:studio") return "fav"
        return ""
    }
    function markKindOf(mid) { return markKindFrom(Studio.photo(Number(mid)) || {}) }
    readonly property string curMark: markKindFrom(ui.cur || {})
    readonly property var detailBox: {
        const w = Number(ui.cur.width || 0), h = Number(ui.cur.height || 0)
        if (!(w > 0 && h > 0)) return [canvas.width, canvas.height]
        const turns = Math.abs(Number((ui.cur.edits || {}).rotation || 0)) % 4
        return fitGhostBox(turns % 2 ? h / w : w / h, Math.max(1, canvas.width), Math.max(1, canvas.height))
    }
    Connections {
        target: Studio
        function onMarkAction(kind, oldMid, nextMid) {
            if (room.ringMode) carousel.stampMark(kind)
        }
        function onChanged() {
            if (room.single && room.ringMode)
                Qt.callLater(function() { if (room.single && room.ringMode) carousel.reconcile() })
        }
    }

    function closeMenu() { liveMenu.close() }
    function hint(key) { return ui.l(key) + (ui.o.keys[key] ? "   "+ui.o.keys[key] : "") }
    function zoom() {
        if (!pane || videoFile) return
        openDetail()
        pane.changeView(1, !pane.zoomed, 0.5, 0.5)
    }
    function space(toggleRing) {
        if (ringMode) { openDetail(); return }
        if (videoFile || video.visible) {
            if (movie.playbackState === MediaPlayer.PlayingState) movie.pause()
            else movie.play()
        } else if (single && viewerBridge.animationSource) animationPaused = !animationPaused
        else if (toggleRing && single && !ui.playing) returnToRing()
        else zoom()
    }
    function zoomText() {
        if (!pane || !pane.iw) return "…"
        const pct = Math.round(pane.ratio * 100 * pane.dpr)
        if (pane.nativePixels) return "1:1  ·  100%"
        return (pane.zoomed ? "" : ui.t("适应 ","Fit ")) + pct + "%"
    }
    function toggleLink() {
        // Carry the current frame into the other mode instead of jumping to
        // the last offset that happened to be stored there.
        if (ui.linked) {
            for (let n = 0; n < panels.count; ++n) {
                const p = panels.itemAt(n).viewer
                p.localZoom = factor
                p.localNative = nativeMode
                p.localX = cx
                p.localY = cy
            }
        } else if (pane) {
            factor = pane.zoom
            nativeMode = pane.nativePixels
            cx = pane.focusX
            cy = pane.focusY
        }
        ui.linked = !ui.linked
    }
    function syncSize() {
        if (pane && pane.width > 0 && pane.height > 0)
            viewerBridge.requestImage(Math.round(pane.width), Math.round(pane.height), pane.dpr)
    }
    onMidChanged: {
        motion = ""
        animationPaused = false
        if (single) resetFit()
    }
    onPaneChanged: Qt.callLater(syncSize)
    Component.onCompleted: {
        mixReady = true
        if (single) detailMix = ringMode ? 0 : 1
        Qt.callLater(syncSize)
    }
    Connections {
        target: Studio
        function onMotionReady(id, url) { if (room.mid === id && room.single) room.motion = url }
    }
    component Divider: Rectangle {
        y: 6; width: 1; height: 20; color: ui.line
    }

    Rectangle {
        id: top
        opacity: chromeIn.phase(0, .68)
        transform: Translate { y: -24 * (1 - chromeIn.value) }
        y: 36; height: 50; width: parent.width
        color: ui.panel
        visible: room.chrome
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: ui.line }
        Btn {
            id: back
            x: ui.pageMargin; y: 9
            icon: "chevronleft"
            label: room.pk ? ui.t("暂停","Pause") : ui.t("图库","Library")
            tip: room.pk ? ui.t("暂停淘汰赛并返回图库   Esc","Pause tournament and return to library   Esc")
                         : ui.t("返回图库","Back to library")+"   "+ui.o.keys.grid
            onHit: { ui.playing = false; Studio.leave() }
        }
        Divider { x: back.x+back.width+9; y: 15 }
        Column {
            x: back.x+back.width+24
            width: Math.max(0, topActions.x-x-14)
            anchors.verticalCenter: parent.verticalCenter
            spacing: 1
            Txt {
                width: parent.width
                text: room.pk ? (room.finalRound ? ui.t("最终胜者","Finalist") :
                      ui.t("淘汰赛 · 第 ","Tournament · Round ")+ui.v.round+" / "+(film.ids.length-1)+ui.t(" 轮",""))
                      : (room.single ? "" : ui.t("对比  ·  ","Compare  ·  "))+(ui.cur.name || "")
                font.bold: true; font.pixelSize: 14; elide: Text.ElideMiddle
                HoverHandler { id: nameHover }
                ToolTip.visible: nameHover.hovered && truncated
                ToolTip.text: text
                ToolTip.delay: 400
            }
            Txt {
                width: parent.width
                font.pixelSize: 11; color: ui.muted
                text: room.pk ? (room.finalRound ? ui.t("确认后将此照片标为入选","Confirm to mark this photo as picked") :
                                    ui.t("← / → 选胜者","← / → to choose")+"     "+ui.o.keys.undo+ui.t(" 撤回"," to undo"))
                      : [(ui.v.index+1)+" / "+ui.st.visible, room.single ? ui.cur.type : "",
                         room.single && ui.cur.width && ui.cur.height ? ui.cur.width+" × "+ui.cur.height : "",
                         room.single ? "" : ui.t("标记仅作用于蓝框照片","Flags apply to the active frame")].filter(Boolean).join("    ·    ")
            }
        }
        Row {
            id: topActions
            anchors.right: parent.right
            anchors.rightMargin: ui.pageMargin
            y: 9; spacing: 4
            Btn {
                visible: room.single && !ui.playing
                label: room.ringMode ? ui.t("详情","Detail") : ui.t("圆环","Ring")
                onHit: room.detail ? room.returnToRing() : room.openDetail()
            }
            Btn {
                visible: room.single
                enabled: ui.playing || ui.v.index+1 < ui.st.visible
                icon: ui.playing ? "" : "play"
                active: ui.playing
                label: ui.playing ? ui.t("暂停放映","Pause slides") : ""
                tip: room.hint("play")
                onHit: ui.run("play")
            }
            Btn {
                visible: ui.gpu && ui.o.hdr && ["Gain map","PQ","HLG"].includes(ui.cur.hdr)
                label: "HDR"
                tip: ui.t("在 HDR 屏幕预览原片","View original on an HDR display")
                onHit: Studio.openHdr()
            }
            Btn {
                visible: !room.videoFile
                icon: active ? "fit" : "zoomin"
                active: !!room.pane && room.pane.zoomed
                label: room.zoomText()
                px: 12; width: 116
                tip: (active ? ui.t("适应窗口","Fit to window") : ui.t("查看实际像素","Actual pixels"))+"   "+ui.o.keys.zoom
                onHit: room.zoom()
            }
            Btn {
                visible: !room.single && !room.finalRound
                icon: "link"
                label: ui.linked ? ui.t("联动","Linked") : ui.t("独立","Unlinked")
                tip: ui.t("联动缩放与平移","Link zoom and pan")
                active: ui.linked
                onHit: room.toggleLink()
            }
            Divider {}
            Btn { icon: "list"; tip: ui.t("按状态筛选并返回图库","Filter by flag and return to library"); onHit: ui.pop("selection",this) }
            Btn { icon: "search"; tip: room.hint("palette"); onHit: ui.pop("palette",this) }
            Btn { icon: "film"; active: film.visible; tip: room.hint("film"); onHit: ui.toggle("strip") }
            Btn { icon: "panel"; active: !room.ringMode && ui.o.info; tip: room.hint("info"); onHit: ui.toggle("info") }
            Btn {
                icon: "fit"; active: ui.visibility === Window.FullScreen
                tip: (active ? ui.t("退出全屏","Exit full screen") : ui.l("full"))+"   "+ui.o.keys.full
                onHit: ui.run("full")
            }
            Divider {}
            Btn { icon: "arrowupload"; label: ui.l("export"); tip: room.hint("export"); onHit: ui.pop("export",this) }
            Btn { icon: "more"; tip: ui.t("更多操作","More actions"); onHit: ui.pop("more",this) }
        }
    }

    // Keep Editor.qml's crop frame and the image aligned.
    Rectangle {
        id: canvas
        color: "#090a0c"
        y: top.y+top.height
        width: !room.single ? room.detailWidth
             : Math.round(room.detailWidth + (room.width - room.detailWidth) * (1 - room.detailMix))
        height: room.height - y - (room.editing ? 63
                                   : shelf.height + (film.visible ? film.height : 0))
        readonly property int cols: ui.v.slots.length === 4 ? 2 : Math.max(1,ui.v.slots.length)
        readonly property int rows: ui.v.slots.length === 4 ? 2 : 1
        ViewerRing {
            id: carousel
            objectName: "studioRing"
            anchors.fill: parent
            turns: {
                ui.st.revision
                return slotIndex.map(i => i < 0 ? 0 : (Studio.photo(Studio.atIndex(i)).edits?.rotation || 0)).join("")
            }
            bridge: viewerBridge
            pixelDensityLimit: ui.o.enlarge ? 0 : Screen.devicePixelRatio * ui.factor
            controlled: true
            internalVideo: false
            markResolver: function(mid) { return room.markKindOf(mid) }
            mode: room.ringMode ? "ring" : "detail"
            detailMix: room.detailMix
            active: room.ringMode
            visible: room.ringLayerOn
            enabled: false
        }
        MouseArea {
            anchors.fill: parent
            visible: room.ringMode
            onClicked: mouse => {
                const idx = carousel.indexAt(mouse.x, mouse.y)
                if (idx < 0) return
                if (idx !== ui.v.index) Studio.show(Studio.atIndex(idx))
                openingClick.restart()
                room.openDetail()
            }
            onWheel: wheel => {
                if (wheel.angleDelta.y) Studio.step(wheel.angleDelta.y < 0 ? 1 : -1)
            }
        }
        Repeater {
            id: panels
            model: ui.v.slots.length
            Item {
                id: slot
                visible: !room.ringMode || room.detailMix > 0.001
                enabled: !room.ringMode
                opacity: room.single
                    ? Math.max(0, Math.min(1, (room.detailMix - 0.62) / 0.38)) : 1
                required property int index
                property alias viewer: paneItem
                readonly property int media: Number(ui.v.slots[index] || 0)
                readonly property var dataMap: { ui.st.revision; return Studio.photo(media) }
                readonly property bool selected: ui.v.active === index
                readonly property bool pinned: ui.v.pins.includes(index)
                readonly property bool replaceable: !room.pk && !pinned && ui.st.visible > ui.v.slots.length
                readonly property int column: index % canvas.cols
                x: Math.round(canvas.width * column / canvas.cols)
                y: Math.round(canvas.height * Math.floor(index / canvas.cols) / canvas.rows)
                width: Math.round(canvas.width * (column+1) / canvas.cols) - x
                height: Math.round(canvas.height * (Math.floor(index/canvas.cols)+1) / canvas.rows) - y
                PixelPane {
                    id: paneItem
                    readonly property bool share: ui.linked || room.single
                    property real localZoom: 1
                    property real localX: 0.5
                    property real localY: 0.5
                    property bool localNative: false
                    token: "studio"+slot.index
                    photo: slot.dataMap
                    studioMode: true
                    fitW: room.single ? 0.94 : 1.0
                    fitH: room.single ? 0.90 : 1.0
                    uiScale: ui.factor
                    edits: slot.selected && ui.draft ? ui.draft : (slot.dataMap.edits || {})
                    gpu: ui.gpu
                    lookup: Studio.atlases[edits.filter] || {}
                    peaking: ui.peaking
                    readonly property bool showPoints: ui.showAF && slot.media>0 && slot.dataMap.kind !== "video"
                    function readAF() { if (showPoints) Studio.focusPoints(slot.media) }
                    onShowPointsChanged: Qt.callLater(readAF)
                    onMidChanged: Qt.callLater(readAF)
                    points: showPoints ? (slot.dataMap.af || []) : []
                    rendered: gpu && (!ui.o.hdr || !slot.dataMap.hdr || slot.dataMap.hdr === "SDR") ? "" : slot.dataMap.rendered || ""
                    enlarge: ui.o.enlarge || room.editing
                    wheelMode: ui.o.wheel
                    ignoreOpeningDoubleClick: openingClick.running
                    doubleBack: ui.o.double === 1
                    onBack: { ui.playing = false; Studio.leave() }
                    onTurn: delta => {
                        if (room.single) Studio.step(delta)
                        else if (slot.replaceable) Studio.swap(slot.index,delta)
                    }
                    color: canvas.color
                    y: slotBar.visible ? slotBar.height : 0
                    width: parent.width
                    height: parent.height-y
                    onWidthChanged: if (slot.selected) Qt.callLater(room.syncSize)
                    onHeightChanged: if (slot.selected) Qt.callLater(room.syncSize)
                    onDprChanged: if (slot.selected) Qt.callLater(room.syncSize)
                    zoom: room.editing ? 1 : share ? room.factor : localZoom
                    nativePixels: room.editing ? false : share ? room.nativeMode : localNative
                    focusX: share ? room.cx : localX
                    focusY: share ? room.cy : localY
                    onActivated: if (!slot.selected) Studio.activate(slot.index)
                    onChangeView: (z,n,fx,fy) => {
                        if (!slot.selected) Studio.activate(slot.index)
                        if (share) { room.factor=z; room.nativeMode=n; room.cx=fx; room.cy=fy }
                        else { localZoom=z; localNative=n; localX=fx; localY=fy }
                    }
                    AnimatedImage {
                        visible: !!source.toString() && status === Image.Ready
                        source: room.single && !room.editing ? viewerBridge.animationSource : ""
                        x: paneItem.offsetX; y: paneItem.offsetY
                        width: paneItem.dw; height: paneItem.dh
                        fillMode: Image.PreserveAspectFit
                        playing: visible
                        paused: room.animationPaused
                        asynchronous: true; cache: false
                    }
                    Repeater {
                        model: ui.guides && !room.editing ? 2 : 0
                        Item {
                            required property int index
                            x: paneItem.offsetX; y: paneItem.offsetY; width: paneItem.dw; height: paneItem.dh
                            Rectangle { x: parent.width*(index+1)/3; width: 1; height: parent.height; color: "#99ffffff" }
                            Rectangle { y: parent.height*(index+1)/3; height: 1; width: parent.width; color: "#99ffffff" }
                        }
                    }
                }

                Rectangle {
                    id: slotBar
                    visible: !room.single && room.chrome
                    width: parent.width; height: 35
                    color: slot.selected ? ui.tint : "#1c2028"
                    Btn {
                        x: 5; y: 4; height: 27; width: 27
                        solid: slot.selected
                        label: String(slot.index+1)
                        tip: ui.t("设为当前照片","Activate this photo")
                        onHit: Studio.activate(slot.index)
                    }
                    Txt {
                        x: 40; width: Math.max(0,slotActions.x-x-4); height: parent.height
                        font.bold: slot.selected; font.pixelSize: 12; elide: Text.ElideMiddle
                        color: swapMouse.containsMouse && slot.replaceable ? ui.blue : ui.ink
                        text: slot.dataMap.name || ""
                        MouseArea {
                            id: swapMouse
                            anchors.fill: parent
                            hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            ToolTip.visible: containsMouse && !pressed
                            ToolTip.delay: 400
                            ToolTip.text: parent.text + (slot.replaceable ? ui.t(" · 点击换片"," · Click to replace") : "")
                            onClicked: {
                                Studio.activate(slot.index)
                                if (slot.replaceable) ui.pop("replace")
                            }
                        }
                    }
                    Row {
                        id: slotActions
                        anchors.right: parent.right
                        anchors.rightMargin: 5
                        y: 3; spacing: 1
                        Txt {
                            visible: !!slot.dataMap.stars && slot.width >= 224
                            width: 28; height: 29
                            text: "★"+(slot.dataMap.stars || 0); color: "#ffce59"
                        }
                        Btn {
                            visible: !room.pk
                            icon: "pin"; glyph: 16; width: 28; height: 29
                            active: slot.pinned; solid: active
                            tip: active ? ui.t("取消固定","Unpin") : ui.t("固定此照片","Pin this photo")
                            onHit: Studio.pin(slot.index)
                        }
                        Repeater {
                            model: room.pk ? 0 : 2
                            Btn {
                                required property int index
                                icon: index ? "chevronright" : "chevronleft"
                                tip: index ? ui.t("换为下一张","Replace with next") : ui.t("换为上一张","Replace with previous")
                                glyph: 14; width: 27; height: 29
                                enabled: slot.replaceable
                                onHit: Studio.swap(slot.index,index ? 1 : -1)
                            }
                        }
                        Btn {
                            visible: room.pk && !room.finalRound
                            label: slot.index ? ui.t("右胜  →","Right wins  →") : ui.t("←  左胜","←  Left wins")
                            height: 29; px: 12; bold: true; tone: ui.blue; color: ui.tile
                            onHit: Studio.chooseWinner(slot.index)
                        }
                    }
                }
                Rectangle {
                    visible: !room.single && !room.finalRound
                    anchors.fill: parent
                    color: "transparent"
                    border.color: slot.selected ? ui.blue : ui.line
                    border.width: slot.selected ? 2 : 1
                }
            }
        }

        VideoOutput {
            id: video
            readonly property real aspect: {
                const w = Number(ui.cur.width || 0)
                const h = Number(ui.cur.height || 0)
                return w > 0 && h > 0 ? w / h : 1.7777778
            }
            readonly property var box: room.fitGhostBox(aspect,
                Math.max(1, parent ? parent.width : room.width),
                Math.max(1, parent ? parent.height : room.height))
            x: Math.round((parent ? parent.width : room.width) / 2 - width / 2)
            y: Math.round((parent ? parent.height : room.height) / 2 - height / 2)
            width: box[0]
            height: box[1]
            fillMode: VideoOutput.PreserveAspectFit
            property real reveal: 0
            readonly property bool ready: movie.mediaStatus === MediaPlayer.LoadedMedia
                || movie.mediaStatus === MediaPlayer.BufferedMedia
                || movie.mediaStatus === MediaPlayer.BufferingMedia
                || movie.playbackState === MediaPlayer.PlayingState
                || movie.playbackState === MediaPlayer.PausedState
            visible: ready && !!movie.source.toString() && movie.error === MediaPlayer.NoError
                     && room.single && room.detailMix > 0.55
            opacity: Math.max(0, Math.min(1, (room.detailMix - 0.62) / 0.38)) * reveal
            Behavior on reveal { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
            // 视频画面真正显示时才让引擎压住后台泳道（对比模式 / 切走后恢复）
            onVisibleChanged: {
                viewerBridge.setVideoDisplayed(visible)
                video.reveal = visible ? 1 : 0
            }
            Component.onDestruction: viewerBridge.setVideoDisplayed(false)
        }
        HdrBadge {
            id: hdrBadge
            video: video
            active: room.single && room.motion === "" && viewerBridge.videoSource !== ""
                    && viewerBridge.videoHdr !== ""
            trigger: viewerBridge.currentMediaId
        }
        MediaPlayer {
            id: movie
            videoOutput: video
            audioOutput: AudioOutput { id: sound }
            source: {
                if (!room.single) return ""
                if (room.motion !== "") return room.motion
                if (room.detailMix <= 0.55) return ""
                return viewerBridge.videoSource || ""
            }
            autoPlay: true
            onErrorOccurred: (error,reason) => { ui.toast(reason); room.motion = "" }
            onMediaStatusChanged: if (mediaStatus === MediaPlayer.EndOfMedia && room.motion) room.motion = ""
        }
        // 详细模式常驻角标：显示当前图片自己的标记状态（无动画）
        Rectangle {
            id: detailMarkBadge
            z: 7
            visible: room.single && !room.ringMode && room.detailMix > 0.55
                     && room.curMark !== "" && !room.editing
            width: 34; height: 34; radius: 17
            x: Math.round((canvas.width + room.detailBox[0]) / 2 - width - 10)
            y: Math.round((canvas.height - room.detailBox[1]) / 2 + 10)
            color: "#d9101218"
            border.width: 1
            border.color: "#44ffffff"
            Text {
                anchors.centerIn: parent
                text: room.curMark === "fav" ? "★"
                      : room.curMark === "delete" ? "✕" : "…"
                color: room.curMark === "fav" ? "#ffd15c"
                       : room.curMark === "delete" ? "#ff8a80" : "#f2c14e"
                font.pixelSize: 17
                font.bold: true
            }
        }
        Rectangle {
            z: 8
            visible: video.visible && room.chrome
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 12
            anchors.horizontalCenter: parent.horizontalCenter
            height: 44; width: playback.width+20; radius: 9
            color: "#ef191c24"; border.color: ui.line
            Row {
                id: playback
                anchors.centerIn: parent
                spacing: 5
                function time(ms) {
                    const n = Math.floor(ms/1000)
                    return Math.floor(n/60)+":"+String(n%60).padStart(2,"0")
                }
                Btn {
                    readonly property bool playing: movie.playbackState === MediaPlayer.PlayingState
                    icon: playing ? "" : "play"; label: playing ? "Ⅱ" : ""; width: 32
                    tip: playing ? ui.t("暂停","Pause") : ui.t("播放","Play")
                    onHit: room.space()
                }
                Skid {
                    y: 3; width: Math.min(340,canvas.width-400)
                    enabled: movie.seekable
                    from: 0; to: Math.max(1,movie.duration); value: movie.position
                    onMoved: movie.position = value
                }
                Txt { height: 32; text: playback.time(movie.position)+" / "+playback.time(movie.duration); font.pixelSize: 12 }
                Btn {
                    label: sound.muted ? ui.t("取消静音","Unmute") : ui.t("静音","Mute")
                    active: sound.muted
                    onHit: sound.muted = !sound.muted
                }
                Skid { y: 3; width: 72; value: sound.volume; onMoved: { sound.volume=value; sound.muted=false } }
                Btn {
                    label: movie.playbackRate+"×"
                    tip: ui.t("切换播放速度","Cycle playback speed")
                    onHit: movie.playbackRate = movie.playbackRate >= 2 ? 0.5 : movie.playbackRate+0.5
                }
            }
        }
    }

    Repeater {
        model: room.single ? 2 : 0
        LiquidCapsule {
            id: arrow
            transform: Translate { x: (arrow.index ? 1 : -1) * 44 * (1 - chromeIn.value) }
            required property int index
            backdrop: canvas
            visible: room.chrome
            enabled: index ? ui.v.index+1 < ui.st.visible : ui.v.index > 0
            opacity: (enabled ? 1 : .42) * chromeIn.phase(.25, .89)
            width: 42; height: width
            x: index ? canvas.width-width-14 : 14
            y: canvas.y + Math.round((canvas.height-height)/2)
            PillButton {
                anchors.fill: parent
                icon: arrow.index ? "chevronright" : "chevronleft"
                tip: room.hint(arrow.index ? "next" : "prev")
                onHit: Studio.step(arrow.index ? 1 : -1)
            }
        }
    }

    RoomFilmstrip {
        id: film
        opacity: chromeIn.phase(.2, .92)
        transform: Translate { y: 34 * (1 - chromeIn.value) }
        y: shelf.y-height
        width: canvas.width
        visible: ui.o.strip && room.chrome && (!room.ringMode || ui.cur.stack > 1)
        onComposeRequested: anchor => {
            const p = anchor.mapToItem(room,0,-4)
            liveMenu.popup(p.x,p.y)
        }
    }
    Rectangle {
        id: shelf
        visible: room.chrome
        anchors.bottom: parent.bottom
        width: canvas.width
        height: bottom.height + 2*bottom.anchors.bottomMargin
        gradient: Gradient {
            GradientStop { position: 0; color: canvas.color }
            GradientStop { position: 1; color: Qt.tint(canvas.color,Qt.alpha(ui.accent,.12)) }
        }
    }
    ActionDock {
        id: bottom
        reveal: chromeIn.value
        backdrop: shelf
        visible: room.chrome
        anchors.bottom: parent.bottom
        objectName: "detailActions"
        x: Math.round((room.bodyWidth-width)/2)
        anchors.bottomMargin: room.ringMode ? 12 : 8
        width: Math.min(room.bodyWidth-24, room.ringMode ? 918 : 1120)
        readonly property int padding: 16
        readonly property bool twoRows: rating.implicitWidth + tools.implicitWidth + 2*padding + 12 > width
        height: twoRows ? 92 : 54
        readonly property bool wide: width >= 970
        readonly property bool compact: width < 890
        Row {
            id: rating
            opacity: bottom.inkIn
            transform: Translate { x: 28 * (1 - bottom.inkIn) }
            x: bottom.twoRows ? (bottom.width-width)/2 : bottom.padding; y: 11; spacing: bottom.compact ? 2 : 5
            Stars {
                y: (32-size)/2
                rating: ui.cur.stars || 0
                size: bottom.compact ? 26 : 30
            }
            Divider {}
            FlagButton {
                flag: "pick"
                label: ui.l("pick")+(bottom.wide && ui.o.hints && ui.o.keys.pick.length === 1 ? "   "+ui.o.keys.pick : "")
                active: ui.cur.status === "pick"
                tip: room.hint(active ? "clear" : "pick")
                onHit: ui.run(active ? "clear" : "pick")
            }
            FlagButton {
                flag: "reject"
                label: ui.l("reject")+(bottom.wide && ui.o.hints && ui.o.keys.reject.length === 1 ? "   "+ui.o.keys.reject : "")
                active: ui.cur.status === "reject"
                tip: room.hint(active ? "clear" : "reject")
                onHit: ui.run(active ? "clear" : "reject")
            }
            PillButton { icon: "tag"; label: bottom.wide ? ui.l("tags") : ""; tip: room.hint("tags"); active: !!(ui.cur.tags || []).length; onHit: ui.pop("tags",this) }
            PillButton {
                label: ui.t("撤销","Undo")
                tip: room.hint("undo")
                enabled: ui.st.undo
                px: 12
                onHit: ui.run("undo")
            }
        }
        Row {
            id: tools
            opacity: bottom.inkIn
            transform: Translate { x: -28 * (1 - bottom.inkIn) }
            x: bottom.twoRows ? (bottom.width-width)/2 : bottom.width-width-bottom.padding
            y: bottom.twoRows ? 49 : 11; spacing: bottom.compact ? 2 : 5
            PillButton {
                visible: !!ui.cur.live && room.single
                icon: "play"
                label: bottom.width < 1060 ? "" : ui.l("live")
                tip: ui.l("live")
                active: !!room.motion
                onHit: { if (room.motion) room.motion = ""; else Studio.playMotion(room.mid) }
            }
            PillButton { icon: "focus"; tip: room.hint("af"); active: ui.showAF; enabled: !room.videoFile; onHit: ui.run("af") }
            PillButton {
                icon: "tune"
                tip: ui.t("峰值对焦","Focus peaking")
                active: ui.peaking
                enabled: ui.gpu && !room.videoFile
                onHit: ui.peaking = !ui.peaking
            }
            PillButton {
                icon: "grid"; tip: ui.t("构图参考线","Composition guides")
                active: ui.guides; enabled: !room.videoFile
                onHit: ui.guides = !ui.guides
            }
            Divider { visible: !room.pk || room.finalRound }
            PillButton { visible: !room.pk; enabled: !room.videoFile; icon: "rotate"; tip: room.hint("rotate"); onHit: ui.run("rotate") }
            PillButton { visible: !room.pk; enabled: !room.videoFile; icon: "filter"; tip: room.hint("filters"); onHit: ui.run("filters") }
            PillButton {
                visible: !room.pk; enabled: !room.videoFile
                icon: "exposure"
                label: bottom.compact ? "" : ui.t("调整","Edit")
                tip: room.hint("edit")
                onHit: ui.run("edit")
            }
            PillButton {
                visible: !room.pk
                icon: "compare"
                enabled: !room.single || ui.st.visible > 1
                tip: room.single ? room.hint("compare") : ui.t("退出对比","Exit comparison")+"   "+ui.o.keys.compare
                label: !room.single ? ui.t("退出对比","Exit") : bottom.compact ? "" : ui.l("compare")
                active: !room.single
                onHit: ui.run("compare")
            }
            PillButton {
                visible: room.finalRound
                label: ui.t("确认入选   Enter","Confirm pick   Enter")
                solid: true
                onHit: Studio.confirmWinner()
            }
        }
    }
    Loader {
        id: inspector
        objectName: "detailInspector"
        clip: true
        y: top.y+top.height
        anchors.right: parent.right
        width: room.narrow ? 264 : 300
        height: parent.height-y
        source: "Inspector.qml"
        active: infoIn.shown || infoIn.value > 0
        enabled: infoIn.shown
        opacity: infoIn.phase(.08, .82)
        transform: Translate { x: inspector.width * (1 - infoIn.value) }
        visible: room.chrome
    }
    GlassMenu {
        id: liveMenu
        menuWidth: 252
        items: [
            {text:"Apple Live Photo · JPEG + MOV"},
            {text:"Android Motion Photo · JPEG"}
        ]
        onTriggered: index => Studio.compose(index === 0)
    }
}
