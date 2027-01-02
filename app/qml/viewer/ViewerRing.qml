import QtQuick
import QtMultimedia
import glass

/*
 * ViewerRing —— 查看器中央舞台：圆环粗选片（ring） + 单张详细预览（detail）。
 *
 * 双模式
 *   * ring   ：当前图居中、左右邻图露出约 12%，点击任意一张卡片 → 该图进入详细预览；
 *   * detail ：当前图放大到接近满屏，可滚轮缩放 / 拖拽平移 / 双击 1x-2x；
 *   * 空格在两种模式间切换；切换有过渡动画：中心图缩放，同时两侧图片滑入 / 滑出
 *     （detail → ring 时中心先缩小，两侧图片再延迟滑进来）。
 *   * 圆环模式翻页从当前画面连续滚动过渡（单步缓动 / 连翻巡航）；
 *     单张详情模式翻页一律硬切，没有任何过渡动画，零等待直接换图。
 *   * 标记过渡只在圆环模式播放（收藏向上滑出、删除向下滑出、待定后撤）；
 *     单张详情模式标记前进同样硬切。
 *
 * 性能
 *   * 固定 5 个卡片槽位（±2 足以覆盖可见范围 |d|<1.6），只做 x / scale / opacity；
 *   * 卡片尺寸、步距、detail 缩放比都在 reconcile / 缩放时预计算进数组，
 *     每帧只做几次纯数值运算，不在绑定里反复调 fit 函数；
 *   * 邻图只显示静态帧；动图 / 视频只在详细预览里播放。
 */
