import QtQuick
import QtMultimedia
import glass

/*
 * ViewerFrame —— 查看器中央渲染区（支持图片缩放拖拽 + 视频播放控制）。
 *
 * - 图片模式：滚轮平滑缩放（0.5x ~ 8.0x）、放大后左键拖拽平移、双击在适配与 2x 间切换。
 * - 视频模式：自动静音循环播放，底部提供播放/暂停、静音/取消静音与进度条拖动控制。
 */
Item {
    id: root

    property string kind: "image"
    property string imageSource: ""
    property string videoSource: ""
    // 动图（GIF / 动态 WebP / APNG）用 AnimatedImage 直接播放原始文件；
    // 为空时仍走解码后的 imageSource。
    property string animationSource: ""
    property bool active: false
    property real zoomScale: 1.0
    property real panX: 0.0
    property real panY: 0.0

    // 标记删除过渡：0 -> 1 柔和下沉、轻微收拢并淡出（像照片轻轻滑走）
    property real sinkProgress: 0.0
    property real sinkTilt: 1.0
    readonly property bool sinking: sinkProgress > 0 && sinkProgress < 1

    // 单次切换的入场过渡：按方向轻移到位 + 微缩放，1 表示已就位
    property real enterProgress: 1.0
    property real enterFromX: 0.0

    readonly property bool isVideo: kind === "video" && videoSource !== ""
    readonly property int imageStatus: picture.status

    // 下沉位移：开始柔和、后段略加速，避免「整块突然掉下去」
    readonly property real sinkDrop: root.height * 0.075 * Math.pow(root.sinkProgress, 1.55)
    // 下沉收拢与入场缩放相乘
    readonly property real stageScale:
        (1.0 - 0.085 * root.sinkProgress) * (0.974 + 0.026 * root.enterProgress)
    // 先略微保持画面再加速淡出（前 12% 几乎不透明，随后随下沉溶解）
    readonly property real sinkFade: Math.max(0.0, Math.min(1.0, (root.sinkProgress - 0.12) / 0.88))
    // 入场时内容从淡到实（起步保留一点画面，避免空白闪烁）
    readonly property real enterFade: 0.30 + 0.70 * Math.min(1.0, root.enterProgress * 1.45)
    readonly property real contentOpacity: Math.max(0.0, 1.0 - root.sinkFade) * root.enterFade

    // 整个查看框的过渡变换：切换入场（横移 + 微缩放）+ 删除下沉
    transform: [
        Translate {
            x: root.enterFromX * (1.0 - root.enterProgress)
            y: root.sinkDrop
        },
        Scale {
            origin.x: root.width / 2
            origin.y: root.height / 2
            xScale: root.stageScale
            yScale: root.stageScale
        },
        Rotation {
            origin.x: root.width / 2
            origin.y: root.height / 2
            // 只保留极轻的一点点倾斜，避免卡通式大幅旋转
            angle: root.sinkTilt * 1.35 * root.sinkProgress
        }
    ]

    NumberAnimation {
        id: sinkAnimation
        target: root
        property: "sinkProgress"
        from: 0.0
        to: 1.0
        duration: 280
        easing.type: Easing.InOutCubic
    }

    NumberAnimation {
        id: enterAnimation
        target: root
        property: "enterProgress"
        from: 0.0
        to: 1.0
        duration: 340
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Tokens.easeSettle
    }

    function playDeleteSink() {
        sinkAnimation.stop();
        root.sinkProgress = 0.0;
        root.sinkTilt = Math.random() < 0.5 ? -1.0 : 1.0;
        sinkAnimation.start();
    }

    function resetDeleteSink() {
        sinkAnimation.stop();
        root.sinkProgress = 0.0;
    }

    function playEnter(direction) {
        enterAnimation.stop();
        // 位移随视口宽度伸缩，大屏不显得局促、小窗不显得夸张
        var dist = Math.max(28.0, Math.min(64.0, root.width * 0.048));
        root.enterFromX = (Number(direction) >= 0 ? 1.0 : -1.0) * dist;
        root.enterProgress = 0.0;
        enterAnimation.start();
    }

    function resetEnter() {
        enterAnimation.stop();
        root.enterProgress = 1.0;
        root.enterFromX = 0.0;
    }

    function resetZoom() {
        root.zoomScale = 1.0;
        root.panX = 0.0;
        root.panY = 0.0;
    }

    function formatMs(ms) {
        var totalSec = Math.max(0, Math.floor((ms || 0) / 1000));
        var m = Math.floor(totalSec / 60);
        var s = totalSec % 60;
        return m + ":" + (s < 10 ? "0" : "") + s;
    }

    property string _lastImageBase: ""

    onImageSourceChanged: {
        var src = root.imageSource || "";
        var q = src.indexOf("?");
        var base = q >= 0 ? src.slice(0, q) : src;
        if (base !== root._lastImageBase) {
            root._lastImageBase = base;
            resetZoom();
        }
    }

    // -------------------------------------------------------------- 图片显示与缩放平移
    Item {
        id: imageStage
        anchors.fill: parent
        visible: !root.isVideo
        opacity: root.contentOpacity
        clip: true

        Image {
            id: picture
            width: imageStage.width
            height: imageStage.height
            x: root.panX
            y: root.panY
            scale: root.zoomScale
            transformOrigin: Item.Center
            source: root.isVideo ? "" : root.imageSource
            visible: !root.isVideo && root.animationSource === ""
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            cache: false
            smooth: true
            mipmap: true

            Behavior on scale {
                NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
            }
        }

        // 动图：交给 Qt 自己按帧播放，缩放/平移与静态图保持一致
        AnimatedImage {
            id: animated
            width: imageStage.width
            height: imageStage.height
            x: root.panX
            y: root.panY
            scale: root.zoomScale
            transformOrigin: Item.Center
            source: root.isVideo ? "" : root.animationSource
            visible: !root.isVideo && root.animationSource !== ""
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            cache: false
            smooth: true
            playing: root.active && visible

            Behavior on scale {
                NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
            }
        }

        MouseArea {
            id: imgMouse
            anchors.fill: parent
            enabled: root.active && !root.isVideo && root.imageSource !== ""
            hoverEnabled: true
            cursorShape: root.zoomScale > 1.01
                         ? (pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor)
                         : Qt.ArrowCursor

            property real dragStartX: 0
            property real dragStartY: 0
            property real panStartX: 0
            property real panStartY: 0

            onPressed: function (mouse) {
                dragStartX = mouse.x;
                dragStartY = mouse.y;
                panStartX = root.panX;
                panStartY = root.panY;
            }

            onPositionChanged: function (mouse) {
                if (!pressed || root.zoomScale <= 1.01)
                    return;
                var maxX = imageStage.width * (root.zoomScale - 1.0) * 0.55;
                var maxY = imageStage.height * (root.zoomScale - 1.0) * 0.55;
                var nx = panStartX + (mouse.x - dragStartX);
                var ny = panStartY + (mouse.y - dragStartY);
                root.panX = Math.max(-maxX, Math.min(maxX, nx));
                root.panY = Math.max(-maxY, Math.min(maxY, ny));
            }

            onDoubleClicked: {
                if (Math.abs(root.zoomScale - 1.0) > 0.05) {
                    root.resetZoom();
                } else {
                    root.zoomScale = 2.0;
                    root.panX = 0;
                    root.panY = 0;
                }
            }

            onWheel: function (wheel) {
                var prev = root.zoomScale;
                var factor = wheel.angleDelta.y > 0 ? 1.18 : (1.0 / 1.18);
                var next = Math.max(0.5, Math.min(8.0, prev * factor));
                root.zoomScale = next;
                if (next <= 1.01) {
                    root.panX = 0;
                    root.panY = 0;
                } else if (prev > 0) {
                    // 跟随光标位置缩放：保持光标下的画面点原地不动
                    var cx = imageStage.width * 0.5;
                    var cy = imageStage.height * 0.5;
                    var dx = wheel.x - cx - root.panX;
                    var dy = wheel.y - cy - root.panY;
                    var ratio = next / prev;
                    var maxX = imageStage.width * (next - 1.0) * 0.55;
                    var maxY = imageStage.height * (next - 1.0) * 0.55;
                    var nx = wheel.x - cx - dx * ratio;
                    var ny = wheel.y - cy - dy * ratio;
                    root.panX = Math.max(-maxX, Math.min(maxX, nx));
                    root.panY = Math.max(-maxY, Math.min(maxY, ny));
                }
                wheel.accepted = true;
            }
        }
    }

    // -------------------------------------------------------------- 视频播放与控制条
    Item {
        id: videoStage
        anchors.fill: parent
        visible: root.isVideo
        opacity: root.contentOpacity
        onVisibleChanged: if (typeof viewerBridge !== "undefined" && viewerBridge)
            viewerBridge.setVideoDisplayed(visible && root.active)
        Component.onDestruction: if (typeof viewerBridge !== "undefined" && viewerBridge)
            viewerBridge.setVideoDisplayed(false)

        MediaPlayer {
            id: player
            source: root.isVideo ? root.videoSource : ""
            videoOutput: videoOut
            audioOutput: AudioOutput {
                id: audioOut
                muted: true
                volume: 0.85
            }
            loops: MediaPlayer.Infinite
        }

        VideoOutput {
            id: videoOut
            anchors.fill: parent
            fillMode: VideoOutput.PreserveAspectFit
        }
        HdrBadge {
            video: videoOut
            active: root.isVideo && typeof viewerBridge !== "undefined" && viewerBridge !== null
                    && String(viewerBridge.videoHdr || "") !== ""
            trigger: (typeof viewerBridge !== "undefined" && viewerBridge)
                     ? viewerBridge.currentMediaId : 0
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.togglePlayback()
        }

        // 悬浮视频控制条（位于底栏上方）
        Rectangle {
            id: videoCtrlBar
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 82
            width: Math.max(240, Math.min(460, parent.width - 48))
            height: 38
            radius: Tokens.radiusL
            color: Tokens.surface
            border.width: 1
            border.color: Tokens.separator
            opacity: 0.94

            // 吸收控制条背景区域的点击，防止穿透到视频画面误触发播放/暂停
            MouseArea {
                anchors.fill: parent
                onClicked: {}
            }

            Row {
                anchors.fill: parent
                anchors.leftMargin: Tokens.spaceM
                anchors.rightMargin: Tokens.spaceM
                spacing: Tokens.spaceS

                GlassButton {
                    anchors.verticalCenter: parent.verticalCenter
                    text: player.playbackState === MediaPlayer.PlayingState ? "暂停" : "播放"
                    fontSize: Tokens.fontCaption
                    horizontalPadding: 10
                    verticalPadding: 0
                    height: 24
                    onClicked: root.togglePlayback()
                }

                // 进度条
                Item {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(80, videoCtrlBar.width - 210)
                    height: 24

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: 4
                        radius: 2
                        color: Tokens.fillHover

                        Rectangle {
                            height: parent.height
                            radius: 2
                            color: Tokens.accent
                            width: player.duration > 0
                                   ? parent.width * Math.min(1, Math.max(0, player.position / player.duration))
                                   : 0
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        function seekTo(xPos) {
                            if (player.duration > 0 && width > 0) {
                                var ratio = Math.max(0, Math.min(1, xPos / width));
                                player.position = Math.round(player.duration * ratio);
                            }
                        }
                        onPressed: function (mouse) { seekTo(mouse.x); }
                        onPositionChanged: function (mouse) { if (pressed) seekTo(mouse.x); }
                    }
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.formatMs(player.position) + "/" + root.formatMs(player.duration)
                    font.family: Tokens.fontMono
                    font.pixelSize: Tokens.fontCaption
                    color: Tokens.textSecondary
                }

                GlassButton {
                    anchors.verticalCenter: parent.verticalCenter
                    text: audioOut.muted ? "静音" : "有声"
                    fontSize: Tokens.fontCaption
                    horizontalPadding: 8
                    verticalPadding: 0
                    height: 24
                    onClicked: audioOut.muted = !audioOut.muted
                }
            }
        }
    }

    // 用户是否主动暂停过：播放保障定时器不会把用户故意暂停的视频重新拉起
    property bool userPaused: false

    // 切换后的短时播放保障：首次进入查看器时，MediaPlayer.source 的绑定
    // 常常晚于 onVideoSourceChanged 生效，那一次 play() 会落空，之后没有
    // 人再补 —— 表现为「第一张视频不播，切走再切回才好」。这里补几次，
    // 一旦进入 PlayingState 立刻收手；用户主动暂停时不干预。
    Timer {
        id: playGuard
        interval: 80
        repeat: true
        running: false
        property int attempts: 0
        function arm() {
            attempts = 15;
            if (!running)
                start();
        }
        onTriggered: {
            if (!root.active || !root.isVideo || root.userPaused)
                return;
            if (player.playbackState !== MediaPlayer.PlayingState)
                player.play();
            if (player.playbackState === MediaPlayer.PlayingState)
                stop();
            else if (--attempts <= 0)
                stop();
        }
    }

    function togglePlayback() {
        if (player.playbackState === MediaPlayer.PlayingState) {
            root.userPaused = true;
            player.pause();
        } else {
            root.userPaused = false;
            player.play();
        }
    }

    function syncPlayback() {
        root.userPaused = false;
        if (root.active && root.isVideo) {
            player.play();
            playGuard.arm();
        } else {
            player.stop();
            playGuard.stop();
        }
    }

    onActiveChanged: {
        syncPlayback()
        if (typeof viewerBridge !== "undefined" && viewerBridge)
            viewerBridge.setVideoDisplayed(root.isVideo && root.active)
    }
    onIsVideoChanged: syncPlayback()
    onVideoSourceChanged: syncPlayback()
    Component.onDestruction: player.stop()
}