Item {
    id: ring

    property var bridge: null
    property bool active: false
    // controlled=true 时由外部（Studio Darkroom）统一驱动 mode / detailMix /
    // 可见性，圆环自身不强制视频切详细、也不接管视频播放。
    property bool controlled: false
    property bool internalVideo: true
    // Zero retains the classic viewer's unrestricted fit.
    property string turns: "00000"
    onTurnsChanged: if (active) refreshGeometry.restart()
    property real pixelDensityLimit: 0
    onPixelDensityLimitChanged: if (active) refreshGeometry.restart()
    // The Studio loader can disappear in the same event as a size/rotation
    // change. An owned timer drops the pending update along with this view.
    Timer {
        id: refreshGeometry
        interval: 0
        onTriggered: if (ring.active) ring.reconcile()
    }

    // ring = 圆环粗选片；detail = 单张详细预览
    property string mode: "ring"
    // 0 = 完全圆环；1 = 完全单张详情（由 modeAnim 平滑驱动）
    property real detailMix: 0.0

    // 中心卡片缩放 / 平移（仅 detail 模式）
    property real zoomScale: 1.0
    property bool actualPixels: false
    property bool instantBrowse: false
    property bool comparing: false
    readonly property real fitWidth: fitDetailW((currentInfo.width || 4) / (currentInfo.height || 3))
    readonly property real nativeZoom: (currentInfo.width || fitWidth) / Math.max(1, fitWidth * Screen.devicePixelRatio)
    function showPixels() {
        enterDetail(false);
        actualPixels = true;
        zoomScale = nativeZoom;
        panX = panY = 0;
    }
    onNativeZoomChanged: if (actualPixels) zoomScale = nativeZoom
    property real panX: 0.0
    property real panY: 0.0

    // 连续位置：静止时等于当前图片的逻辑位置，切换时平滑追踪 targetPos
    property real centerPos: 0.0
    property real targetPos: 0.0

    readonly property int currentIndex: bridge ? Number(bridge.currentIndex) : -1
    readonly property int currentCount: bridge ? Number(bridge.count || 0) : 0
    readonly property bool hasContent: currentCount > 0 && currentIndex >= 0
    readonly property var currentInfo: bridge ? bridge.current : ({})
    readonly property bool isVideo: hasContent && String(currentInfo.kind || "image") === "video"
    readonly property string currentVideoSource:
        (isVideo && bridge) ? String(bridge.videoSource || "") : ""
    readonly property bool settled: Math.abs(targetPos - centerPos) < 0.02
    // 放大后两侧邻图自动淡出，避免干扰中心画面
    readonly property real sideFade:
        zoomScale <= 1.01 ? 1.0 : Math.max(0.0, 1.0 - (zoomScale - 1.0) / 0.5)
    // ring → detail 时两侧滑出；detail → ring 时中心先缩小（前 45%），两侧再滑入
    readonly property real ringMix: 1.0 - detailMix
    readonly property real sideShow:
        Math.max(0.0, Math.min(1.0, (ringMix - 0.45) / 0.55))

    // -------------------------------------------------------------- 卡片槽状态
    readonly property int slotCount: 5
    readonly property int halfWindow: 2
    property var slotIndex: [-1, -1, -1, -1, -1]
    property var slotUrl: ["", "", "", "", ""]
    property var slotAspect: [1.3333, 1.3333, 1.3333, 1.3333, 1.3333]
    property var slotKind: ["image", "image", "image", "image", "image"]
    property var slotAnim: ["", "", "", "", ""]
    property var slotDur: [0, 0, 0, 0, 0]
    // Studio 传入的标记查询函数（返回 fav / delete / pending 或空），用于常驻角标
    property var markResolver: null
    property var slotMark: ["", "", "", "", ""]
    // 预计算几何（只剩纯数值绑定，不在每帧调函数）
    property var slotW: [1, 1, 1, 1, 1]
    property var slotH: [1, 1, 1, 1, 1]
    property var slotDW: [1, 1, 1, 1, 1]
    property var slotDH: [1, 1, 1, 1, 1]
    property var slotStep: [1, 1, 1, 1, 1]

    property bool _initialized: false
    property int _lastTarget: -1
    // 上一张的逻辑坐标（跳过已标记项之后的坐标）：判断相邻步进必须用它，
    // 否则删掉中间一张后 A↔C 的原始索引差 2 会被误判成瞬切。
    property real _lastTargetPos: 0.0
    // 移动过程中收到高清替换通知先攒着，等圆环停稳再换纹理，避免运动中途掉帧
    property bool _urlsPending: false
    // 高速连翻检测：连续翻页时不能攒 URL，否则整段滑动都是透明占位
    property real _lastNavMs: 0
    property bool _rapidNav: false

    // 已被标记并滑出圆环的索引（标记删除 / 收藏并前进后不再占位）。
    // 逻辑坐标 lpos(idx) = idx - 比 idx 小的跳过项数量；圆环按逻辑坐标排布，
    // 删掉中间一张后左邻图仍留在左位，不会留下空位。
    // 跳过集合由 bridge 统一维护，避免每次翻图在 JS 里扫描全部标记。
    // 每个槽位的逻辑坐标（reconcile 时算好，卡片只读这个数组）
    property var slotPos: [0, 1, 2, 3, 4]

    // -------------------------------------------------------------- 标记过渡
    // 收藏和删除沿用同步滑出，待定使用独立的后撤和补位曲线。
    property bool markSlideActive: false
    property real markProgress: 0
    property int markDir: 0     // 收藏 -1，待定 0，删除 1
    property bool restoring: false
    property int markOutIndex: -1
    property int markInIndex: -1
    property real startOffset: 0
    property real startOpacity: 1
    property bool fromNavigation: false
    property real reverseFrom: 1
    // 连续标记时借用不可见的 -2 槽，让上一次动作的尾帧在原位淡出。
    property var trail: null
    // Studio 标记盖章：翻页时在旧卡上直接盖章（★ / ✕ / …），卡片留在原序列
    property int stampIndex: -1
    property string stampKind: ""
    property real stampProgress: 0
    function stampMark(kind) {
        if (!active || mode !== "ring") return
        if (kind !== "fav" && kind !== "delete" && kind !== "pending") return
        stampAnim.stop()
        stampIndex = currentIndex
        stampKind = String(kind)
        stampProgress = 0
        stampAnim.restart()
    }
    function finishStamp() {
        stampIndex = -1
        stampKind = ""
        stampProgress = 0
    }
    NumberAnimation {
        id: stampAnim
        target: ring
        property: "stampProgress"
        from: 0
        to: 1
        duration: 300
        easing.type: Easing.OutCubic
        onFinished: ring.finishStamp()
    }

    function smooth(t) {
        t = Math.min(1, Math.max(0, t));
        return t * t * (3 - 2 * t);
    }

    readonly property real refill: markDir === 0 ? smooth((markProgress - 0.10) / 0.90)
                                                  : markProgress
    readonly property real shift: restoring ? -refill : 1 - refill

    function startMarkSlide(index, state, reverse) {
        if (!state || instantBrowse || comparing || !active)
            return;
        // 单张详情模式：翻页与标记前进都直接硬切，不播任何过渡动画。
        if (mode !== "ring")
            return;
        var next = bridge.neighbor(index, 1, 1);
        if (next < 0)
            return;
        var rewind = reverse && markSlideActive && !restoring && markOutIndex === index;
        var from = reverse ? (rewind ? markProgress : 1) : 0;
        var interrupted = markSlideActive || navAnim.running;
        if (!rewind) {
            trail = null;
            fromNavigation = navAnim.running;
            if (!reverse && markSlideActive && !restoring) {
                var prevSlot = slotIndex.indexOf(markOutIndex);
                var prev = prevSlot >= 0 ? cardRepeater.itemAt(prevSlot) : null;
                if (prev && prev.visible && prev.opacity > 0.04) {
                    trail = { index: markOutIndex, y: prev.y, opacity: prev.opacity,
                              direction: markDir };
                }
            }
            // 连按时从尚未落位的图片位置接续，不让它先跳回中心。
            var slot = slotIndex.indexOf(index);
            var old = slot >= 0 ? cardRepeater.itemAt(slot) : null;
            startOffset = !reverse && old && Math.abs(old.d) < 2 ? old.d : 0;
            startOpacity = !reverse && old ? old.opacity : 1;
        }
        navAnim.stop();
        markSlideAnim.stop();
        restoring = reverse;
        reverseFrom = reverse ? Math.max(0.001, from) : 1;
        markOutIndex = index;
        markInIndex = next;
        markDir = state === "pending" ? 0 : (state === "delete" ? 1 : -1);
        markProgress = from;
        markSlideActive = true;
        var ms = markDir === 0 ? (reverse ? 360 : 380) : 300;
        markSlideAnim.duration = rewind ? Math.max(80, Math.round(ms * from))
                                        : (interrupted ? 155 : ms);
        markSlideAnim.from = from;
        markSlideAnim.to = reverse ? 0 : 1;
        markSlideAnim.start();
    }

    function clearMarkSlide() {
        markSlideAnim.stop();
        markSlideActive = false;
        trail = null;
        markOutIndex = -1;
        markInIndex = -1;
        restoring = false;
        markProgress = 0;
    }

    function finishMarkSlide() {
        if (!markSlideActive) return;
        clearMarkSlide();
        _urlsPending = false;
        reconcile();
    }

    NumberAnimation {
        id: markSlideAnim
        target: ring
        property: "markProgress"
        easing.type: ring.markDir === 0 ? Easing.Linear
                                       : (ring.restoring ? Easing.InCubic : Easing.OutCubic)
        onFinished: ring.finishMarkSlide()
    }

    // -------------------------------------------------------------- 几何工具
    function _fitDims(a, wf, hf) {
        var W = Math.max(1, ring.width);
        var H = Math.max(1, ring.height);
        var aa = a > 0.01 ? a : 1.3333334;
        var w = W * wf;
        var h = w / aa;
        if (h > H * hf) {
            h = H * hf;
            w = h * aa;
        }
        return [w, h];
    }

    function fitW(a) { return _fitDims(a, 0.80, 0.84)[0]; }
    function fitH(a) { return _fitDims(a, 0.80, 0.84)[1]; }
    function fitDetailW(a) { return _fitDims(a, 0.94, 0.90)[0]; }
    function fitDetailH(a) { return _fitDims(a, 0.94, 0.90)[1]; }

    function _recomputeGeom(originalWidths) {
        var W = Math.max(1, ring.width);
        var wArr = [1, 1, 1, 1, 1];
        var hArr = [1, 1, 1, 1, 1];
        var dwArr = [1, 1, 1, 1, 1];
        var dhArr = [1, 1, 1, 1, 1];
        var stepArr = [1, 1, 1, 1, 1];
        for (var k = 0; k < ring.slotCount; ++k) {
            var a = Number(ring.slotAspect[k]) || 1.3333334;
            const swapped = Number(turns[k]) % 2
            const originalWidth = swapped ? originalWidths[k] / a : originalWidths[k]
            if (swapped) a = 1 / a
            var r = ring._fitDims(a, 0.80, 0.84);
            var rd = ring._fitDims(a, 0.94, 0.90);
            if (pixelDensityLimit > 0 && originalWidths[k] > 0) {
                const limit = originalWidth / pixelDensityLimit
                if (r[0] > limit) r = [limit, limit / a]
                if (rd[0] > limit) rd = [limit, limit / a]
            }
            wArr[k] = r[0];
            hArr[k] = r[1];
            dwArr[k] = rd[0];
            dhArr[k] = rd[1];
            stepArr[k] = W * 0.38 + (r[0] * 0.5904) * 0.5;
        }
        ring.slotW = wArr;
        ring.slotH = hArr;
        ring.slotDW = dwArr;
        ring.slotDH = dhArr;
        ring.slotStep = stepArr;
    }

    // -------------------------------------------------------------- 命令式布局
    // 每帧直接写 5 张卡片的 x / y / scale / opacity / rotation / z，
    // 取代旧版「每张卡片二十多条声明式绑定随 centerPos 逐帧重算」；
    // 只在静止 / 动画 / 标记过渡时调用，静止时零开销。
    function _syncCards() {
        var W = Math.max(1, ring.width);
        var H = Math.max(1, ring.height);
        var mix = ring.detailMix;
        var cp = ring.centerPos;
        var markActive = ring.markSlideActive;
        var markOutIdx = ring.markOutIndex;
        var markProg = ring.markProgress;
        var direction = ring.markDir;
        var shift = direction === 0 ? ring.shift : (restoring ? -markProg : 1 - markProg);
        var retreat = 1 - Math.pow(1 - markProg, 3);
        // 未到中央就被标记的图片，撤销落点仍须回到中央。
        var carry = (1 - smooth(markProg / 0.55))
                  * (restoring ? smooth(markProg / reverseFrom) : 1);
        var drift = ring.startOffset * carry;
        var sideOpacity = ring.sideShow * ring.sideFade;
        var sideScale = 1.0 - 0.25 * mix;
        var cur = ring.currentIndex;
        for (var k = 0; k < ring.slotCount; ++k) {
            var card = cardRepeater.itemAt(k);
            if (!card)
                continue;
            var idx = Number(ring.slotIndex[k]);
            if (idx < 0) {
                card.d = 999.0;
                card.opacity = 0.0;
                card.visible = false;
                continue;
            }
            if (ring.trail && idx === ring.trail.index) {
                var age = restoring ? 2 * reverseFrom - markProg : markProg;
                var fade = smooth(age / 0.72);
                card.y = ring.trail.y + ring.trail.direction * H * 0.16 * fade;
                card.z = 8;
                card.opacity = ring.trail.opacity * (1 - fade);
                card.visible = card.opacity > 0.01;
                continue;
            }
            var cw = Number(ring.slotW[k]) || 100;
            var ch = Number(ring.slotH[k]) || 80;
            var dw = Number(ring.slotDW[k]) || cw;
            var dh = Number(ring.slotDH[k]) || ch;
            var step = Number(ring.slotStep[k]) || 100;
            var d = Number(ring.slotPos[k]) - cp;
            if (markActive && markOutIdx >= 0 && idx > markOutIdx)
                d += shift;
            var isMarkOut = markActive && idx === markOutIdx;
            var replacing = markActive && idx === ring.markInIndex;
            if (isMarkOut) d = drift;
            else if (markActive && (ring.fromNavigation || idx > markOutIdx)) d += drift;
            var ad = Math.abs(d);
            var clampD = Math.min(1.0, ad);
            var isCenter = idx === cur;
            var shade = 0.16 * clampD;
            var depth = 1 - 0.7 * clampD;
            var s = 1.0 - 0.28 * clampD;
            var xs = s * (1.0 - 0.18 * clampD);
            var ys = s;
            var scx;
            var scy;
            var op;
            var z;
            var rot;
            var fullX = xs * (1 - mix) + dw / cw * mix;
            var fullY = ys * (1 - mix) + dh / ch * mix;
            var dx = d * step;
            var dy = ad * H * 0.012 * (1 - mix);
            rot = -d * 2.4 * clampD * (1 - mix);
            z = 10 - Math.min(9, ad * 5);
            op = ad <= 1 ? 1 - 0.4 * ad : Math.max(0, 1.6 - ad);
            if (isMarkOut) {
                var scaleOut;
                dx *= 1 - 0.78 * mix;
                op = 1 - (1 - ring.startOpacity) * carry;
                if (direction === 0) {
                    // 待定始终在补位图后面，中心不作垂直位移。
                    scaleOut = 1 - 0.28 * retreat;
                    shade += 0.40 * retreat;
                    depth *= 1 - retreat;
                    op *= 1 - smooth((markProg - 0.32) / 0.65);
                    z = 9;
                } else {
                    // 旧版轨迹：保持原尺寸、沿中心线滑出，右图同步补位。
                    dy += direction * H * 0.95 * markProg;
                    scaleOut = 1;
                    op *= 1 - 0.22 * markProg;
                    z = 13;
                }
                scx = fullX * scaleOut;
                scy = fullY * scaleOut;
            } else if (replacing && direction === 0) {
                // 详情态从右侧近距离淡入；圆环态直接复用已经显示的右邻图。
                var rest = 1 - clampD;
                var settle = 1 + 0.008 * Math.sin(Math.PI * rest) * rest;
                scx = fullX * settle * (1 - mix * 0.055 * clampD);
                scy = fullY * settle * (1 - mix * 0.055 * clampD);
                dx *= 1 - 0.78 * mix;
                op *= 1 - mix * smooth(clampD);
                z = 11;
            } else {
                scx = isCenter ? fullX : xs * sideScale;
                scy = isCenter ? fullY : ys * sideScale;
                if (!isCenter) {
                    dx *= 1 + 0.9 * mix;
                    dy += ad * H * 0.08 * mix;
                    op *= sideOpacity;
                }
            }
            card.x = (W - cw) * 0.5 + dx;
            card.y = (H - ch) * 0.5 + dy;
            card.shade = shade;
            card.depth = depth * (1 - mix * 0.65);
            card.d = d;
            card.z = z;
            card.opacity = op;
            card.rotation = rot;
            // 按卡片宽度限制透视幅度，宽屏下保持近侧边缘稳定。
            card.yaw = Math.max(-1, Math.min(1, d)) * Math.min(9, 7200 / cw) * (1 - mix);
            card.visible = cw > 1 && op > 0.01;
            card.setScale(scx, scy);
        }
    }

    function resetZoom() {
        ring.actualPixels = false;
        ring.zoomScale = 1.0;
        ring.panX = 0.0;
        ring.panY = 0.0;
    }

    // -------------------------------------------------------------- 模式切换
    function setMode(next, animated) {
        if (ring.controlled)
            return;
        var m = (next === "detail") ? "detail" : "ring";
        if (navAnim.running) {
            navAnim.stop();
            centerPos = targetPos;
            _applyPendingUrls();
        }
        if (m === "ring")
            ring.resetZoom();
        var changed = (ring.mode !== m);
        ring.mode = m;
        var target = (m === "detail") ? 1.0 : 0.0;
        if (animated === false) {
            modeAnim.stop();
            ring.detailMix = target;
            ring._syncCards();
        } else if (Math.abs(ring.detailMix - target) > 0.001) {
            modeAnim.stop();
            modeAnim.from = ring.detailMix;
            modeAnim.to = target;
            modeAnim.start();
        } else {
            ring._syncCards();
        }
        if (changed)
            ring.syncPlayback();
    }

    function enterDetail(animated) {
        setMode("detail", animated !== false);
    }

    function enterRing(animated) {
        setMode("ring", animated !== false);
    }

    function toggleMode() {
        if (ring.mode === "detail")
            ring.enterRing(true);
        else
            ring.enterDetail(true);
    }

    NumberAnimation {
        id: modeAnim
        target: ring
        property: "detailMix"
        duration: 380
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [0.26, 0.08, 0.18, 1, 1, 1]
        onFinished: ring._syncCards()
    }

    onZoomScaleChanged: requestLayout()

    // -------------------------------------------------------------- 点击命中
    // 返回屏幕坐标 (x, y) 命中的卡片索引；空白处返回 -1。
    function indexAt(x, y) {
        var best = -1;
        var bestZ = -1;
        for (var k = 0; k < slotCount; ++k) {
            var card = cardRepeater.itemAt(k);
            if (!card || !card.visible || card.opacity < 0.1 || card.z <= bestZ
                    || (trail && card.cardIndex === trail.index)
                    || (markSlideActive && card.cardIndex === markOutIndex && !restoring))
                continue;
            var point = card.mapFromItem(ring, x, y);
            if (card.contains(point)) {
                bestZ = card.z;
                best = card.cardIndex;
            }
        }
        return best;
    }

    // -------------------------------------------------------------- 卡片窗口
    function _metaFor(idx) {
        if (!ring.bridge || idx < 0)
            return null;
        var info = ring.bridge.ringItem(idx);
        if (!info || info.mediaId === undefined || info.mediaId === null)
            return null;
        return info;
    }

    // -------------------------------------------------------------- 跳过集合 / 逻辑坐标
    function _logicalPosFor(idx) {
        return ring.bridge ? ring.bridge.logicalPosition(idx) : idx;
    }

    function _neighborRaw(start, dir, steps) {
        return ring.bridge ? ring.bridge.neighbor(start, dir, steps) : -1;
    }

    // 卡片相对圆环中心的连续偏移（含标记过渡期间旧布局 → 新布局的平滑修正）
    function _cardD(idx) {
        var d = ring._logicalPosFor(idx) - ring.centerPos;
        if (ring.markSlideActive && ring.markOutIndex >= 0 && idx > ring.markOutIndex)
            d += ring.shift;
        return d;
    }

    // 重新对齐 5 个槽位：保留仍在新窗口内的卡片，只给边缘空槽换索引
    function reconcile() {
        var count = ring.currentCount;
        var cur = ring.currentIndex;
        var idxArr = [-1, -1, -1, -1, -1];
        var posArr = [0, 0, 0, 0, 0];
        var urlArr = ["", "", "", "", ""];
        var originalWidths = [];
        var aspArr = [1.3333, 1.3333, 1.3333, 1.3333, 1.3333];
        var kindArr = ["image", "image", "image", "image", "image"];
        var animArr = ["", "", "", "", ""];
        var durArr = [0, 0, 0, 0, 0];
        var markArr = ["", "", "", "", ""];
        if (count > 0 && cur >= 0) {
            // 目标窗口（按逻辑位置 -2..+2）：跳过已滑出的索引
            var desired = [];
            var l2 = ring._neighborRaw(cur, -1, 2);
            var l1 = ring._neighborRaw(cur, -1, 1);
            var r1 = ring._neighborRaw(cur, 1, 1);
            var r2 = ring._neighborRaw(cur, 1, 2);
            if (ring.trail)
                desired.push(ring.trail.index);
            else if (l2 >= 0)
                desired.push(l2);
            if (l1 >= 0)
                desired.push(l1);
            desired.push(cur);
            if (r1 >= 0)
                desired.push(r1);
            if (ring.markSlideActive && !ring.restoring && ring.markOutIndex >= 0) {
                // 过渡期间 +2 槽尚不可见，先留给正在滑出的旧图
                if (ring.markOutIndex !== cur)
                    desired.push(ring.markOutIndex);
            } else if (r2 >= 0) {
                desired.push(r2);
            }
            var wanted = {};
            var k;
            for (k = 0; k < desired.length; ++k)
                wanted[desired[k]] = true;
            var used = {};
            // 1) 保留仍在新窗口内的旧卡片（槽位不变 → URL 不变 → 不重新加载）
            for (k = 0; k < ring.slotCount; ++k) {
                var old = Number(ring.slotIndex[k]);
                if (old >= 0 && wanted[old] && used[old] === undefined) {
                    used[old] = k;
                    idxArr[k] = old;
                }
            }
            // 2) 新进入窗口的索引填入空槽
            for (var i = 0; i < desired.length; ++i) {
                var want = desired[i];
                if (used[want] !== undefined)
                    continue;
                var free = -1;
                for (k = 0; k < ring.slotCount; ++k) {
                    if (idxArr[k] < 0) {
                        free = k;
                        break;
                    }
                }
                if (free < 0)
                    break;
                used[want] = free;
                idxArr[free] = want;
            }
            // 3) 填充元信息 / URL / 逻辑坐标（一次跨语言批量调用，不再逐槽 ringItem）
            var metas = ring.bridge ? ring.bridge.ringItems(idxArr) : [];
            for (k = 0; k < ring.slotCount; ++k) {
                var id = idxArr[k];
                if (id < 0)
                    continue;
                var meta = (metas && k < metas.length) ? metas[k] : null;
                if (!meta || meta.mediaId === undefined || meta.mediaId === null) {
                    idxArr[k] = -1;
                    continue;
                }
                urlArr[k] = String(meta.url || "");
                posArr[k] = ring._logicalPosFor(id);
                var w = Number(meta.width || 0);
                var h = Number(meta.height || 0);
                if (w > 0 && h > 0) originalWidths[k] = w;
                aspArr[k] = (w > 0 && h > 0) ? (w / h) : 1.3333334;
                kindArr[k] = String(meta.kind || "image");
                animArr[k] = String(meta.animationSource || "");
                durArr[k] = Number(meta.duration || 0);
                if (ring.markResolver)
                    markArr[k] = String(ring.markResolver(Number(meta.mediaId)) || "");
            }
        }
        ring.slotIndex = idxArr;
        ring.slotPos = posArr;
        ring.slotUrl = urlArr;
        ring.slotAspect = aspArr;
        ring.slotKind = kindArr;
        ring.slotAnim = animArr;
        ring.slotDur = durArr;
        ring.slotMark = markArr;
        ring._recomputeGeom(originalWidths);
        ring._syncCards();
    }

    // 图片解码完成 / 升级：一次批量取回各槽 URL，只刷新真正变了的槽。
    // 圆环移动中只更新可见卡片（|d| < 1.7），其余攒到停稳再刷新，避免无谓的纹理加载。
    function refreshUrls() {
        if (!ring.bridge)
            return;
        var ids = ring.slotIndex;
        if (!ids || ids.length !== ring.slotCount)
            return;
        var urls = ring.bridge.imageUrlsAt(ids);
        if (!urls || urls.length !== ring.slotCount)
            return;
        var arr = ring.slotUrl.slice();
        var any = false;
        var moving = Math.abs(ring.targetPos - ring.centerPos) > 0.004 || ring.markSlideActive;
        var deferred = false;
        for (var k = 0; k < ring.slotCount; ++k) {
            var id = Number(ids[k]);
            if (id < 0)
                continue;
            var url = String(urls[k] || "");
            if (url === "" || url === arr[k])
                continue;
            // 已有预览图时推迟高清替换，空槽和首帧立即补上。
            var slot = cardRepeater.itemAt(k);
            if (moving && slot && !(ring._rapidNav && id === ring.currentIndex)
                    && (Math.abs(slot.d) >= 1.7
                    || (!ring._rapidNav && slot.hasPreview))) {
                deferred = true;
                continue;
            }
            arr[k] = url;
            any = true;
        }
        if (any)
            ring.slotUrl = arr;
        if (deferred)
            ring._urlsPending = true;
    }

    function _handleIndex(idx) {
        if (idx < 0) {
            navAnim.stop();
            clearMarkSlide();
            ring._lastNavMs = 0;
            ring._initialized = false;
            ring._lastTarget = -1;
            ring._lastTargetPos = 0.0;
            ring.targetPos = 0.0;
            ring.centerPos = 0.0;
            ring.resetZoom();
            ring.reconcile();
            return;
        }
        var prev = ring._lastTarget;
        var nowMs = Date.now();
        var elapsed = nowMs - ring._lastNavMs;
        ring._rapidNav = ring._lastNavMs > 0 && elapsed < 160;
        ring._lastNavMs = nowMs;

        var markContinue = markSlideActive && idx === (restoring ? markOutIndex : markInIndex);
        if (markSlideActive && !markContinue)
            clearMarkSlide();
        var target = ring._logicalPosFor(idx);
        if (markContinue) {
            navAnim.stop();
            // 逻辑坐标不变：新旧中心与右邻图留在原位，交给 markProgress 同步让位
            ring.centerPos = target;
            ring.targetPos = target;
            ring._lastTarget = idx;
            ring._lastTargetPos = target;
            ring._initialized = true;
            ring.resetZoom();
            ring.reconcile();
            return;
        }
        var jump = Math.abs(target - ring.centerPos);
        // 相邻单步保留完整行程。连翻时沿用上一帧位置，限制最远追赶距离。
        // 单张详情（detail）模式硬切：直接落到目标位置，不启动任何过渡动画；
        // 圆环（ring）模式保留连续滚动动画。
        var instant = !_initialized || prev < 0 || !active || comparing || instantBrowse
                      || actualPixels || zoomScale !== 1
                      || mode === "detail"
                      || Math.abs(target - _lastTargetPos) > 1 || jump < 0.001;
        targetPos = target;
        if (instant) {
            navAnim.stop()
            centerPos = target
        } else if (_rapidNav && Math.abs(target - _lastTargetPos) === 1) {
            navAnim.follow(elapsed, target - _lastTargetPos)
        } else {
            navAnim.stop()
            singleStep.from = centerPos
            singleStep.to = target
            singleStep.duration = 260
            singleStep.start()
        }
        ring._lastTarget = idx;
        ring._lastTargetPos = target;
        ring._initialized = true;
        // 双图对比更换右图时保留同步视口
        if (!ring.comparing) ring.resetZoom();
        ring.reconcile();
        // 视频与图片一致：圆环模式只看封面/时长，由用户进入详细模式后再播放。
    }

    function _syncFromBridge() {
        var cur = ring.currentIndex;
        if (cur < 0) {
            navAnim.stop();
            clearMarkSlide();
            ring._lastNavMs = 0;
            ring._initialized = false;
            ring._lastTarget = -1;
            ring._lastTargetPos = 0.0;
            ring.targetPos = 0.0;
            ring.centerPos = 0.0;
            ring.reconcile();
            return;
        }
        if (!ring._initialized || ring._lastTarget !== cur) {
            ring._handleIndex(cur);
        } else {
            // 核对清单取消前面照片的标记时，当前索引没变，逻辑位置却变了。
            var position = ring._logicalPosFor(cur);
            if (position !== ring._lastTargetPos) {
                navAnim.stop();
                ring._lastTargetPos = position;
                ring.targetPos = position;
                ring.centerPos = position;
            }
            ring.reconcile();
        }
    }

    onWidthChanged: if (visible) ring.reconcile()
    onHeightChanged: if (visible) ring.reconcile()
    onVisibleChanged: {
        if (visible)
            ring._syncFromBridge();
    }

    Component.onCompleted: _syncFromBridge()

    function _applyPendingUrls() {
        if (ring._urlsPending) {
            ring._urlsPending = false;
            ring.refreshUrls();
        }
    }

    Connections {
        target: ring.bridge
        function onMetadataChanged() {
            if (ring.active) ring._syncFromBridge();
        }
        function onOrderChanged() {
            ring._initialized = false;
            ring._lastTarget = -1;
            ring._lastTargetPos = 0.0;
            ring._lastNavMs = 0;
            navAnim.stop();
            ring.clearMarkSlide();
        }
        function onCurrentChanged(index) {
            ring._handleIndex(Number(index));
        }
        function onMarkAdvance(index, state) {
            if (ring.active && Number(index) === ring.currentIndex)
                ring.startMarkSlide(Number(index), String(state), false);
        }
        function onMarkRestored(index, state) {
            ring.startMarkSlide(Number(index), String(state), true);
        }
        function onImageChanged(mediaId, version) {
            // 连翻可能只持续一两帧，目标图不等下一次定时器。
            if (ring.active && ring._rapidNav && ring.targetPos !== ring.centerPos) {
                ring.refreshUrls()
                return
            }
            // 同一帧的解码通知合并处理，下一张首帧无需等到动画结束。
            if (!urlThrottleTimer.running)
                urlThrottleTimer.start();
        }
        function onCountChanged() {
            ring.reconcile();
        }
    }

    Timer {
        id: urlThrottleTimer
        // 同一轮事件循环里的多条解码完成通知合并成一次刷新；
        // 压到 4ms 让硬切目标图一解码完就立刻换 URL，不再白等一整帧。
        interval: 4
        repeat: false
        onTriggered: ring.refreshUrls()
    }

    // 动画共用 Qt 的渲染时钟。多个属性同帧变化时只提交一次布局。
    function requestLayout() {
        if (ring.visible) Qt.callLater(ring._syncCards);
    }
    onCenterPosChanged: if (visible) _syncCards()
    // 上下滑出与补位必须在同一个动画采样点更新，避免延迟到下一轮事件。
    onMarkProgressChanged: {
        if (visible && markSlideActive && markDir !== 0)
            _syncCards();
        else
            requestLayout();
    }
    onDetailMixChanged: requestLayout()

    // Rapid navigation keeps its render clock across steps. Correct phase once per
    // input, not every frame: the sawtooth distance to the next integer is not speed.
    QtObject {
        id: navAnim
        readonly property bool running: singleStep.running || cruise.running
        property real period: 50
        property real speed: 0
        property int direction: 0
        function stop() {
            singleStep.stop()
            cruise.stop()
            direction = 0
        }
        function follow(elapsed, sign) {
            singleStep.stop()
            // 连翻最高吃满输入节拍（约一帧一张），不再人为压到 46ms 以上。
            let dt = Math.max(16, Math.min(150, elapsed))
            let continuing = cruise.running && direction === sign
            period = continuing ? period * .82 + dt * .18 : dt
            direction = sign
            let lead = Math.abs(ring.targetPos - ring.centerPos)
            let correction = Math.max(-.12, Math.min(.25, (lead - 1.38) * .38))
            let wanted = (1 + correction) * 1000 / period
            speed = continuing ? speed * .65 + wanted * .35 : wanted
            if (!cruise.running) cruise.start()
        }
    }
    FrameAnimation {
        id: cruise
        onTriggered: {
            let distance = ring.targetPos - ring.centerPos
            let remaining = Math.abs(distance)
            let dt = Math.min(.05, frameTime)
            let travel = dt * navAnim.speed
            // Only brake in the last fraction of a card, after the input stream stops.
            if (remaining < .32)
                travel *= Math.sqrt(remaining / .32)
            if (remaining <= Math.max(.001, travel)) {
                stop()
                ring.centerPos = ring.targetPos
                ring._applyPendingUrls()
            } else if (travel > 0) {
                ring.centerPos += Math.sign(distance) * travel
            }
        }
    }
    NumberAnimation {
        id: singleStep
        target: ring
        property: "centerPos"
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [0.18, 0.66, 0.25, 1, 1, 1]
        onFinished: ring._applyPendingUrls()
    }

    // -------------------------------------------------------------- 圆环卡片
    Repeater {
        id: cardRepeater
        model: ring.slotCount

        delegate: Item {
            id: card
            required property int index

            width: ring.slotW[index]
            height: ring.slotH[index]
            readonly property int cardIndex: Number(ring.slotIndex[index])
            readonly property string url: String(ring.slotUrl[index])
            readonly property string kind: String(ring.slotKind[index])
            readonly property real aspect: Number(ring.slotAspect[index])
            readonly property string animSource: String(ring.slotAnim[index])
            readonly property real durationMs: Number(ring.slotDur[index] || 0) * 1000
            readonly property string markKind: String(ring.slotMark[index] || "")
            readonly property bool valid: cardIndex >= 0
            readonly property bool isCenter: valid && cardIndex === ring.currentIndex
            // 仅同一媒体升级分辨率时保留旧纹理，换槽时不能短暂显示另一张照片。
            readonly property string mediaKey: url.split("?")[0]
            readonly property bool hasPreview: picture.readyKey !== "" && picture.readyKey === mediaKey
            readonly property bool centerActive: isCenter && ring.active

            // 动态布局属性由 ring._syncCards() 命令式写入（不再每帧跑声明式绑定）
            property real shade: 0
            property real yaw: 0
            property real depth: 0
            property real d: 999.0
            readonly property alias xs: scaleT.xScale
            readonly property alias ys: scaleT.yScale
            visible: false
            opacity: 0.0

            function setScale(sx, sy) {
                scaleT.xScale = sx;
                scaleT.yScale = sy;
            }

            Component.onCompleted: ring._syncCards()

            transformOrigin: Item.Center
            transform: [
                Scale {
                    id: scaleT
                    origin.x: card.width / 2
                    origin.y: card.height / 2
                },
                Rotation {
                    origin.x: card.width / 2
                    origin.y: card.height / 2
                    axis { x: 0; y: 1; z: 0 }
                    angle: card.yaw
                }
            ]

            // 复用玻璃组件的解析阴影，不抓取或模糊照片纹理。
            ShaderEffect {
                anchors.fill: parent
                anchors.margins: -32
                visible: card.depth > 0.05 && ring.zoomScale === 1
                         && GraphicsInfo.api !== GraphicsInfo.Software
                fragmentShader: "../glass/shaders/SoftShadow.frag.qsb"
                property vector2d size: Qt.vector2d(width, height)
                property vector2d boxSize: Qt.vector2d(card.width, card.height)
                property real radius: 1
                property color shadowColor: Tokens.shadow
                property real blur: 5 + 12 * card.depth
                property real offsetY: 5 * card.depth
                opacity: Math.min(1, card.depth)
            }

            // 静态图首帧到达前的柔和底板：即使缩略图在路上，也绝不让画面空掉
            Rectangle {
                width: card.width
                height: card.height
                radius: Tokens.radiusM
                color: Tokens.surfaceAlt
                border.width: 1
                border.color: Tokens.separator
                opacity: 0.92
                visible: !card.hasPreview
            }

            // 静态图 / 视频封面 / 动图首帧
            Image {
                id: picture
                property string readyKey: ""
                onStatusChanged: {
                    if (status === Image.Ready)
                        readyKey = (sourceSize.width > 1 || sourceSize.height > 1) ? String(source).split("?")[0] : "";
                    else if (status !== Image.Loading)
                        readyKey = "";
                }
                readonly property int quarterTurns: Number(ring.turns[card.index]) || 0
                rotation: quarterTurns * 90
                width: quarterTurns % 2 ? card.height : card.width
                height: quarterTurns % 2 ? card.width : card.height
                x: (card.width - width) / 2 + (card.centerActive ? ring.panX : 0)
                y: (card.height - height) / 2 + (card.centerActive ? ring.panY : 0)
                scale: card.centerActive ? ring.zoomScale : 1.0
                transformOrigin: Item.Center
                source: card.valid ? card.url : ""
                visible: card.hasPreview && !(card.centerActive && card.animSource !== ""
                           && ring.detailMix > 0.5)
                         && !(card.centerActive && ring.internalVideo && ring.isVideo && ring.detailMix > 0.5)
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                // 换图 / 缩略图升级高清期间继续显示旧纹理，避免异步加载时闪空白
                retainWhileLoading: true
                cache: true
                smooth: true
                mipmap: false
            }

            // 动图：只在详细预览里播放；圆环模式 / 邻图显示静态首帧
            AnimatedImage {
                width: card.width
                height: card.height
                x: card.centerActive ? ring.panX : 0
                y: card.centerActive ? ring.panY : 0
                scale: card.centerActive ? ring.zoomScale : 1.0
                transformOrigin: Item.Center
                source: (card.centerActive && card.animSource !== ""
                         && ring.detailMix > 0.5) ? card.animSource : ""
                visible: source !== ""
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                cache: false
                smooth: true
                playing: card.centerActive && visible && ring.active
            }

            Rectangle {
                anchors.fill: parent
                visible: opacity > 0.001
                color: "black"
                opacity: card.shade
            }

            // 视频角标：圆环模式即可看到时长，播放仍须进入详细模式
            Rectangle {
                visible: card.valid && card.kind === "video"
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: 10
                anchors.bottomMargin: 10
                width: badgeRow.implicitWidth + 16
                height: 26
                radius: 13
                color: "#b3101218"
                border.width: 1
                border.color: "#33ffffff"
                Row {
                    id: badgeRow
                    anchors.centerIn: parent
                    spacing: 5
                    Text {
                        text: "▶"
                        anchors.verticalCenter: parent.verticalCenter
                        color: "#f2f5fa"
                        font.pixelSize: 10
                    }
                    Text {
                        text: card.durationMs > 0 ? ring.formatMs(card.durationMs) : ""
                        visible: text !== ""
                        anchors.verticalCenter: parent.verticalCenter
                        color: "#f2f5fa"
                        font.family: Tokens.fontMono
                        font.pixelSize: 12
                        font.bold: true
                    }
                }
            }

            // 已标记图片常驻角标（★ 收藏 / ✕ 删除 / … 待定）
            Rectangle {
                visible: card.valid && card.markKind !== ""
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.rightMargin: 8
                anchors.topMargin: 8
                width: 26; height: 26; radius: 13
                color: "#cc0f1117"
                border.width: 1
                border.color: "#44ffffff"
                Text {
                    anchors.centerIn: parent
                    text: card.markKind === "fav" ? "★"
                          : card.markKind === "delete" ? "✕" : "…"
                    color: card.markKind === "fav" ? "#ffd15c"
                           : card.markKind === "delete" ? "#ff8a80" : "#f2c14e"
                    font.pixelSize: 14
                    font.bold: true
                }
            }

            // 标记盖章：随卡片翻页移动并在结束时淡出
            Rectangle {
                anchors.fill: parent
                visible: ring.stampIndex === card.cardIndex && ring.stampKind !== ""
                color: "black"
                opacity: visible && ring.stampKind === "delete"
                         ? 0.4 * Math.min(1, ring.stampProgress / 0.35) : 0
            }
            Item {
                anchors.centerIn: parent
                visible: ring.stampIndex === card.cardIndex && ring.stampKind !== ""
                readonly property real q: ring.stampProgress
                opacity: q < 0.72 ? 1 : Math.max(0, 1 - (q - 0.72) / 0.28)
                scale: {
                    const grow = 0.62 + 0.38 * Math.min(1, q / 0.4)
                    const bounce = ring.stampKind === "fav"
                        ? 0.14 * Math.sin(Math.min(1, q / 0.75) * Math.PI) : 0
                    return grow + bounce
                }
                Text {
                    anchors.centerIn: parent
                    text: ring.stampKind === "fav" ? "★"
                          : ring.stampKind === "delete" ? "✕" : "…"
                    color: ring.stampKind === "fav" ? "#ffd15c"
                           : ring.stampKind === "delete" ? "#ff5a52" : "#f2c14e"
                    font.pixelSize: Math.round(Math.max(44, Math.min(card.width, card.height) * 0.38))
                    font.bold: true
                }
            }
        }
    }

    // -------------------------------------------------------------- 视频层（详细预览）
    Item {
        id: videoLayer

        readonly property real aspect: {
            var info = ring.currentInfo || {};
            var w = Number(info.width || 0);
            var h = Number(info.height || 0);
            return (w > 0 && h > 0) ? (w / h) : 1.7777778;
        }
        readonly property real vRingW: ring.fitW(aspect)
        readonly property real vRingH: ring.fitH(aspect)
        readonly property real vDetW: ring.fitDetailW(aspect)
        readonly property real vDetH: ring.fitDetailH(aspect)
        readonly property real mix: ring.detailMix
        readonly property real w: vRingW + (vDetW - vRingW) * mix
        readonly property real h: vRingH + (vDetH - vRingH) * mix
        readonly property real d: (ring.isVideo && ring.currentIndex >= 0)
                                  ? ring._cardD(ring.currentIndex) : 999.0
        readonly property real ad: Math.abs(d)

        x: ring.width * 0.5 + d * (ring.width * 0.38 + vRingW * 0.2952) * (1.0 - mix*0.0)
           - w / 2
        y: ring.height * 0.5 - h / 2
        width: w
        height: h
        z: 12
        visible: ring.internalVideo && ring.isVideo && ring.active && ring.currentVideoSource !== ""
                 && ring.detailMix > 0.02
        opacity: Math.min(1.0, ring.detailMix * 1.25)
        // 视频画面真正显示时才让引擎压住后台泳道（退回圆环 / 切走时恢复）
        onVisibleChanged: if (ring.bridge) ring.bridge.setVideoDisplayed(visible)

        MediaPlayer {
            id: player
            source: (ring.internalVideo && ring.active && ring.isVideo && ring.currentVideoSource !== "")
                    ? ring.currentVideoSource : ""
            videoOutput: videoOut
            audioOutput: AudioOutput {
                id: audioOut
                muted: true
                volume: 0.85
            }
            loops: MediaPlayer.Infinite
            onMediaStatusChanged: {
                if (!ring.active || !ring.isVideo || ring.userPaused
                        || ring.mode !== "detail")
                    return;
                if (mediaStatus === MediaPlayer.LoadedMedia
                        || mediaStatus === MediaPlayer.BufferedMedia
                        || mediaStatus === MediaPlayer.EndOfMedia) {
                    if (playbackState !== MediaPlayer.PlayingState)
                        player.play();
                    playGuard.arm();
                }
            }
        }

        VideoOutput {
            id: videoOut
            anchors.fill: parent
            fillMode: VideoOutput.PreserveAspectFit
        }
        HdrBadge {
            id: hdrBadge
            video: videoOut
            active: ring.internalVideo && ring.isVideo && ring.active && ring.currentVideoSource !== ""
                    && ring.detailMix > 0.02
                    && String(ring.bridge ? ring.bridge.videoHdr : "") !== ""
            trigger: ring.currentIndex
        }
        Component.onDestruction: if (ring.bridge) ring.bridge.setVideoDisplayed(false)

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: ring.togglePlayback()
        }

        // 悬浮视频控制条
        Rectangle {
            id: videoCtrlBar
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 16
            width: Math.max(240, Math.min(460, parent.width - 24))
            height: 38
            radius: Tokens.radiusL
            color: Tokens.surface
            border.width: 1
            border.color: Tokens.separator
            opacity: 0.94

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
                    onClicked: ring.togglePlayback()
                }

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
                    text: ring.formatMs(player.position) + "/" + ring.formatMs(player.duration)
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

    // -------------------------------------------------------------- 视频播放保障
    property bool userPaused: false

    Timer {
        id: playGuard
        interval: 80
        repeat: true
        running: false
        property int attempts: 0
        function arm() {
            attempts = 30;
            if (!running)
                start();
        }
        onTriggered: {
            if (!ring.internalVideo || !ring.active || !ring.isVideo || ring.userPaused
                    || ring.mode !== "detail" || ring.currentVideoSource === "") {
                stop();
                return;
            }
            if (player.playbackState === MediaPlayer.PlayingState) {
                stop();
                return;
            }
            player.play();
            if (--attempts <= 0)
                stop();
        }
    }

    function formatMs(ms) {
        var totalSec = Math.max(0, Math.floor((ms || 0) / 1000));
        var m = Math.floor(totalSec / 60);
        var s = totalSec % 60;
        return m + ":" + (s < 10 ? "0" : "") + s;
    }

    function togglePlayback() {
        if (player.playbackState === MediaPlayer.PlayingState) {
            ring.userPaused = true;
            player.pause();
            playGuard.stop();
        } else {
            ring.userPaused = false;
            player.play();
            playGuard.arm();
        }
    }

    // 修复自动播放：不再依赖「视频层此刻是否 visible」——可见性 / source /
    // 布局绑定求值顺序不同时，旧版会在 visible 仍为 false 时把播放器 stop 掉，
    // 之后 visible 变 true 又没有任何逻辑重新触发 play。
    function syncPlayback() {
        ring.userPaused = false;
        var want = ring.internalVideo && ring.active && ring.isVideo && ring.currentVideoSource !== ""
                   && ring.mode === "detail";
        if (want) {
            player.play();
            playGuard.arm();
        } else {
            playGuard.stop();
            player.stop();
        }
    }

    onActiveChanged: {
        navAnim.stop();
        centerPos = targetPos;
        clearMarkSlide();
        ring.actualPixels = false;
        ring._urlsPending = false;
        ring._rapidNav = false;
        ring._lastNavMs = 0;
        if (ring.active) {
            ring._syncFromBridge();
            if (!ring.controlled)
                ring.setMode("ring", false);
        }
        syncPlayback();
    }
    onModeChanged: syncPlayback()
    onInternalVideoChanged: syncPlayback()
    onIsVideoChanged: syncPlayback()
    onCurrentVideoSourceChanged: syncPlayback()
    Component.onDestruction: player.stop()

    // -------------------------------------------------------------- 舞台交互
    MouseArea {
        id: stageMouse
        objectName: "ringStageMouse"
        anchors.fill: parent
        z: 20
        // 详细预览里的视频由 videoLayer 自己的 MouseArea 接管播放/暂停；
        // 圆环模式下即使是当前视频，也要允许点击封面/邻图进入详细预览。
        enabled: ring.active && !ring.comparing && ring.hasContent && (ring.mode === "ring" || !ring.isVideo)
        acceptedButtons: Qt.LeftButton
        hoverEnabled: true
        cursorShape: (ring.mode === "detail" && ring.zoomScale > 1.01 && ring.settled)
                     ? (pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor)
                     : Qt.ArrowCursor

        property real dragStartX: 0
        property real dragStartY: 0
        property real panStartX: 0
        property real panStartY: 0
        property bool dragMoved: false

        onPressed: function (mouse) {
            dragStartX = mouse.x;
            dragStartY = mouse.y;
            panStartX = ring.panX;
            panStartY = ring.panY;
            dragMoved = false;
        }

        onClicked: function (mouse) {
            if (ring.mode !== "ring" || dragMoved)
                return;
            var idx = ring.indexAt(mouse.x, mouse.y);
            if (idx < 0)
                return;
            if (idx !== ring.currentIndex && ring.bridge)
                ring.bridge.openIndex(idx);
            ring.enterDetail(true);
        }

        onPositionChanged: function (mouse) {
            if (!pressed || ring.mode !== "detail" || !ring.settled || ring.zoomScale <= 1.01)
                return;
            var dx = mouse.x - dragStartX;
            var dy = mouse.y - dragStartY;
            if (Math.abs(dx) > 3 || Math.abs(dy) > 3)
                dragMoved = true;
            var maxX = ring.width * (ring.zoomScale - 1.0) * 0.55;
            var maxY = ring.height * (ring.zoomScale - 1.0) * 0.55;
            var nx = panStartX + dx;
            var ny = panStartY + dy;
            ring.panX = Math.max(-maxX, Math.min(maxX, nx));
            ring.panY = Math.max(-maxY, Math.min(maxY, ny));
        }

        onDoubleClicked: {
            if (ring.mode !== "detail" || !ring.settled)
                return;
            if (Math.abs(ring.zoomScale - 1.0) > 0.05) {
                ring.resetZoom();
            } else {
                ring.showPixels();
            }
        }

        onWheel: function (wheel) {
            if (ring.mode === "ring") {
                if (wheel.angleDelta.y < 0) ring.bridge.next();
                if (wheel.angleDelta.y > 0) ring.bridge.prev();
                wheel.accepted = true;
                return;
            }
            if (!ring.settled) return;
            ring.actualPixels = false;
            var prev = ring.zoomScale;
            var factor = wheel.angleDelta.y > 0 ? 1.18 : (1.0 / 1.18);
            var next = Math.max(0.25, Math.min(Math.max(8.0, ring.nativeZoom * 2), prev * factor));
            ring.zoomScale = next;
            if (next <= 1.01) {
                ring.panX = 0;
                ring.panY = 0;
            } else if (prev > 0) {
                var cx = ring.width * 0.5;
                var cy = ring.height * 0.5;
                var dx = wheel.x - cx - ring.panX;
                var dy = wheel.y - cy - ring.panY;
                var ratio = next / prev;
                var maxX = ring.width * (next - 1.0) * 0.55;
                var maxY = ring.height * (next - 1.0) * 0.55;
                var nx = wheel.x - cx - dx * ratio;
                var ny = wheel.y - cy - dy * ratio;
                ring.panX = Math.max(-maxX, Math.min(maxX, nx));
                ring.panY = Math.max(-maxY, Math.min(maxY, ny));
            }
            wheel.accepted = true;
        }
    }

    // 收藏上滑时的金色星标
    Item {
        id: markStar
        width: 140; height: 140
        x: (parent.width - width) / 2
        y: (parent.height - height) / 2 - ring.height * 0.12 * ring.markProgress
        z: 32
        enabled: false
        visible: ring.active && ring.markSlideActive && ring.markDir === -1 && !ring.restoring
        opacity: visible ? Math.sin(Math.min(1, ring.markProgress * 1.1) * Math.PI) : 0
        scale: 0.55 + 0.65 * ring.markProgress
        Text { anchors.centerIn: parent; text: "★"; color: "#44ffd15c"; font.pixelSize: 92 }
        Text { anchors.centerIn: parent; text: "★"; color: "#ffd15c"; font.pixelSize: 64 }
    }
}
