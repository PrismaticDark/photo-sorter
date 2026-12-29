import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Window
import glass
import "Grouping.js" as Grouping

/*
 * WorkspaceView —— 资源管理器式照片工作区。
 *
 * 顶栏：返回 / 前进 / 上级 / 刷新 + 面包屑 + 搜索 + 排序 + 视图 + 缩略图尺寸
 * 中央：子文件夹块 + 媒体缩略图网格（GridView）
 * 交互：单击选择、Ctrl 增减、Shift 连续、Ctrl+A 全选、双击进入查看器、
 *       空白处按住拖动出蓝色框选（可按住 Ctrl 在已有选择上累加）。
 *
 * 数据全部来自现有 mediaModel / canvasModel，不新建重复业务结构。
 */
Item {
    id: root
    objectName: "workspaceView"

    property var media: App ? App.mediaModel : null
    property var canvas: App ? App.canvasModel : null
    property string currentPath: (App && App.currentFolder) ? App.currentFolder : ""

    property var items: []
    // 网格 / 列表统一展示序列：文件夹卡片在前，媒体卡片在后。
    // 文件夹和图片用同一种格子渲染，并且一起放在可滚动的 GridView / ListView 里，
    // 这样「整页都是文件夹」时也能正常上下滚动。
    property var displayItems: []
    property var subfolders: []
    property var crumbs: []
    property var history: []
    property int historyIndex: -1

    property var selected: ({})
    property int selectionCount: 0
    property int anchorMediaId: 0
    // 单击「选中」的文件夹路径（文件夹和图片一样：单击选中、双击进入）
    property string focusedFolder: ""
    // 展示序列里当前有多少个文件夹（状态栏口径提示用）
    property int folderShownCount: 0

    property int viewMode: 0            // 0 网格 / 1 详细列表
    property int cellSize: 168
    property int sortMode: 0            // 0 名称 / 1 大小 / 2 拍摄时间 / 3 时长
    property bool sortAsc: true
    property bool sortMenuOpen: false
    property real sortMenuX: 0
    property real sortMenuY: 0
    property string searchText: ""

    property int thumbVersion: 0
    property int markVersion: 0
    // 标记映射：路径 -> 标记状态。由 media.markMap() 一次取回、marksChanged 时刷新，
    // 委托直接查这张 JS 表，不再逐格跨语言调用 markOf。
    property var markMap: ({})
    // 当前是否处于照片工作区前台（由 MainContent 绑定 screen === "canvas"）。
    // 在查看器 / 核对清单里时的标记变化、列表刷新只记脏标记，等回到工作区
    // 再一次性重建，避免高速连删时后台反复整表重排、重建网格委托而卡顿。
    property bool onScreen: true
    property bool rebuildDirty: false
    // 导航方向（后退 / 前进 / 上一级）：仅用于记录，不再驱动页面过渡动画
    property int navDir: 1
    // 元信息（大小 / 分辨率 / 拍摄时间）版本号：后台 probe 回来一批就 +1，
    // 让所有可见委托重新求值。grid/list 的 model 是快照数组，不会自己响应
    // dataChanged —— 这就是「详细信息永远显示 0 B / —」的原因。
    property int metaVersion: 0
    property bool favPickerVisible: false
    // 待移入回收站的文件夹（Delete 键选中文件夹时弹确认）
    property string pendingTrashFolder: ""

    // 设备像素比：缩略图必须按「逻辑尺寸 × dpr」申请，
    // 否则在 1.25/1.5/2 倍屏上会被放大显示，糊成一片。
    readonly property real dpr: (Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1.0)

    property bool bandActive: false
    property real bandX0: 0
    property real bandY0: 0
    property real bandX1: 0
    property real bandY1: 0
    property var bandBase: ({})
    property string bandBaseFolder: ""
    property real bandPressX: 0
    property real bandPressY: 0
    property real bandLastX: 0
    property real bandLastY: 0
    property real bandAutoSpeed: 0
    property bool bandCtrl: false

    signal photoActivated(int mediaId)
    signal sequenceRequested(var ids, bool compare)
    signal reviewRequested()
    property int markFilter: 0
    property bool groupBarOpen: false
    readonly property var classifier: viewerBridge.classification
    readonly property var options: settingsBridge ? settingsBridge.classification : ({})
    readonly property bool virtual: options.storage === "virtual"
    property var groups: []
    property var membership: ({})
    property var byKey: ({})
    property var rawItems: []
    property var fronts: ({})
    property bool after: false
    property bool gatherPending: false
    // 流式聚拢：识别进行中收到中间分组就立刻开始播放动画，识别结束立即收束。
    property bool streamGather: false
    property bool streamExpandPending: false
    property int streamGroupCount: 0
    property int expanded: 0
    property int inside: 0
    property bool floating: false
    property int menuId: 0
    property real returnY: 0
    property real pendingY: -1
    property var returnSelection: []
    property int anchorAfterSwitch: 0
    // AI 识别前 / 识别后切换：交叉淡化 + 轻微缩放落定（切换中点换模型并对齐锚点）
    property real switchOpacity: 1
    property real switchScale: 1
    property bool switchFading: false
    property bool switchPendingApply: false
    property int revealId: 0
    property real unfold: 1
    property real revealX: 0
    property real revealY: 0
    function revealGroup(entry) {
        if (viewMode || options.animation === "off") return
        let cell = grid.itemAtIndex(folderShownCount + entry.itemIndex)
        if (!cell) return
        let origin = cell.mapToItem(root, 0, 0)
        revealX = origin.x
        revealY = origin.y
        revealId = entry.mediaId
        unfold = 0
        revealAnim.restart()
    }
    NumberAnimation {
        id: revealAnim
        target: root; property: "unfold"; to: 1
        duration: root.options.animation === "fast" ? 170 : 305
        easing.type: Easing.OutCubic
    }
    NumberAnimation {
        id: foldAnim
        target: root; property: "unfold"; to: 0
        duration: root.options.animation === "fast" ? 125 : 215
        easing.type: Easing.InOutCubic
        onFinished: Grouping.leave(true)
    }
    function cancelReveal() {
        foldAnim.stop()
        revealAnim.stop()
        revealId = 0
        unfold = 1
    }
    property int dragTarget: -1
    property int dragPhoto: 0
    property var archivePlan: ({})
    property bool canRestore: false
    property string pendingMark: ""
    property var markTargets: []
    signal groupRequested(int mid, var members, bool compare)

    function feedback(msg) {
        markFeedback.text = msg
        feedbackTimer.restart()
    }
    function stopMotion() {
        motion.cancel()
        streamGather = false
        streamExpandPending = false
        streamGroupCount = 0
        gatherPending = false
        abortSwitch()
        rebuild(true)
    }
    function changeView(value) {
        value = !!value
        // 点击「AI 识别后」且当前目录没有识别记录/分组结果时，自动开启本地 AI 识别。
        // 识别已在进行时忽略本次点击（旁边按钮已有进度与取消），完成后由 onChanged("auto") 自动切到识别后。
        if (value && virtual && root.groups.length === 0) {
            if (classifier && classifier.progress >= 0)
                return
            if (classifier && !classifier.hasRecord) {
                startLocalRecognize()
                return
            }
        }
        // 重复点击当前已激活的分段不重建、不跳动；正在聚拢且目标相同时也让聚拢继续播完。
        let effectiveAfter = viewSwitchAnim.running ? viewSwitchAnim.targetAfter : after
        if (effectiveAfter === value && !inside && !expanded)
            return
        // 同一次交叉淡化还没换模型时，重复点同一目标不重启淡入淡出。
        if (viewSwitchAnim.running && viewSwitchAnim.targetAfter === value && switchPendingApply)
            return
        if (viewSwitchAnim.running)
            viewSwitchAnim.stop()
        if (!onScreen || options.animation === "off") {
            switchFading = false
            switchOpacity = 1
            switchScale = 1
            switchPendingApply = false
            applySwitchView(value)
            return
        }
        viewSwitchAnim.targetAfter = value
        switchFading = true
        switchPendingApply = true
        viewSwitchAnim.restart()
    }
    function abortSwitch() {
        if (viewSwitchAnim.running)
            viewSwitchAnim.stop()
        switchFading = false
        switchOpacity = 1
        switchScale = 1
        if (switchPendingApply) {
            switchPendingApply = false
            applySwitchView(viewSwitchAnim.targetAfter)
        }
    }
    // 在完全不透明度过渡（或立即切换）的瞬间执行：换 after、重建模型、把锚点照片放回原来的屏幕位置。
    function applySwitchView(value) {
        let view = viewMode ? listView : grid
        let keepY = view.contentY
        let index = view.indexAt(4, keepY + 5)
        let entry = (index >= 0 && index < displayItems.length) ? displayItems[index] : null
        let anchorId = (entry && !entry.isFolder) ? entry.mediaId : 0
        let offsetY = 5
        if (entry) {
            let it = view.itemAtIndex(index)
            offsetY = it ? (it.y - keepY) : 5
        }
        motion.cancel()
        streamGather = false
        streamExpandPending = false
        streamGroupCount = 0
        gatherPending = false
        let wasInside = !!(inside || expanded)
        if (wasInside) {
            Grouping.leave(true)
        }
        // 统一在这里一次性控制位置，禁用 doRebuild 自带的延迟 restoreScroll，避免事后覆盖锚点位置
        pendingY = -1
        anchorAfterSwitch = 0
        after = value
        rebuildTimer.stop()
        rebuildPending = false
        rebuildKeepScroll = false
        doRebuild()
        view.forceLayout()
        let targetY = -1
        if (wasInside) {
            targetY = returnY
        } else if (anchorId) {
            let items = root.displayItems
            let idx = -1
            for (let i = 0; i < items.length; ++i) {
                let m = items[i]
                if (m.mediaId === anchorId || (m.stack && m.stack.ids.indexOf(anchorId) >= 0)) { idx = i; break }
            }
            if (idx >= 0) {
                let it = view.itemAtIndex(idx)
                let itemTop = it ? it.y
                    : (root.viewMode ? idx * 52
                       : Math.floor(idx / Math.max(1, Math.floor(view.width / view.cellWidth))) * view.cellHeight)
                targetY = itemTop - offsetY
            }
        }
        if (targetY < 0)
            targetY = keepY
        let maxY = root.scrollLimit(view)
        view.contentY = Math.max(0, Math.min(maxY, targetY))
        view.reportViewport()
    }
    SequentialAnimation {
        id: viewSwitchAnim
        property bool targetAfter: false
        ParallelAnimation {
            NumberAnimation {
                target: root; property: "switchOpacity"
                to: 0
                duration: root.options.animation === "fast" ? 85 : 115
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root; property: "switchScale"
                to: 0.986
                duration: root.options.animation === "fast" ? 85 : 115
                easing.type: Easing.OutCubic
            }
        }
        ScriptAction {
            script: {
                root.switchPendingApply = false
                root.applySwitchView(viewSwitchAnim.targetAfter)
                root.switchScale = 1.012
            }
        }
        ParallelAnimation {
            NumberAnimation {
                target: root; property: "switchOpacity"
                to: 1
                duration: root.options.animation === "fast" ? 135 : 195
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root; property: "switchScale"
                to: 1
                duration: root.options.animation === "fast" ? 150 : 215
                easing.type: Easing.OutCubic
            }
        }
        onFinished: {
            root.switchFading = false
            root.switchOpacity = 1
            root.switchScale = 1
        }
    }
    function canStreamGather() {
        if (!classifier || !classifier.ready || classifier.progress >= 0)
            return false
        if (!virtual || !onScreen || viewMode !== 0 || inside || expanded || floating)
            return false
        if (!options || options.animation === "off" || switchFading || viewSwitchAnim.running)
            return false
        if (searchText || markFilter || rawItems.length < 2)
            return false
        return true
    }
    // 进入「边识别边聚拢」模式：识别前视图本来就是平铺的，直接让动画进入流式态；
    // 只有当前处于识别后折叠视图（或还有挂起的重建）时，才同步展开成平铺起点，
    // 避免大目录点击识别时白白整表重建一次造成卡顿。
    function beginStreamGather() {
        streamGather = true
        streamGroupCount = 0
        gatherPending = false
        if (after || rebuildPending) {
            rebuildTimer.stop()
            rebuildPending = false
            rebuildKeepScroll = true
            streamExpandPending = true
            doRebuild()
        } else {
            motion.beginStream()
        }
    }
    function recognize() {
        if (classifier.progress >= 0) { classifier.cancel(); return }
        if (motion.active) { stopMotion(); return }
        if (searchText || markFilter) { feedback("请先清除搜索和筛选，再识别整个目录"); return }
        let ids = rawItems.map(m => m.mediaId)
        if (canStreamGather()) {
            beginStreamGather()
            classifier.recognizeStreaming(ids, false, true)
            if (classifier.progress < 0) stopMotion()
            return
        }
        classifier.recognize(ids, !virtual)
    }
    // 专为点击「AI 识别后」自动触发：只启动本地识别（不移动文件），不复用 recognize() 的取消开关逻辑。
    function startLocalRecognize() {
        if (!classifier || !classifier.ready || classifier.progress >= 0)
            return false
        if (searchText || markFilter) {
            feedback("请先清除搜索和筛选，再识别整个目录")
            return false
        }
        let ids = rawItems.map(m => m.mediaId)
        if (ids.length < 2) {
            feedback("至少需要两张照片才能进行本地识别")
            return false
        }
        abortSwitch()
        if (canStreamGather()) {
            beginStreamGather()
            classifier.recognizeStreaming(ids, false, true)
            if (classifier.progress < 0) {
                stopMotion()
                return false
            }
            return true
        }
        if (motion.active) {
            motion.cancel()
            gatherPending = false
        }
        // 第二个参数 false = 仅生成本地虚拟分组记录，不移动原图文件
        classifier.recognize(ids, false)
        return true
    }
    function editGroup(action, ids) {
        if (motion.active || classifier.progress >= 0) return
        groupMenu.close()
        classifier.edit(action, ids)
    }
    function cyclePhoto(index, direction) {
        return Grouping.flip(index, direction)
    }
    function openMember(entry) {
        let group = membership[entry.mediaId]
        if (after && group && (inside || membership[expanded] === group || entry.stack))
            groupRequested(entry.mediaId, group.ids, false)
        else photoActivated(entry.mediaId)
    }
    onVirtualChanged: {
        if (!classifier) return
        classifier.cancel()
        if (inside || expanded) Grouping.leave(true)
        changeView(virtual && groups.length > 0)
    }
    onViewModeChanged: {
        if (motion.active || streamGather) stopMotion()
        abortSwitch()
    }
    onOptionsChanged: if (options.animation === "off") {
        if (motion.active || streamGather) stopMotion()
        abortSwitch()
    }
    ListModel { id: gridRows }
    GatherMotion {
        id: motion
        workspace: root
        grid: gridViewRef
        rows: gridRows
        onSettled: {
            if (root.streamGather) {
                root.streamGather = false
                root.streamExpandPending = false
                root.streamGroupCount = 0
                root.gatherPending = false
            }
            root.rebuild(true)
        }
    }
    readonly property var gridViewRef: grid
    readonly property bool gathering: motion.active || streamGather
    Connections {
        target: root.classifier
        function onMessage(text) { root.feedback(text) }
        function onPartialGroups(groups) {
            if (!root.streamGather)
                return
            root.streamGroupCount = groups ? groups.length : 0
            if (!groups || !groups.length)
                return
            let prepared = []
            for (let i = 0; i < groups.length; ++i) {
                let ids = groups[i]
                if (!ids || ids.length < 2)
                    continue
                prepared.push({ ids: ids, cover: ids[0], manual: false })
            }
            if (prepared.length)
                motion.feed(prepared)
        }
        function onProgressChanged() {
            // 识别被取消/失败（非正常完成）：流式聚拢只是临时展示，立刻恢复原视图。
            if (root.classifier.progress < 0 && root.streamGather)
                root.stopMotion()
        }
        function onChanged(action) {
            if (root.switchFading || viewSwitchAnim.running) {
                viewSwitchAnim.stop()
                root.switchFading = false
                root.switchPendingApply = false
                root.switchOpacity = 1
                root.switchScale = 1
            }
            let streaming = root.streamGather
            root.streamGather = false
            root.streamExpandPending = false
            root.streamGroupCount = 0
            motion.cancel()
            root.gatherPending = false
            root.groups = JSON.parse(root.classifier.snapshot)
            if (action === "reset") {
                root.cancelReveal()
                root.inside = root.expanded = 0
                root.floating = false
                root.fronts = {}
                root.pendingY = -1
                root.anchorAfterSwitch = 0
                root.after = false
                groupMenu.close()
                scopeMenu.close()
                archiveDialog.cancel()
                largeDialog.cancel()
                clearDialog.cancel()
                undoDialog.cancel()
            } else {
                if (action === "cover" || action === "undo" || action === "clear" || action === "auto")
                    root.fronts = {}
                root.after = root.virtual && root.groups.length > 0
                if (action === "auto") {
                    // 流式识别已经在识别过程中播过聚拢动画，完成瞬间直接定稿收束，
                    // 不再等识别结束后从头慢放一遍完整动画。
                    if (!streaming)
                        root.gatherPending = root.onScreen && !root.viewMode && root.after &&
                            root.options.animation !== "off" && !root.searchText && !root.markFilter
                    if (!root.groups.length) root.feedback("未找到可聚合的照片")
                }
            }
            root.rebuild(action !== "reset")
        }
        function onArchiveReady(groups) {
            if (!groups.length) { root.feedback("未找到可归档的照片"); return }
            root.archivePlan = aiBridge.prepareLocalArchive(groups)
            if (root.archivePlan.count) archiveDialog.visible = true
            else root.feedback("无法核对归档文件，请刷新目录")
        }
    }
    Connections {
        target: aiBridge
        function onRejectLogChanged() { root.canRestore = aiBridge.canUndoArchive() }
    }
    function browseIds() {
        return root.items.map(function(i) { return Number(i.mediaId); });
    }
    function setMarkFilter(value) {
        root.markFilter = value;
        root.clearSelection();
        root.rebuild();
    }
    signal openSettingsRequested(string sectionId)
    signal statusMessage(string text)

    // 注：云端 AI 审片（AI 复查）界面已临时下线，相关状态 / 入口 / 控制条均已移除；
    // 后端 ai_bridge.py 等逻辑保持原样，后续恢复时从 git 历史取回本文件的旧版即可。

    // ------------------------------------------------------------ 尺寸
    readonly property int toolbarH: 52
    // 照片可以滚到浮栏下方，最后一行仍能完整滚出浮栏。
    readonly property int barClearance: 18 + statusBar.height + 10
        + (selectionBar.shown ? selectionBar.height + 8 : 0)
        + (favPickerVisible ? favPickerRow.height + 8 : 0)

    function scrollLimit(view) {
        return Math.max(0, view.contentHeight + view.bottomMargin - view.height)
    }

    // ------------------------------------------------------------ 数据刷新
    function naturalKey(name) {
        var parts = String(name).split(/(\d+)/);
        var key = [];
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i].length === 0)
                continue;
            if (/^\d+$/.test(parts[i]))
                key.push([1, parseInt(parts[i], 10), ""]);
            else
                key.push([0, 0, parts[i].toLowerCase()]);
        }
        return key;
    }

    function compareItems(a, b) {
        var r = 0;
        if (root.sortMode === 1) {
            r = Number(a.size || 0) - Number(b.size || 0);
        } else if (root.sortMode === 2) {
            // 抓拍时间按数值比较（以前按字符串比，"999999999" 会排在
            // "1000000000" 后面；没有拍摄时间的 "0" 反而排最前）。
            var ta = Number(a.shotTime || 0);
            var tb = Number(b.shotTime || 0);
            if (ta === 0 && tb !== 0)
                return 1;
            if (tb === 0 && ta !== 0)
                return -1;
            r = ta - tb;
        } else if (root.sortMode === 3) {
            r = Number(a.duration || 0) - Number(b.duration || 0);
        } else {
            // doRebuild 时已按行预计算好 _nk，排序比较直接用，避免 O(N log N)
            // 次反复正则拆分文件名（大文件夹进目录时的主要卡顿来源之一）。
            var ka = a._nk || naturalKey(a.name || "");
            var kb = b._nk || naturalKey(b.name || "");
            var n = Math.min(ka.length, kb.length);
            for (var i = 0; i < n; ++i) {
                var x = ka[i], y = kb[i];
                if (x[0] !== y[0]) { r = x[0] - y[0]; break; }
                if (x[1] !== y[1]) { r = x[1] - y[1]; break; }
                if (x[2] !== y[2]) { r = x[2] < y[2] ? -1 : 1; break; }
            }
            if (r === 0)
                r = ka.length - kb.length;
        }
        return root.sortAsc ? r : -r;
    }

    // 文件夹排序跟随顶栏的排序字段和升降序（时间用目录 mtime）
    function compareFolderItems(a, b) {
        var r = 0;
        if (root.sortMode === 1) {
            r = Number(a.sizeTotal || 0) - Number(b.sizeTotal || 0);
        } else if (root.sortMode === 2) {
            var ta = Number(a.mtime || 0);
            var tb = Number(b.mtime || 0);
            if (ta === 0 && tb !== 0)
                return 1;
            if (tb === 0 && ta !== 0)
                return -1;
            r = ta - tb;
        } else {
            var ka = a._nk || root.naturalKey(a.name || "");
            var kb = b._nk || root.naturalKey(b.name || "");
            var n = Math.min(ka.length, kb.length);
            for (var i = 0; i < n; ++i) {
                var x = ka[i], y = kb[i];
                if (x[0] !== y[0]) { r = x[0] - y[0]; break; }
                if (x[1] !== y[1]) { r = x[1] - y[1]; break; }
                if (x[2] !== y[2]) { r = x[2] < y[2] ? -1 : 1; break; }
            }
            if (r === 0)
                r = ka.length - kb.length;
        }
        return root.sortAsc ? r : -r;
    }

    // 刷新合并：打开一个文件夹会连发 countChanged / marksChanged /
    // folderPathChanged 好几次，每次都整表重排 + 重置 GridView 的模型。
    // 几百张图时一次重排就是一次全网格重建，连着重来三四次就会「卡死」。
    // 这里把同一轮事件循环里的请求合并成一次（0 毫秒定时器 = 下一个事件循环）。
    property bool rebuildPending: false
    // 本轮刷新是否要保留滚动位置（标记 / 收藏等原地更新时保留，切目录 / 排序 / 筛选时回到顶部）
    property bool rebuildKeepScroll: false

    Timer {
        id: rebuildTimer
        interval: 0
        repeat: false
        onTriggered: root.doRebuild()
    }

    function rebuild(keepScroll) {
        if (keepScroll === true)
            root.rebuildKeepScroll = true;
        if (!root.onScreen) {
            root.rebuildDirty = true;
            return;
        }
        if (rebuildPending)
            return;
        rebuildPending = true;
        rebuildTimer.start();
    }

    onOnScreenChanged: {
        if (!root.onScreen) {
            if (motion.active || gatherPending || streamGather) stopMotion()
            else abortSwitch()
            if (root.media) root.media.setScrolling(false);
            return;
        }
        root.refreshMarks();
        viewportTimer.restart();
        if (!root.rebuildDirty && !root.markFilter)
            return;
        var keepScroll = root.rebuildKeepScroll;
        root.rebuildDirty = false;
        root.rebuildKeepScroll = false;
        root.rebuild(keepScroll);
    }

    function doRebuild() {
        rebuildPending = false;
        if (motion.active) motion.cancel()
        const streamExpand = streamExpandPending && streamGather
        streamExpandPending = false
        const animate = gatherPending && onScreen && virtual && after && !viewMode
        gatherPending = false
        var keepScroll = root.rebuildKeepScroll;
        root.rebuildKeepScroll = false;
        // 重新给 model 赋新数组会让 GridView / ListView 回到顶部，先把滚动位置记下来
        var savedY = 0;
        if (keepScroll)
            savedY = root.viewMode === 0 ? grid.contentY : listView.contentY;
        var list = [];
        // 整表一次取回，并且走 JSON：直接拿跨语言包装过的对象再拼数组，
        // 赋给 property var 时要逐条转 QVariantMap，400 张实测 600ms+；
        // JSON.parse 出来的是纯 JS 对象，同样 400 张只要十几毫秒。
        var rows = media ? JSON.parse(media.snapshotJson() || "[]") : [];
        var q = root.searchText.toLowerCase();
        for (var i = 0; i < rows.length; ++i) {
            var m = rows[i];
            if (!m)
                continue;
            if (q !== "" && String(m.name || "").toLowerCase().indexOf(q) < 0)
                continue;
            if (root.markFilter === 1 && m.markState) continue;
            if (root.markFilter === 2 && m.markState !== "pending") continue;
            list.push(m);
        }
        if (root.sortMode === 0) {
            for (var nk = 0; nk < list.length; ++nk)
                list[nk]._nk = naturalKey(list[nk].name || "");
        }
        // 快捷排序：预计算键后按元组比较，比较函数只做纯字段比对
        if (root.sortMode === 0) {
            var asc = root.sortAsc ? 1 : -1;
            list.sort(function (a, b) {
                var ka = a._nk, kb = b._nk;
                var n = Math.min(ka.length, kb.length);
                for (var i = 0; i < n; ++i) {
                    var x = ka[i], y = kb[i];
                    if (x[0] !== y[0]) return (x[0] - y[0]) * asc;
                    if (x[1] !== y[1]) return (x[1] - y[1]) * asc;
                    if (x[2] !== y[2]) return (x[2] < y[2] ? -1 : 1) * asc;
                }
                if (ka.length !== kb.length) return (ka.length - kb.length) * asc;
                return 0;
            });
        } else {
            list.sort(compareItems);
        }

        root.subfolders = canvas ? canvas.subfolders(root.currentPath) : [];
        // 统一展示序列：文件夹也做成和图片同款的卡片（文件夹在前）。
        var display = [];
        var sub = root.subfolders || [];
        var folderCount = 0;
        if (root.markFilter === 0) {
            var folders = [];
            for (var fi = 0; fi < sub.length; ++fi) {
                var f = sub[fi];
                if (!f)
                    continue;
                if (q !== "" && String(f.name || "").toLowerCase().indexOf(q) < 0)
                    continue;
                folders.push(f);
            }
            if (root.sortMode === 0) {
                for (var fn = 0; fn < folders.length; ++fn)
                    folders[fn]._nk = root.naturalKey(folders[fn].name || "");
                var fAsc = root.sortAsc ? 1 : -1;
                folders.sort(function (a, b) {
                    var ka = a._nk, kb = b._nk;
                    var n = Math.min(ka.length, kb.length);
                    for (var i = 0; i < n; ++i) {
                        var x = ka[i], y = kb[i];
                        if (x[0] !== y[0]) return (x[0] - y[0]) * fAsc;
                        if (x[1] !== y[1]) return (x[1] - y[1]) * fAsc;
                        if (x[2] !== y[2]) return (x[2] < y[2] ? -1 : 1) * fAsc;
                    }
                    if (ka.length !== kb.length) return (ka.length - kb.length) * fAsc;
                    return 0;
                });
            } else {
                folders.sort(root.compareFolderItems);
            }
            folderCount = folders.length;
            for (var fj = 0; fj < folders.length; ++fj) {
                var ff = folders[fj];
                display.push({
                    isFolder: true,
                    kind: "folder",
                    name: String(ff.name || ""),
                    path: String(ff.path || ""),
                    mediaCount: Number(ff.mediaCount || 0),
                    mediaTotal: Number(ff.mediaTotal || ff.mediaCount || 0),
                    sizeTotal: Number(ff.sizeTotal || 0),
                    mtime: Number(ff.mtime || 0),
                    mediaId: 0,
                    itemIndex: -1,
                    markState: "",
                    shotTime: 0
                });
            }
        }
        Grouping.project(list, display, animate || streamExpand)
        display = root.displayItems
        if (root.focusedFolder && !display.some(function(entry) {
            return entry.isFolder && entry.path === root.focusedFolder;
        })) root.focusedFolder = "";

        // 标记映射随列表内容一起刷新（稀疏，未标记时为空字典，几乎零成本）
        if (root.media && root.media.markMap)
            root.markMap = root.media.markMap();
        root.crumbs = computeCrumbs();
        // 列表换了一批内容：立刻把新的视口范围告诉后台，缩略图按新顺序调度
        viewportTimer.restart();
        if (animate) {
            grid.forceLayout()
            motion.start(JSON.parse(root.classifier.snapshot))
        } else if (streamExpand) {
            grid.forceLayout()
            motion.beginStream()
            if (keepScroll && savedY > 0) {
                restoreScroll(savedY)
                Qt.callLater(function () { root.restoreScroll(savedY); })
            }
        } else if (pendingY >= 0) {
            let y = pendingY
            pendingY = -1
            Qt.callLater(() => root.restoreScroll(y))
        } else if (anchorAfterSwitch) {
            let id = anchorAfterSwitch
            anchorAfterSwitch = 0
            let index = display.findIndex(m => m.mediaId === id || (m.stack && m.stack.ids.indexOf(id) >= 0))
            if (index >= 0) (root.viewMode ? listView : grid).positionViewAtIndex(index, GridView.Beginning)
        } else if (keepScroll && savedY > 0) {
            restoreScroll(savedY);
            Qt.callLater(function () { root.restoreScroll(savedY); });
        }
    }

    function restoreScroll(y) {
        var target = Number(y) || 0;
        if (root.viewMode === 0) {
            var maxY = root.scrollLimit(grid);
            grid.contentY = Math.min(target, maxY);
        } else {
            var maxL = root.scrollLimit(listView);
            listView.contentY = Math.min(target, maxL);
        }
    }

    function computeCrumbs() {
        var base = canvas ? String(canvas.rootPath || "") : "";
        var cur = String(root.currentPath || "");
        if (base === "" || cur === "")
            return [];
        var b = base.replace(/[\\/]+$/, "");
        var c = cur.replace(/[\\/]+$/, "");
        var rootName = b.split(/[\\/]/).pop() || b;
        if (c === b)
            return [{ name: rootName, path: b }];
        var rel = c.slice(b.length).replace(/^[\\/]+/, "");
        if (rel === "")
            return [{ name: rootName, path: b }];
        var out = [{ name: rootName, path: b }];
        var sep = (b.indexOf("\\") >= 0 && b.indexOf("/") < 0) ? "\\" : "/";
        var acc = b;
        var parts = rel.split(/[\\/]+/);
        for (var i = 0; i < parts.length; ++i) {
            if (parts[i] === "")
                continue;
            acc = acc + sep + parts[i];
            out.push({ name: parts[i], path: acc });
        }
        return out;
    }

    function refresh() {
        rebuild()
    }

    function parentPath(p) {
        var s = String(p || "").replace(/[\\/]+$/, "");
        var idx = Math.max(s.lastIndexOf("\\"), s.lastIndexOf("/"));
        if (idx <= 0)
            return "";
        return s.slice(0, idx);
    }

    // ------------------------------------------------------------ 导航
    readonly property string rootPath: canvas ? String(canvas.rootPath || "") : ""

    // 目标是否可导航：必须是真实目录，且不能翻出工作目录。
    // 旧版没有任何校验：点「上一级」会把整个磁盘根目录扫一遍，
    // 点「后退 / 前进」会跳到已经被删掉的文件夹 —— 表现就是
    // 「点一下左上角按钮，图片随机消失 / 全部消失」。
    function isNavigable(path) {
        var target = String(path || "");
        if (target === "")
            return false;
        if (!App || !App.isDir(target))
            return false;
        if (root.rootPath !== "" && !App.isInside(target, root.rootPath))
            return false;
        return true;
    }

    readonly property bool canBack: root.historyIndex > 0
    readonly property bool canForward: root.historyIndex >= 0
                                      && root.historyIndex < root.history.length - 1
    readonly property bool canUp: root.isNavigable(root.parentPath(root.currentPath))

    function navTo(path, record, dir) {
        var target = String(path || "");
        if (!root.isNavigable(target)) {
            if (App)
                App.hint("已经在工作目录的最外层了");
            return false;
        }
        if (dir !== undefined)
            root.navDir = Number(dir) < 0 ? -1 : 1;
        // 导航是明确的用户动作，强制重载（绕开 openFolder 的 2 秒节流），
        // 否则「后退 / 前进」连点时界面与列表会不一致。
        if (App)
            App.openFolder(target, true);
        if (record !== false) {
            var h = root.history.slice(0, root.historyIndex + 1);
            if (h.length === 0 || h[h.length - 1] !== target) {
                h.push(target);
                root.history = h;
                root.historyIndex = h.length - 1;
            }
        }
        clearSelection();
        // currentPath / 列表由 mediaModel 的 folderPathChanged / countChanged 驱动，
        // 这里不手动赋值，避免与真实加载状态不同步。
        return true;
    }

    function goBack() {
        var i = root.historyIndex - 1;
        // 跳过已经不存在的历史项，避免「后退」卡死
        while (i >= 0 && !root.isNavigable(root.history[i]))
            i -= 1;
        if (i < 0)
            return;
        root.historyIndex = i;
        root.navDir = -1;
        root.navTo(root.history[i], false);
    }

    function goForward() {
        var i = root.historyIndex + 1;
        while (i < root.history.length && !root.isNavigable(root.history[i]))
            i += 1;
        if (i >= root.history.length)
            return;
        root.historyIndex = i;
        root.navDir = 1;
        root.navTo(root.history[i], false);
    }

    function goUp() {
        var p = parentPath(root.currentPath);
        if (!root.isNavigable(p)) {
            if (App)
                App.hint("已经在工作目录的最外层了");
            return;
        }
        root.navDir = -1;
        navTo(p);
    }

    // 「刷新」= 重新列出当前文件夹 + 重扫目录树（子文件夹计数也要跟着更新）
    function reloadCurrent() {
        var target = String(root.currentPath || "");
        if (target === "" || !App)
            return;
        clearSelection();
        App.openFolder(target, true);
        if (root.rootPath !== "")
            App.startScan(root.rootPath);
    }

    // ------------------------------------------------------------ 选择
    onSelectionCountChanged: if (!selectionCount) favPickerVisible = false

    function clearSelection() {
        root.favPickerVisible = false;
        root.sortMenuOpen = false;
        root.selected = {};
        root.selectionCount = 0;
        root.anchorMediaId = 0;
        root.focusedFolder = "";
    }

    function setSelectionFromObjects(list) {
        var obj = {};
        var count = 0;
        for (var i = 0; i < list.length; ++i) {
            var id = list[i];
            if (id !== undefined && obj[id] === undefined) {
                obj[id] = true;
                count += 1;
            }
        }
        root.selected = obj;
        root.selectionCount = count;
    }

    function selectOne(index, additive) {
        root.sortMenuOpen = false;
        if (index < 0 || index >= root.items.length)
            return;
        // 选图片时清掉文件夹的选中态（两者互斥）
        if (root.focusedFolder !== "")
            root.focusedFolder = "";
        var id = root.items[index].mediaId;
        var next = {};
        var count = 0;
        if (additive) {
            for (var k in root.selected) {
                if (root.selected[k]) {
                    next[k] = true;
                    count += 1;
                }
            }
            if (next[id] === undefined) {
                next[id] = true;
                count += 1;
            } else {
                delete next[id];
                count = Math.max(0, count - 1);
            }
        } else {
            next[id] = true;
            count = 1;
        }
        root.selected = next;
        root.selectionCount = count;
        root.anchorMediaId = id;
    }

    function selectRange(toIndex) {
        root.sortMenuOpen = false;
        if (root.focusedFolder !== "")
            root.focusedFolder = "";
        var from = root.items.findIndex(function(item) { return item.mediaId === root.anchorMediaId; });
        if (from < 0)
            from = 0;
        var a = Math.min(from, toIndex);
        var b = Math.max(from, toIndex);
        var obj = {};
        var count = 0;
        for (var i = a; i <= b && i < root.items.length; ++i) {
            var id = root.items[i].mediaId;
            if (obj[id] === undefined) {
                obj[id] = true;
                count += 1;
            }
        }
        root.selected = obj;
        root.selectionCount = count;
    }

    function selectAll() {
        root.focusedFolder = "";
        var obj = {};
        var count = 0;
        for (var i = 0; i < root.items.length; ++i) {
            obj[root.items[i].mediaId] = true;
            count += 1;
        }
        root.selected = obj;
        root.selectionCount = count;
    }

    // 单击文件夹：选中它（和图片一样，双击才进入）
    function focusFolder(path) {
        root.sortMenuOpen = false;
        var target = String(path || "");
        if (target === "")
            return;
        root.selected = {};
        root.selectionCount = 0;
        root.anchorMediaId = 0;
        root.focusedFolder = (root.focusedFolder === target) ? "" : target;
    }

    // ------------------------------------------------------------ 批量标记
    function selectedIds() {
        var out = [];
        for (var k in root.selected)
            if (root.selected[k])
                out.push(Number(k));
        return out;
    }

    function batchMark(state) {
        if (motion.active) return
        let ids = Grouping.range(root.selectedIds(), root.options.scope)
        if (ids === null) {
            pendingMark = state
            markTargets = root.selectedIds()
            scopeMenu.popupCenter()
        } else applyMark(state, ids)
    }
    function applyMark(state, ids) {
        if (!ids.length || root.media.loading || !viewerBridge.markWorkspace(ids, state)) return;
        markFeedback.text = state ? ("已标记为“" + root.markLabel(state) + "” · " + ids.length + " 项")
                                  : ("已取消标记 · " + ids.length + " 项");
        feedbackTimer.restart();
        if (root.markFilter) root.clearSelection();
        root.favPickerVisible = false;
        // 标记状态由各委托经 markVersion 实时求值并播放滑入过渡，
        // 这里不再整表重建（重建会打断过渡动画，连续标记时还会卡顿）。
    }

    function batchFavorite(n) {
        root.batchMark("fav" + Number(n));
    }

    // 动态收藏分类：标记为 "fav:<分类 id>"
    function batchFavoriteCategory(catId) {
        root.batchMark("fav:" + String(catId));
    }

    // 标记状态 -> 显示文字（待删 / 对应收藏分类名，如「收藏1」「收藏2」）
    function markLabel(state) {
        var s = String(state || "");
        if (s === "")
            return "";
        if (s === "pending") return "待定";
        if (s === "delete")
            return "待删";
        var cid = "";
        if (s.indexOf("fav:") === 0)
            cid = s.slice(4);
        else if (s.indexOf("fav") === 0)
            cid = "legacy" + s.slice(3);
        if (cid !== "" && typeof settingsBridge !== "undefined" && settingsBridge) {
            var cats = settingsBridge.categoryList || [];
            for (var i = 0; i < cats.length; ++i) {
                if (String(cats[i].id) === cid)
                    return String(cats[i].name || "收藏");
            }
        }
        if (s.indexOf("fav") === 0) {
            var n = parseInt(s.slice(3), 10);
            return (isNaN(n) || n <= 0) ? "收藏" : ("收藏" + n);
        }
        return "收藏";
    }

    // 收藏类标记统一用主题蓝，待删用红
    function markColor(state) {
        return String(state || "") === "delete" ? Tokens.danger : Tokens.accent;
    }

    // ------------------------------------------------------------ 排序悬停菜单
    function openSortMenu() {
        if (typeof sortBtn !== "undefined" && sortBtn) {
            var p = sortBtn.mapToItem(root, 0, sortBtn.height + 4);
            var menuW = 178;
            root.sortMenuX = Math.max(8, Math.min(root.width - menuW - 8,
                                                   p.x + sortBtn.width - menuW));
            root.sortMenuY = p.y;
        }
        root.sortMenuOpen = true;
    }

    function applySortChoice(mode, asc) {
        if (mode >= 0)
            root.sortMode = Number(mode);
        if (asc >= 0)
            root.sortAsc = Number(asc) !== 0;
        root.rebuild();
    }

    // 键盘 Delete / Backspace：有选中图片则标记待删除；只选中文件夹则询问移入回收站
    function deleteSelected() {
        if (root.selectionCount > 0) {
            root.batchMark("delete");
            return;
        }
        if (root.focusedFolder !== "") {
            root.pendingTrashFolder = root.focusedFolder;
            folderTrashDialog.visible = true;
        }
    }

    // ------------------------------------------------------------ 框选
    readonly property real cellW: root.cellSize
    // 底部信息条要放两行（文件名 + 分辨率·大小），所以比单行高 14
    readonly property real cellH: root.cellSize + 44

    // 元信息节流：后台解码并发数有限，每回来一条就整表重排会卡，
    // 攒 200ms 刷一次。
    Timer {
        id: metaTimer
        interval: 200
        repeat: false
        onTriggered: {
            root.metaVersion += 1;
            if (root.sortMode === 0) return;
            // 按大小、时间或时长排序时，异步读到的值也会改变排列。
            // 按住鼠标期间保持卡片位置不动。
            if (motion.active || bandArea.pressed || listView.moving) restart();
            else root.rebuild(true);
        }
    }

    // 视口上报节流：滚动过程中每 80ms 告诉一次后台「现在看的是第几行」，
    // 缩略图调度据此实时改优先级（滑到哪、哪里先出图）。
    Timer {
        id: viewportTimer
        interval: 80
        repeat: false
        onTriggered: {
            if (!root.onScreen) return;
            if (root.viewMode === 0)
                grid.reportViewport();
            else
                listView.reportViewport();
        }
    }

    // 取某个 mediaId 的最新元信息（读的是模型，不是快照）。
    // 通过 root.metaVersion 建立依赖：元信息更新后绑定自动重算。
    // 一次调用就拿到整行；旧写法每个字段各查一次（分辨率 + 大小 = 4 次
    // 跨语言调用），一屏 60 个格子每次元信息刷新要花掉几十毫秒。
    function infoOf(mediaId) {
        var v = root.metaVersion;
        if (!root.media)
            return ({});
        return root.media.infoOfId(Number(mediaId)) || ({});
    }

    function resolutionFrom(m) {
        var w = Number((m || {}).width || 0);
        var h = Number((m || {}).height || 0);
        if (w <= 0 || h <= 0)
            return "—";
        return w + "×" + h;
    }

    function sizeFrom(m) {
        var s = Number((m || {}).size || 0);
        return s > 0 ? root.formatSize(s) : "—";
    }

    function shotFrom(m) {
        var t = Number((m || {}).shotTime || 0);
        if (!(t > 0))
            t = Number((m || {}).mtime || 0);       // 没有 EXIF 就用文件时间
        if (!(t > 0))
            return "—";
        var d = new Date(t * 1000);
        function pad(n) { return n < 10 ? "0" + n : String(n); }
        return d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate())
               + " " + pad(d.getHours()) + ":" + pad(d.getMinutes());
    }

    function resolutionOf(mediaId) {
        return root.resolutionFrom(root.infoOf(mediaId));
    }

    function sizeTextOf(mediaId) {
        return root.sizeFrom(root.infoOf(mediaId));
    }

    function shotTextOf(mediaId) {
        return root.shotFrom(root.infoOf(mediaId));
    }

    function kindFrom(m) {
        var k = String((m || {}).kind || "");
        if (k === "video")
            return "视频";
        if (k === "raw")
            return "RAW";
        return "图片";
    }

    function kindTextOf(mediaId) {
        return root.kindFrom(root.infoOf(mediaId));
    }

    function cellRect(i) {
        // 框选使用「内容坐标系」：网格滚动时格子坐标不动，框选终点随鼠标
        // 在内容坐标里延伸，自动滚屏才能连续选中下面几屏的图片。
        var cols = Math.max(1, Math.floor(grid.width / root.cellW));
        var c = i % cols;
        var r = Math.floor(i / cols);
        return Qt.rect(c * root.cellW, r * root.cellH, root.cellW, root.cellH);
    }

    function rectsIntersect(a, b) {
        return a.x < b.x + b.width && a.x + a.width > b.x
               && a.y < b.y + b.height && a.y + a.height > b.y;
    }

    function isOverCell(x, y) {
        if (!grid.visible)
            return false;
        var cols = Math.max(1, Math.floor(grid.width / root.cellW));
        var gx = x + grid.contentX;
        var gy = y + grid.contentY;
        if (gx < 0 || gy < 0)
            return false;
        var col = Math.floor(gx / root.cellW);
        // 右侧不足一列的空白：col >= cols 不属于任何格子（旧版算成下一行，
        // 导致右边空白长按无法拉框）
        if (col < 0 || col >= cols)
            return false;
        var row = Math.floor(gy / root.cellH);
        var idx = row * cols + col;
        if (idx < 0 || idx >= root.displayItems.length)
            return false;
        // 只把「卡片本体」当作命中：格子与卡片之间的间隙 / 留白交给框选层，
        // 这样在图片间隙、右侧空白长按都能正常拉出拖拽框。
        var lx = gx - col * root.cellW;
        var ly = gy - row * root.cellH;
        var pad = Math.max(2, Tokens.spaceXS);
        if (lx < pad || lx > root.cellW - pad || ly < pad || ly > root.cellH - pad)
            return false;
        return true;
    }

    // 点击位置对应的展示项下标（-1 = 空白 / 间隙）
    function hitItemIndex(x, y) {
        return root.isOverCell(x, y) ? root._lastHitIndex(x, y) : -1;
    }
    function _lastHitIndex(x, y) {
        var cols = Math.max(1, Math.floor(grid.width / root.cellW));
        var col = Math.floor((x + grid.contentX) / root.cellW);
        var row = Math.floor((y + grid.contentY) / root.cellH);
        return row * cols + col;
    }

    // 框选拖到网格上下边缘时根据鼠标进入边缘的深度计算滚动速度（px/s）
    function updateBandAutoSpeed(px, py) {
        var margin = 58;
        var maxSpeed = 1100;
        var speed = 0;
        if (py > grid.height - margin) {
            speed = Math.min(1.0, (py - (grid.height - margin)) / margin) * maxSpeed;
        } else if (py < margin) {
            speed = -Math.min(1.0, (margin - py) / margin) * maxSpeed;
        }
        root.bandAutoSpeed = speed;
    }

    function bandRect() {
        var x = Math.min(root.bandX0, root.bandX1);
        var y = Math.min(root.bandY0, root.bandY1);
        var w = Math.abs(root.bandX1 - root.bandX0);
        var h = Math.abs(root.bandY1 - root.bandY0);
        return Qt.rect(x, y, w, h);
    }

    function updateBandSelection() {
        var band = bandRect();
        var base = root.bandBase;
        var obj = {};
        var count = 0;
        for (var k in base) {
            if (base[k]) { obj[k] = true; count += 1; }
        }
        var baseFolder = root.bandBaseFolder;
        var folderHit = "";
        var columns = Math.max(1, Math.floor(grid.width / root.cellW));
        var first = Math.max(0, Math.floor(band.y / root.cellH) * columns);
        var end = Math.min(root.displayItems.length,
                           (Math.floor((band.y + band.height) / root.cellH) + 1) * columns);
        for (var i = first; i < end; ++i) {
            var entry = root.displayItems[i];
            var cell = cellRect(i);
            if (!rectsIntersect(band, cell))
                continue;
            if (entry.isFolder === true) {
                if (folderHit === "")
                    folderHit = String(entry.path || "");
                continue;
            }
            var id = entry.mediaId;
            if (obj[id] === undefined) {
                obj[id] = true;
                count += 1;
            }
        }
        root.focusedFolder = count ? "" : (folderHit || baseFolder);
        if (!root.bandCtrl) root.anchorMediaId = 0;
        root.selected = obj;
        root.selectionCount = count;
    }

    // ------------------------------------------------------------ 信号
    Connections {
        target: root.media
        function onCountChanged() { root.rebuild(); }
        // onScreen=false（查看器/核对清单）时 rebuild 只记脏，回到工作区再一次性重建
        function onMarksChanged() {
            // 标记变化只让各委托按 mediaId 重新求值即可，不再整表重排重建
            //（整表重建会打断标记过渡动画，也会在连续标记时卡顿）。
            if (!root.onScreen) return;
            root.refreshMarks();
            root.markVersion += 1;
            if (root.markFilter) root.rebuild(true);
        }
        // 后台 probe 回来一条元信息（大小 / 分辨率 / 拍摄时间）就安排一次刷新
        function onMetaChanged() { metaTimer.restart(); }
        function onFolderPathChanged() {
            var prev = String(root.currentPath || "");
            var next = String(root.media.folderPath || "");
            root.currentPath = next;
            root.canRestore = aiBridge.canUndoArchive()
            if (next !== prev) {
                searchInput.text = "";
            }
            root.clearSelection();
            root.markFilter = 0;
            if (next !== "" && root.history.length === 0) {
                root.history = [next];
                root.historyIndex = 0;
            }
            root.rebuild();
        }
    }

    // 取一次「路径 -> 标记」映射（一次跨语言调用，几百格共享）
    function refreshMarks() {
        if (!root.media)
            return;
        root.markMap = root.media.markMap ? root.media.markMap() : ({});
    }

    Connections {
        target: root.canvas
        function onRootPathChanged() {
            // 换了工作目录：导航历史必须重置，否则「后退」会跳回上一个工作区
            root.history = root.currentPath !== "" ? [root.currentPath] : [];
            root.historyIndex = root.history.length - 1;
            root.navDir = 1;
            root.rebuild();
        }
        function onCountChanged() { root.rebuild(); }
    }

    Component.onCompleted: {
        if (root.currentPath !== "")
            root.history = [root.currentPath];
        root.historyIndex = root.history.length - 1;
        root.rebuild();
    }

    // ============================================================ 顶栏
    Item {
        id: toolbar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.toolbarH

        Rectangle {
            anchors.fill: parent
            color: Tokens.surface
            opacity: 0.94
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: Tokens.separator
            }
        }

        // 导航按钮：后退 / 前进 / 上一级 / 刷新（都有悬停说明与可用态）
        Row {
            id: navRow
            anchors.left: parent.left
            anchors.leftMargin: Tokens.spaceS
            anchors.verticalCenter: parent.verticalCenter
            spacing: Tokens.spaceXS

            NavButton {
                icon: "chevronLeft"
                tip: "后退到上一个文件夹"
                available: root.canBack
                onClicked: root.goBack()
            }
            NavButton {
                icon: "chevronRight"
                tip: "前进到下一个文件夹"
                available: root.canForward
                onClicked: root.goForward()
            }
            NavButton {
                icon: "arrowUp"
                tip: "上一级文件夹"
                available: root.canUp
                onClicked: root.goUp()
            }
            NavButton {
                icon: "refresh"
                tip: "刷新当前文件夹"
                available: root.currentPath !== ""
                onClicked: root.reloadCurrent()
            }
        }

        // 面包屑（锚定在 navRow 与 rightTools 之间，绝不与右侧控件重叠）
        Row {
            id: crumbRow
            anchors.left: navRow.right
            anchors.leftMargin: Tokens.spaceM
            anchors.right: rightTools.left
            anchors.rightMargin: Tokens.spaceM
            anchors.verticalCenter: parent.verticalCenter
            spacing: 2
            height: 28
            clip: true

            Repeater {
                model: root.crumbs
                delegate: Item {
                    required property var modelData
                    required property int index
                    height: 28
                    width: crumbText.implicitWidth + (index < root.crumbs.length - 1 ? 16 : 0)

                    HoverHandler { id: crumbHover }

                    Text {
                        id: crumbText
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.name
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontBody
                        color: (crumbHover.hovered && index < root.crumbs.length - 1)
                               ? Tokens.accent : Tokens.textPrimary
                        Behavior on color { ColorAnimation { duration: Tokens.durFast } }
                    }
                    Text {
                        anchors.left: crumbText.right
                        anchors.leftMargin: 2
                        anchors.verticalCenter: parent.verticalCenter
                        text: "/"
                        visible: index < root.crumbs.length - 1
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontBody
                        color: Tokens.textTertiary
                    }

                    TapHandler {
                        onTapped: {
                            // 点面包屑回上层：向左过渡；往更深的层级：向右过渡
                            var targetLen = String(modelData.path || "").length;
                            var curLen = String(root.currentPath || "").length;
                            root.navDir = targetLen < curLen ? -1 : 1;
                            root.navTo(modelData.path);
                        }
                    }
                }
            }
        }

        // 右侧：搜索 / 排序 / 视图 / 尺寸 / 设置
        Row {
            id: rightTools
            anchors.right: parent.right
            anchors.rightMargin: Tokens.spaceL
            anchors.verticalCenter: parent.verticalCenter
            spacing: Tokens.spaceS

            // 搜索框：带放大镜图标 + 占位文字
            Rectangle {
                id: searchBox
                width: root.width < 1160 ? 146 : 184
                height: 28
                radius: Tokens.radius5
                color: Tokens.surfaceSunken
                border.width: 1
                border.color: searchInput.activeFocus ? Tokens.accent : Tokens.separator
                Behavior on border.color { ColorAnimation { duration: Tokens.durFast } }

                AppIcon {
                    id: searchIcon
                    anchors.left: parent.left
                    anchors.leftMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    name: "search"
                    size: Tokens.iconSM
                    color: searchInput.activeFocus ? Tokens.accent : Tokens.textTertiary
                }

                TextInput {
                    id: searchInput
                    objectName: "workspaceSearch"
                    anchors.left: searchIcon.right
                    anchors.leftMargin: 6
                    anchors.right: searchClear.left
                    anchors.rightMargin: 2
                    anchors.verticalCenter: parent.verticalCenter
                    verticalAlignment: Text.AlignVCenter
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontData
                    color: Tokens.textPrimary
                    clip: true
                    onTextChanged: {
                        root.searchText = text;
                        root.rebuild();
                    }
                    Keys.onEscapePressed: {
                        text = "";
                        focus = false;
                    }
                }

                Text {
                    anchors.left: searchInput.left
                    anchors.verticalCenter: parent.verticalCenter
                    text: "搜索文件名"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontData
                    color: Tokens.textTertiary
                    visible: searchInput.text.length === 0
                }

                Item {
                    id: searchClear
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    width: 20
                    height: 20
                    visible: searchInput.text.length > 0

                    AppIcon {
                        anchors.centerIn: parent
                        name: "close"
                        size: 12
                        color: Tokens.textTertiary
                    }
                    TapHandler {
                        onTapped: searchInput.text = ""
                    }
                }

                TapHandler {
                    onTapped: searchInput.forceActiveFocus()
                }
            }

            // 排序：鼠标悬停自动展开菜单，可直接点选字段与升降序；点击按钮也能打开
            Rectangle {
                id: sortBtn
                width: 96
                height: 28
                radius: Tokens.radius5
                color: (sortHover.hovered || root.sortMenuOpen) ? Tokens.accentSoft : Tokens.fill
                border.width: 1
                border.color: (sortHover.hovered || root.sortMenuOpen) ? Tokens.accent : Tokens.separator
                Behavior on color { ColorAnimation { duration: Tokens.durFast } }
                Behavior on border.color { ColorAnimation { duration: Tokens.durFast } }

                Row {
                    anchors.centerIn: parent
                    spacing: 4
                    Text {
                        text: ["名称", "大小", "时间", "时长"][root.sortMode]
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        color: Tokens.textPrimary
                    }
                    AppIcon {
                        name: root.sortAsc ? "sortUp" : "sortDown"
                        size: Tokens.iconSM
                        color: Tokens.accent
                    }
                }
                HoverHandler {
                    id: sortHover
                    onHoveredChanged: {
                        if (hovered) {
                            sortCloseTimer.stop();
                            sortOpenTimer.restart();
                        } else {
                            sortOpenTimer.stop();
                            sortCloseTimer.restart();
                        }
                    }
                }
                TapHandler {
                    id: sortTap
                    onTapped: {
                        if (root.sortMenuOpen)
                            root.sortMenuOpen = false;
                        else
                            root.openSortMenu();
                    }
                }
            }

            // 视图切换
            Rectangle {
                width: 62
                height: 28
                radius: Tokens.radius5
                color: Tokens.fill
                border.width: 1
                border.color: Tokens.separator
                Row {
                    anchors.centerIn: parent
                    spacing: 0
                    Repeater {
                        model: [{ m: 0, icon: "grid", tip: "缩略图网格" },
                                { m: 1, icon: "list", tip: "详细列表" }]
                        delegate: Item {
                            required property var modelData
                            width: 30
                            height: 26
                            Rectangle {
                                anchors.centerIn: parent
                                width: 26
                                height: 22
                                radius: Tokens.radius3
                                color: root.viewMode === modelData.m
                                       ? Tokens.accentSoft
                                       : (viewHover.hovered ? Tokens.fillHover : "transparent")
                            }
                            AppIcon {
                                anchors.centerIn: parent
                                name: modelData.icon
                                size: Tokens.iconSM
                                color: root.viewMode === modelData.m ? Tokens.accent : Tokens.textSecondary
                            }
                            HoverHandler { id: viewHover }
                            TapHandler {
                                id: viewTap
                                onTapped: root.viewMode = modelData.m
                            }
                            ToolTip.visible: viewHover.hovered
                            ToolTip.text: modelData.tip
                            ToolTip.delay: 350
                        }
                    }
                }
            }

            // 缩略图尺寸
            Rectangle {
                width: 108
                height: 28
                radius: Tokens.radius5
                color: Tokens.surfaceSunken
                border.width: 1
                border.color: Tokens.separator
                GlassSlider {
                    anchors.centerIn: parent
                    width: 88
                    value: 0.45
                    onValueChanged: {
                        root.cellSize = Math.round(96 + value * (256 - 96));
                    }
                }
                HoverHandler { id: sizeHover }
                ToolTip.visible: sizeHover.hovered
                ToolTip.text: "缩略图大小"
                ToolTip.delay: 350
            }

            // 收起分析工具后仍可直接退出照片组。
            GlassButton {
                visible: !root.groupBarOpen && (!!root.inside || !!root.expanded)
                text: root.inside ? "返回工作区" : "收起照片组"
                height: 28
                fontSize: Tokens.fontLabel
                horizontalPadding: 9
                onClicked: Grouping.leave()
            }
            GlassButton {
                objectName: "localAnalysisToggle"
                text: "AI 分析"
                trailingIcon: root.groupBarOpen ? "chevronUp" : "chevronDown"
                height: 28
                fontSize: Tokens.fontLabel
                horizontalPadding: 9
                onClicked: root.groupBarOpen = !root.groupBarOpen
            }

            // 设置快捷按钮
            NavButton {
                id: toolbarSettingsBtn
                objectName: "toolbarSettingsBtn"
                icon: "settings"
                tip: "打开设置"
                available: true
                onClicked: root.openSettingsRequested("appearance")
            }
        }
    }

    Item {
        id: groupBar
        anchors.top: toolbar.bottom
        anchors.left: parent.left; anchors.right: parent.right
        anchors.leftMargin: Tokens.spaceL; anchors.rightMargin: Tokens.spaceL
        height: root.groupBarOpen ? 42 : 0
        enabled: root.groupBarOpen
        visible: height > 0
        clip: true
        opacity: height / 42
        Behavior on height {
            NumberAnimation { duration: 210; easing.type: Easing.OutCubic }
        }
        Row {
            id: groupControls
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            Rectangle {
                objectName: "aiViewSwitch"
                anchors.verticalCenter: parent.verticalCenter
                visible: root.virtual
                width: 176; height: 32; radius: 10
                color: Tokens.fill
                Rectangle {
                    x: root.after ? 89 : 3; y: 3; width: 84; height: 26
                    color: Tokens.surface; radius: 8; border.color: Tokens.separator
                    Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                }
                Row {
                    Repeater {
                        model: ["AI 识别前", "AI 识别后"]
                        delegate: Item {
                            required property int index
                            required property string modelData
                            width: 88; height: 32
                            Text {
                                anchors.centerIn: parent; text: parent.modelData
                                font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontLabel
                                font.weight: Font.DemiBold
                                color: root.after === (parent.index === 1) ? Tokens.accent : Tokens.textSecondary
                                Behavior on color { ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic } }
                            }
                            HoverHandler { cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: root.changeView(parent.index === 1) }
                        }
                    }
                }
            }
            GlassButton {
                objectName: "recognizeLocal"
                visible: !root.inside && !root.expanded
                enabled: root.classifier.ready && root.rawItems.length > 1
                text: root.classifier.progress >= 0 ? ("取消 · " + root.classifier.progress + "%") :
                      motion.active ? "跳过动画" : root.virtual ? "本地识别" : "识别并归档…"
                primary: true
                onClicked: root.recognize()
            }
            GlassButton {
                visible: !!root.inside || !!root.expanded
                text: root.inside ? "返回工作区" : "收起照片组"
                primary: true
                onClicked: Grouping.leave()
            }
            GlassButton {
                visible: root.virtual && root.selectionCount > 1 && !root.inside && !motion.active && !root.streamGather
                text: "合并为一组"
                enabled: root.classifier.progress < 0
                onClicked: root.editGroup("merge", root.items.filter(m => root.selected[m.mediaId]).map(m => m.mediaId))
            }
        }
        Text {
            anchors.left: groupControls.right
            anchors.right: groupTools.left
            anchors.margins: 8
            anchors.verticalCenter: parent.verticalCenter
            visible: width > 48 && root.virtual
            elide: Text.ElideRight
            color: Tokens.textSecondary; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontLabel
            text: root.inside ? "组内 · " + root.items.length + " 张" :
                  root.classifier.progress >= 0 ? ("AI 识别中" +
                      (root.streamGather && root.streamGroupCount ? " · 已聚 " + root.streamGroupCount + " 组" : "")) :
                  root.groups.length ? root.groups.length + " 组" + (root.after && root.width > 1040 ? "    滚轮翻片 · 右键展开 · Alt + 右键管理" : "") : "仅在本机分析"
        }
        Row {
            id: groupTools
            anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; spacing: 6
            GlassButton {
                visible: !root.virtual && root.canRestore
                text: "撤回上次归档"
                onClicked: undoDialog.visible = true
            }
            GlassButton {
                visible: root.virtual && root.classifier.canUndo && !motion.active && !root.streamGather
                text: "撤销分组操作"
                enabled: root.classifier.progress < 0
                onClicked: root.editGroup("undo", [])
            }
            GlassButton {
                visible: root.virtual && root.classifier.hasEdits && !motion.active && !root.streamGather
                text: "撤销全部分类"
                enabled: root.classifier.progress < 0
                onClicked: clearDialog.visible = true
            }
            GlassButton {
                icon: "settings"; text: root.width > 1020 ? "识别与分类" : ""
                onClicked: root.openSettingsRequested("classification")
            }
        }
    }
    // 右键菜单：玻璃风浮层（原系统原生 Menu 与整体 UI 风格不符）。
    // Esc 由 handleBack 的 activeDialog.cancel() 优先关闭菜单，选中项保持不变。
    GlassMenu {
        id: groupMenu
        items: {
            var g = root.membership[root.menuId]
            return [
                { text: "在查看器中打开", icon: "image" },
                { text: "双图对比", icon: "grid", enabled: !!g && g.ids.length > 1 },
                { text: "设为固定封面", icon: "star" },
                { text: "将此照片移出组", icon: "dismiss" },
                { text: "解散整组", icon: "trash", danger: true, separatorBefore: true }
            ]
        }
        onTriggered: function(index) {
            var g = root.membership[root.menuId]
            if (!g) return
            if (index === 0) root.groupRequested(root.menuId, g.ids, false)
            else if (index === 1) root.groupRequested(root.menuId, g.ids, true)
            else if (index === 2) root.editGroup("cover", [root.menuId])
            else if (index === 3) root.editGroup("remove", [root.menuId])
            else if (index === 4) root.editGroup("dissolve", [root.menuId])
        }
    }
    GlassMenu {
        id: scopeMenu
        menuWidth: 232
        items: [
            { text: "仅标记当前显示的照片" },
            { text: "标记整组（当前筛选内）" },
            { text: "取消", separatorBefore: true }
        ]
        onTriggered: function(index) {
            if (index === 0) root.applyMark(root.pendingMark, root.markTargets)
            else if (index === 1) root.applyMark(root.pendingMark, Grouping.range(root.markTargets, "group"))
        }
    }
    GlassDialog {
        id: clearDialog; z: 1100
        title: "撤销全部虚拟分类？"
        message: "将清除当前目录的分组、固定封面及手动排除记录。原照片和选片标记保持不变。"
        confirmText: "清除分类"
        onConfirmed: root.editGroup("clear", [])
    }
    GlassDialog {
        id: archiveDialog; z: 1100
        title: "确认实体归档"
        message: "将移动 " + (root.archivePlan.count || 0) + " 个文件（含配对 RAW），在当前目录的「相似照片」下创建 " + (root.archivePlan.groups || 0) + " 个子文件夹。移动后原路径上的标记将不再显示。"
        confirmText: root.archivePlan.large ? "下一步" : "移动文件"
        onConfirmed: if (root.archivePlan.large) largeDialog.visible = true
                     else root.feedback(aiBridge.confirmLocalArchive(false))
    }
    GlassDialog {
        id: largeDialog; z: 1101
        title: "单独授权大文件"
        message: "本次归档包含 " + (root.archivePlan.large || 0) + " 个超过阈值的文件。确认允许移动这些大文件并执行归档？"
        confirmText: "授权并移动"
        onConfirmed: root.feedback(aiBridge.confirmLocalArchive(true))
    }
    GlassDialog {
        id: undoDialog; z: 1100
        title: "撤回上次实体归档？"
        message: "将最近一次归档的文件移回原目录，遇到重名时自动编号。"
        onConfirmed: root.feedback(aiBridge.undoArchive())
    }

    Rectangle {
        visible: root.floating && !!root.inside
        anchors.top: groupBar.bottom; anchors.bottom: parent.bottom
        width: parent.width; color: Tokens.scrim
        MouseArea { anchors.fill: parent; onClicked: Grouping.leave() }
        GlassSurface {
            anchors.fill: parent; anchors.margins: 24; anchors.leftMargin: parent.width * .085; anchors.rightMargin: parent.width * .085
            radius: Tokens.radiusXL; flatColor: Tokens.surface; elevation: 12
            MouseArea { anchors.fill: parent }
        }
    }

    GlassDialog {
        id: folderTrashDialog
        objectName: "folderTrashDialog"
        z: 1000
        title: "移入回收站"
        message: "将把文件夹「"
                 + String(root.pendingTrashFolder || "").replace(/[\\/]+$/, "").split(/[\\/]/).pop()
                 + "」移到系统回收站，确定继续吗？"
        confirmText: "移入回收站"
        cancelText: "取消"
        danger: true
        onConfirmed: {
            if (root.pendingTrashFolder !== "" && App)
                App.trashFolder(root.pendingTrashFolder);
            root.pendingTrashFolder = "";
        }
        onCancelled: root.pendingTrashFolder = ""
    }

    // ============================================================ 网格
    // （子文件夹不再单独占一条不可滚动的 Flow，而是作为同款卡片放进网格，
    //   整页都是文件夹时也能像图片一样上下滚动。）
    GridView {
        id: grid
        objectName: "gridView"
        anchors.top: groupBar.bottom
        anchors.topMargin: root.floating && root.inside ? 38 : Tokens.spaceS
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.bottomMargin: root.floating && root.inside ? 36 : 0
        bottomMargin: root.barClearance
        anchors.leftMargin: root.floating && root.inside ? root.width * .1 : Tokens.spaceL
        anchors.rightMargin: anchors.leftMargin
        clip: true
        visible: root.viewMode === 0
        model: gridRows
        interactive: !motion.active
        opacity: root.switchOpacity
        scale: root.switchScale
        transformOrigin: Item.Top
        displaced: Transition {
            enabled: root.options.animation !== "off" && !motion.conveyor && !root.switchFading
            NumberAnimation { properties: "x,y"; duration: motion.active ? Math.min(145, motion.cadence) : 275; easing.type: Easing.OutCubic }
        }

        cellWidth: root.cellW
        cellHeight: root.cellH
        boundsBehavior: Flickable.StopAtBounds
        // 缓存区从 400 降到 200：400 像素相当于上下各多预建两整行格子
        // （一屏 28 个 → 一共建 59 个），打开大文件夹时这多出来的 30 个
        // 委托就是纯等待。200 只多预建一行，滚动时依然不会空白。
        cacheBuffer: motion.active ? 0 : 200
        // 委托池化：切目录 / 滚动时复用已创建的格子（含内部子项），
        // 不再把整屏委托销毁重建；配合 delegate 里 onMediaIdChanged 复位。
        reuseItems: true

        // 视口上报：把「现在屏幕上能看见哪几张」告诉后台，缩略图优先解码这一片，
        // 已经离开视口的请求直接丢弃。
        // 必须按 mediaId 上报：QML 里的序号是排序 / 搜索之后的序号，和模型行号
        // 不是同一套，按序号报会把可见范围算错，结果整屏都不出图。
        function reportViewport() {
            if (!root.media || root.displayItems.length === 0)
                return;
            var cols = Math.max(1, Math.floor(width / root.cellW));
            var firstRow = Math.max(0, Math.floor(contentY / root.cellH));
            var rows = Math.max(1, Math.ceil(height / root.cellH) + 2);
            var first = firstRow * cols;
            var last = Math.min(root.displayItems.length - 1,
                                (firstRow + rows) * cols + cols - 1);
            var ids = [];
            for (var i = first; i <= last; ++i) {
                var entry = root.displayItems[i];
                if (entry && entry.isFolder !== true)
                    ids.push(entry.mediaId);
            }
            root.media.setViewportIds(ids);
            if (motion.active) {
                let edge = Math.round(root.cellSize * root.dpr)
                for (let j = Math.max(0, ids.length - 3*cols); j < ids.length; ++j)
                    root.media.requestThumbById(ids[j], edge)
            }
        }
        onContentYChanged: viewportTimer.restart()
        onHeightChanged: viewportTimer.restart()
        onCountChanged: viewportTimer.restart()
        // 滚动期间把后台解码压到 2 路：保证滑动本身不掉帧，
        // 一停下立刻恢复满并发把这一屏补齐
        onFlickingChanged: reportScrolling()
        onMovementStarted: reportScrolling()
        onMovementEnded: reportScrolling()
        function reportScrolling() {
            if (!root.media || root.viewMode !== 0)
                return;
            root.media.setScrolling(grid.flicking || grid.moving);
        }

        delegate: Item {
            id: cell
            required property int photoKey
            required property int amount
            readonly property var modelData: (index >= 0 && root.byKey[photoKey]) || ({mediaId: 0, name:""})
            required property int index
            readonly property bool receiving: root.dragTarget === index && root.dragPhoto > 0
            function flip(direction) { if (deckLoader.item) deckLoader.item.flip(direction) }
            z: motion.active && index === motion.target ? 6 : receiving || cellHover.hovered ? 2 : 1
            readonly property real folded: root.revealId && (root.expanded || root.inside) &&
                root.membership[mediaId] && root.membership[mediaId] === root.membership[root.revealId]
                ? 1 - root.unfold : 0
            scale: 1 - .19 * folded
            rotation: (index % 3 - 1) * 6 * folded
            opacity: 1 - folded * (mediaId === root.revealId ? 0 : .94)
            transform: Translate {
                x: motion.conveyor && cell.index >= motion.shiftStart ? grid.cellWidth * motion.shift :
                   cell.folded * (root.revealX - grid.x + grid.contentX - cell.x)
                y: cell.folded * (root.revealY - grid.y + grid.contentY - cell.y) - 32 * cell.folded * (1-cell.folded)
            }
            width: grid.cellWidth
            height: grid.cellHeight

            readonly property bool isFolder: modelData.isFolder === true
            readonly property bool isFocusedFolder: isFolder && root.focusedFolder === String(modelData.path || "")
            readonly property int mediaId: isFolder ? 0 : Number(modelData.mediaId)
            readonly property bool isSelected: index >= 0 && !isFolder && root.selected[modelData.mediaId] === true
            // 标记状态直接查 root.markMap（一次取回的 JS 字典），
            // 标记变化时 marksChanged → markMap 替换 + markVersion 递增触发重算，
            // 不再每个格子跨语言调 markOf。
            readonly property string markState: isFolder ? ""
                : (root.markVersion, String(root.markMap[String(modelData.path || "")] || ""))
            readonly property bool isMarked: markState !== ""
            // 标记过渡：收藏时缩略图自下往上滑入，待删时自上往下滑入
            property real markNudge: 0
            property real badgeOffset: 0
            property string lastMarkState: ""
            property bool markReady: false
            onMarkStateChanged: {
                var next = cell.markState;
                if (!cell.markReady) {
                    cell.lastMarkState = next;
                    return;
                }
                if (next === "") {
                    cell.lastMarkState = "";
                    markAnim.stop();
                    cell.markNudge = 0;
                    cell.badgeOffset = 0;
                    return;
                }
                if (next === cell.lastMarkState)
                    return;
                cell.lastMarkState = next;
                var up = next !== "delete";
                cell.markNudge = up ? 15 : -15;
                cell.badgeOffset = up ? 12 : -12;
                markAnim.restart();
            }
            ParallelAnimation {
                id: markAnim
                NumberAnimation {
                    target: cell
                    property: "markNudge"
                    to: 0
                    duration: 230
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: cell
                    property: "badgeOffset"
                    to: 0
                    duration: 260
                    easing.type: Easing.OutCubic
                }
            }
            // 云端 AI 审片已下线，不再计算 AI 等级
            // 本格子的最新元信息：一次取回整行，分辨率 / 大小都从它算，
            // 不再每个字段各跨一次语言调用
            readonly property var cellInfo: isFolder ? ({}) : root.infoOf(cell.mediaId)

            // 缩略图地址由本单元格自己持有：只有「这张图」的缩略图到了才更新，
            // 不再让整个网格跟着 thumbVersion 重新求值（旧版每到一张图就全表重绑，
            // 既卡又会让正在加载的图片闪一下）。
            property string thumbSrc: ""
            // 委托池化后格子会被复用：onMediaIdChanged 时复位状态并重新取图
            property bool cellReady: false

            function resolveSrc() {
                if (!root.media || cell.isFolder || cell.mediaId <= 0)
                    return "";
                // 新版缩略图统一是 image://thumb/<token>（内存直供），
                // 不再有「读磁盘 PNG 转 base64」的兜底。
                return root.media.thumbUrl(cell.mediaId);
            }

            function askThumb() {
                if (!root.media || cell.isFolder || cell.mediaId <= 0)
                    return;
                // 必须按 mediaId 请求：index 是「排序 / 搜索之后的序号」，
                // 和媒体模型的行号不是一回事，用 index 会请求到别的文件。
                // 一次调用 = 要图 + 拿当前 URL（旧版要调 2~3 次跨语言）。
                cell.thumbSrc = root.media.thumbUrlById
                        ? root.media.thumbUrlById(cell.mediaId, Math.round(root.cellSize * root.dpr))
                        : cell.resolveSrc();
            }

            function refreshForItem() {
                markAnim.stop();
                cell.markNudge = 0;
                cell.badgeOffset = 0;
                cell.lastMarkState = cell.markState;
                cell.markReady = true;
                cell.thumbSrc = "";
                cell.askThumb();
            }

            Component.onCompleted: {
                cell.cellReady = true;
                cell.refreshForItem();
            }

            // 池化复用（或同一格换了数据）时重新绑定缩略图与标记状态
            onMediaIdChanged: {
                if (cell.cellReady)
                    cell.refreshForItem();
            }

            Connections {
                target: root.media
                function onThumbUrlChanged(id) {
                    if (!cell.isFolder && Number(id) === cell.mediaId)
                        cell.thumbSrc = cell.resolveSrc();
                }
            }

            // 拖动「缩略图大小」后按新尺寸重新取图
            Connections {
                target: root
                function onCellSizeChanged() { cell.askThumb(); }
            }

            Item {
                anchors.fill: parent
                anchors.margins: Tokens.spaceXS

                scale: cell.receiving ? 1.065 : cellHover.hovered && !motion.active ? 1.026 : 1
                Behavior on scale { NumberAnimation { duration: 156; easing.type: Easing.OutCubic } }
                Rectangle {
                    anchors.fill: parent; anchors.margins: -3; radius: Tokens.radiusM
                    visible: !cell.isFolder
                    color: cell.receiving ? Tokens.accent : Tokens.shadow
                    opacity: cell.receiving ? 1 : cellHover.hovered ? .55 : 0
                    Behavior on opacity { NumberAnimation { duration: 155 } }
                }
                HoverHandler {
                    id: cellHover
                    cursorShape: cell.isFolder ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onHoveredChanged: {
                        if (!cell.isFolder || !cellHover.hovered) {
                            folderPreloadTimer.stop();
                            return;
                        }
                        folderPreloadTimer.restart();
                    }
                }
                Timer {
                    id: folderPreloadTimer
                    interval: 160
                    repeat: false
                    onTriggered: {
                        if (!cell.isFolder)
                            return;
                        var fp = String(cell.modelData.path || "");
                        if (fp !== "" && App && typeof App.preloadFolder === "function")
                            App.preloadFolder(fp);
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: Tokens.radius5
                    visible: !cell.isFolder || cell.isFocusedFolder
                    color: (cell.isFolder
                            ? "transparent"
                            : ((isMarked || isSelected) ? Tokens.accentSoft : Tokens.surface))
                    border.width: cell.isFolder ? (cell.isFocusedFolder ? 2 : 1) : (isSelected ? 2 : 1)
                    border.color: (cell.isFolder
                                   ? ((cell.isFocusedFolder || cellHover.hovered) ? Tokens.accent : Tokens.separator)
                                   : (isSelected ? Tokens.accent : Tokens.separator))
                    Behavior on color { ColorAnimation { duration: Tokens.durFast } }
                    Behavior on border.color { ColorAnimation { duration: Tokens.durFast } }
                }

                Loader {
                    anchors.fill: parent; anchors.margins: 3; anchors.bottomMargin: 40
                    active: cell.isFolder
                    sourceComponent: FolderPreview {
                        path: String(cell.modelData.path || "")
                        media: root.media; tiled: root.options.folder === "tiles"
                    }
                }
                Loader {
                    id: deckLoader
                    anchors.fill: parent; anchors.margins: 3; anchors.bottomMargin: 40
                    active: cell.amount > 1 && !cell.isFolder
                    sourceComponent: StackDeck {
                        amount: cell.amount
                        natural: root.options.stack === "natural"
                        hovered: cellHover.hovered || cell.receiving
                        front: cell.thumbSrc
                        members: cell.modelData.stack ? cell.modelData.stack.ids : []
                        mid: cell.mediaId
                        media: root.media
                        edge: Math.round(root.cellSize * root.dpr)
                    }
                }
                Rectangle {
                    visible: cell.amount > 1
                    x: 7; y: 7; height: 21; width: numberLabel.implicitWidth + 15
                    radius: 8; color: "#ce151922"; border.color: "#55ffffff"
                    Text {
                        id: numberLabel
                        anchors.centerIn: parent
                        color: "white"; font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontLabel; font.weight: Font.DemiBold
                        text: cell.amount
                    }
                }
                Rectangle {
                    visible: root.after && !!root.membership[cell.mediaId] && !motion.active && !root.streamGather
                    anchors.right: parent.right; anchors.bottom: parent.bottom
                    anchors.margins: 5; width: 26; height: 18
                    radius: 7; color: Tokens.fillHover
                    AppIcon { name: "more"; size: 15; color: Tokens.textPrimary; anchors.centerIn: parent }
                }

                // 缩略图
                Image {
                    visible: !cell.isFolder && cell.amount < 2
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 40
                    anchors.margins: 3
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                    source: cell.thumbSrc
                    // 让 Qt 按实际设备像素解码，不要拿小图放大
                    sourceSize.width: Math.round((root.cellSize - 8) * root.dpr)
                    sourceSize.height: Math.round((root.cellSize - 44) * root.dpr)
                    opacity: cell.thumbSrc !== "" ? 1 : 0
                    Behavior on opacity { enabled: !motion.active; NumberAnimation { duration: 135; easing.type: Easing.OutCubic } }
                    transform: Translate { y: cell.markNudge }
                    Rectangle {
                        anchors.fill: parent
                        radius: Tokens.radius3
                        color: Tokens.surfaceSunken
                        border.width: 1
                        border.color: Tokens.separator
                        visible: cell.thumbSrc === ""
                    }
                }

                // 底部信息条：文件名 + 分辨率·大小（元信息异步补全，先用 — 占位）
                Text {
                    id: cellName
                    anchors.left: parent.left
                    anchors.leftMargin: 6
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    horizontalAlignment: cell.isFolder ? Text.AlignHCenter : Text.AlignLeft
                    anchors.bottom: cellMeta.top
                    anchors.bottomMargin: 1
                    text: modelData.name
                    elide: Text.ElideMiddle
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontMicro
                    color: Tokens.textPrimary
                }
                Text {
                    id: cellMeta
                    anchors.left: parent.left
                    anchors.leftMargin: 6
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 5
                    horizontalAlignment: cell.isFolder ? Text.AlignHCenter : Text.AlignLeft
                    text: cell.isFolder
                          ? (Number(modelData.mediaTotal || 0) > 0
                             ? (Number(modelData.mediaTotal || 0) + " 项 · 文件夹")
                             : "空文件夹")
                          : (root.resolutionFrom(cell.cellInfo) + " · " + root.sizeFrom(cell.cellInfo))
                    elide: Text.ElideRight
                    font.family: Tokens.fontMono
                    font.pixelSize: Tokens.fontMicro
                    color: Tokens.textTertiary
                }

                // RAW / 视频角标
                Rectangle {
                    visible: cell.amount < 2 && !cell.isFolder && (modelData.kind === "raw" || modelData.kind === "video")
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.margins: 6
                    width: kindText.implicitWidth + 8
                    height: 16
                    radius: Tokens.radiusXS
                    color: modelData.kind === "raw" ? Tokens.rawCyan : Tokens.videoViolet
                    Text {
                        id: kindText
                        anchors.centerIn: parent
                        text: modelData.kind === "raw" ? "RAW" : "视频"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontMicro
                        font.weight: Font.DemiBold
                        color: Tokens.textInverse
                    }
                }

                // 标记角标：收藏类=主题蓝并显示分类名（收藏1 / 收藏2…），待删=红
                Rectangle {
                    id: markBadge
                    objectName: "markBadge"
                    visible: cell.isMarked
                    z: 1
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 6
                    width: Math.min(parent.width - 12, markText.implicitWidth + 10)
                    height: 17
                    radius: 8
                    color: root.markColor(cell.markState)
                    transform: Translate { y: cell.badgeOffset }
                    Text {
                        id: markText
                        anchors.centerIn: parent
                        width: parent.width - 10
                        elide: Text.ElideRight
                        text: root.markLabel(cell.markState)
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontMicro
                        font.weight: Font.DemiBold
                        color: "#FFFFFF"
                    }
                }

                // 选中勾
                Rectangle {
                    visible: isSelected
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 4
                    width: 18
                    height: 18
                    radius: 9
                    color: Tokens.accent
                    AppIcon {
                        anchors.centerIn: parent
                        name: "check"
                        size: 12
                        color: Tokens.accentText
                    }
                }

            }
        }
    }

    // 点击和框选共用一次鼠标抓取。越过阈值后，即使拖回起点也不再派发单击。
    MouseArea {
        id: bandArea
        anchors.fill: grid
        enabled: grid.visible && !motion.active && !foldAnim.running
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onWheel: function(wheel) {
            let i = root.hitItemIndex(wheel.x, wheel.y)
            let delta = wheel.angleDelta.y || wheel.pixelDelta.y
            wheel.accepted = !!delta && !(wheel.modifiers & Qt.ShiftModifier) && root.cyclePhoto(i, delta > 0 ? -1 : 1)
        }
        preventStealing: true
        property int pressedIndex: -1
        property bool dragged: false

        onPressed: function(mouse) {
            root.forceActiveFocus();
            pressedIndex = root.hitItemIndex(mouse.x, mouse.y);
            dragged = false;
            root.bandCtrl = (mouse.modifiers & Qt.ControlModifier) !== 0;
            root.bandBase = root.bandCtrl ? root.selected : ({});
            root.bandBaseFolder = root.bandCtrl ? root.focusedFolder : "";
            root.bandPressX = mouse.x;
            root.bandPressY = mouse.y;
            root.bandX0 = mouse.x + grid.contentX;
            root.bandY0 = mouse.y + grid.contentY;
            root.sortMenuOpen = false;
        }

        function updateDrag(mouse) {
            if (!dragged && Math.abs(mouse.x - root.bandPressX) <= 4
                         && Math.abs(mouse.y - root.bandPressY) <= 4)
                return;
            dragged = true;
            let source = root.displayItems[pressedIndex]
            if (source && root.after && !source.isFolder && !root.membership[source.mediaId] && source.kind !== "video" && root.groups.length) {
                root.dragPhoto = source.mediaId
                root.bandLastX = mouse.x
                root.bandLastY = mouse.y
                let i = root.hitItemIndex(mouse.x, mouse.y)
                root.dragTarget = i >= 0 && root.displayItems[i].stack ? i : -1
                return
            }
            root.bandActive = true;
            root.bandLastX = mouse.x;
            root.bandLastY = mouse.y;
            root.updateBandAutoSpeed(mouse.x, mouse.y);
            root.bandX1 = mouse.x + grid.contentX;
            root.bandY1 = mouse.y + grid.contentY;
            root.updateBandSelection();
        }
        onPositionChanged: function(mouse) { if (pressed) updateDrag(mouse); }
        onReleased: function(mouse) {
            updateDrag(mouse);
            if (root.dragPhoto && root.dragTarget >= 0)
                root.editGroup("merge", [root.displayItems[root.dragTarget].mediaId, root.dragPhoto])
            root.dragPhoto = 0
            root.dragTarget = -1
            root.bandActive = false;
            root.bandAutoSpeed = 0;
        }
        onCanceled: { root.dragPhoto = 0; root.dragTarget = -1; root.bandActive = false; root.bandAutoSpeed = 0; }
        onClicked: function(mouse) {
            if (dragged) return;
            var entry = root.displayItems[pressedIndex];
            if (!entry) {
                if (!root.bandCtrl) root.clearSelection();
            } else if (entry.isFolder) {
                root.focusFolder(entry.path);
            } else if (root.after && root.membership[entry.mediaId] &&
                       (mouse.button === Qt.RightButton || ((mouse.x + grid.contentX) % root.cellW > root.cellW - 39 && (mouse.y + grid.contentY) % root.cellH > root.cellH - 35))) {
                if (entry.stack && mouse.button === Qt.RightButton && !(mouse.modifiers & Qt.AltModifier))
                    Grouping.openGroup(entry, "inline")
                else Grouping.menu(entry, grid.x + mouse.x, grid.y + mouse.y)
            } else if (mouse.modifiers & Qt.ShiftModifier) {
                root.selectRange(entry.itemIndex);
            } else if (entry.stack && !root.bandCtrl) {
                Grouping.openGroup(entry, root.options.opening)
            } else {
                root.selectOne(entry.itemIndex, root.bandCtrl);
            }
        }
        onDoubleClicked: function(mouse) {
            if (mouse.button !== Qt.LeftButton || mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier | Qt.AltModifier)) return;
            var hit = root.hitItemIndex(mouse.x, mouse.y);
            var entry = root.displayItems[hit];
            if (!entry || dragged || pressedIndex !== hit) {
                mouse.accepted = false;
                return;
            }
            if (entry.isFolder) {
                root.navDir = 1;
                root.navTo(entry.path);
            } else {
                root.openMember(entry);
            }
        }
    }

    Image {
        z: 50; visible: !!root.dragPhoto
        x: grid.x + root.bandLastX - 42; y: grid.y + root.bandLastY - 42
        width: 84; height: 84; rotation: 7; opacity: .85; clip: true
        fillMode: Image.PreserveAspectCrop
        source: root.dragPhoto ? root.media.thumbUrl(root.dragPhoto) : ""
    }
    // 框选自动滚屏：鼠标停在网格下/上边缘时持续滚动并扩选
    FrameAnimation {
        id: bandScrollAnim
        running: root.bandActive && Math.abs(root.bandAutoSpeed) > 1
                 && root.scrollLimit(grid) > 0
        onTriggered: {
            var dt = Math.max(0.001, Math.min(0.05, frameTime));
            var maxY = root.scrollLimit(grid);
            var nextY = Math.max(0, Math.min(maxY, grid.contentY + root.bandAutoSpeed * dt));
            if (Math.abs(nextY - grid.contentY) > 0.01) {
                grid.contentY = nextY;
                root.bandX1 = root.bandLastX + grid.contentX;
                root.bandY1 = root.bandLastY + grid.contentY;
                root.updateBandSelection();
            }
        }
    }

    // 框选矩形（显示在网格之上，不拦截点击）
    Item {
        anchors.fill: grid
        visible: root.bandActive
        clip: true

        Rectangle {
            x: Math.min(root.bandX0, root.bandX1) - grid.contentX
            y: Math.min(root.bandY0, root.bandY1) - grid.contentY
            width: Math.abs(root.bandX1 - root.bandX0)
            height: Math.abs(root.bandY1 - root.bandY0)
            color: Qt.rgba(0.10, 0.49, 1.0, 0.16)
            border.width: 1
            border.color: Qt.rgba(0.10, 0.49, 1.0, 0.85)
        }
    }

    // 空状态提示：区分「真的空目录 / 搜索没匹配 / 加载中」
    Text {
        id: emptyHint
        anchors.centerIn: parent
        anchors.verticalCenterOffset: 20
        width: Math.min(parent.width - Tokens.spaceXL * 2, 520)
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        visible: root.displayItems.length === 0
        text: {
            if (root.media && root.media.loading)
                return "正在加载…";
            if (String(root.searchText || "") !== "")
                return "没有找到名称包含「" + root.searchText + "」的图片或文件夹。清空搜索框即可恢复显示。";
            if (root.markFilter === 1) return "没有未标记的照片，点击下方「全部」查看所有照片。";
            if (root.markFilter === 2) return "没有待定照片，点击下方「全部」查看所有照片。";
            return "这个文件夹里没有图片或子文件夹";
        }
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontBody
        color: Tokens.textTertiary
    }

    // 详细列表模式（每行左侧带缩略图）
    Item {
        id: listArea
        anchors.top: groupBar.bottom
        anchors.topMargin: root.floating && root.inside ? 38 : Tokens.spaceS
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.bottomMargin: root.floating && root.inside ? 36 : 0
        anchors.leftMargin: root.floating && root.inside ? root.width * .1 : Tokens.spaceL
        anchors.rightMargin: anchors.leftMargin
        visible: root.viewMode === 1
        opacity: root.switchOpacity
        scale: root.switchScale
        transformOrigin: Item.Top

        // 表头：和下面的列宽严格对齐
        Rectangle {
            id: listHeader
            width: parent.width
            height: 28
            color: Tokens.surfaceSunken
            border.width: 1
            border.color: Tokens.separator

            Row {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: Tokens.spaceM

                Text { width: 50; height: parent.height; verticalAlignment: Text.AlignVCenter; text: "" }
                Text { width: 200; height: parent.height; verticalAlignment: Text.AlignVCenter; text: "名称"; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontCaption; font.weight: Font.DemiBold; color: Tokens.textSecondary; elide: Text.ElideRight }
                Text { width: 52; height: parent.height; verticalAlignment: Text.AlignVCenter; text: "类型"; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontCaption; font.weight: Font.DemiBold; color: Tokens.textSecondary }
                Text { width: 84; height: parent.height; verticalAlignment: Text.AlignVCenter; text: "分辨率"; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontCaption; font.weight: Font.DemiBold; color: Tokens.textSecondary }
                Text { width: 72; height: parent.height; verticalAlignment: Text.AlignVCenter; text: "大小"; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontCaption; font.weight: Font.DemiBold; color: Tokens.textSecondary; horizontalAlignment: Text.AlignRight }
                Text { width: 132; height: parent.height; verticalAlignment: Text.AlignVCenter; text: "拍摄时间"; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontCaption; font.weight: Font.DemiBold; color: Tokens.textSecondary }
                Text { width: 44; height: parent.height; verticalAlignment: Text.AlignVCenter; text: "标记"; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontCaption; font.weight: Font.DemiBold; color: Tokens.textSecondary }
            }
        }

        ListView {
            id: listView
            objectName: "listView"
            bottomMargin: root.barClearance
            anchors.top: listHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            clip: true
            model: root.viewMode === 1 ? gridRows : null
            boundsBehavior: Flickable.StopAtBounds
            // 列表行同样池化复用（切目录 / 滚动不重建行委托）
            reuseItems: true
            displaced: Transition {
                enabled: root.options.animation !== "off" && !motion.conveyor && !root.switchFading
                NumberAnimation { properties: "x,y"; duration: motion.active ? 145 : 275; easing.type: Easing.OutCubic }
            }

            function reportViewport() {
                if (!root.media || root.displayItems.length === 0)
                    return;
                var rowH = 52;
                var first = Math.max(0, Math.floor(contentY / rowH));
                var rows = Math.max(1, Math.ceil(height / rowH) + 4);
                var last = Math.min(root.displayItems.length - 1, first + rows);
                var ids = [];
                for (var i = first; i <= last; ++i) {
                    var entry = root.displayItems[i];
                    if (entry && entry.isFolder !== true)
                        ids.push(entry.mediaId);
                }
                root.media.setViewportIds(ids);
            }
            onContentYChanged: viewportTimer.restart()
            onHeightChanged: viewportTimer.restart()
            onCountChanged: viewportTimer.restart()
            onFlickingChanged: reportScrolling()
            onMovementStarted: reportScrolling()
            onMovementEnded: reportScrolling()
            function reportScrolling() {
                if (!root.media || root.viewMode !== 1)
                    return;
                root.media.setScrolling(listView.flicking || listView.moving);
            }
            // 点击列表末尾空白处：取消选择（行内点击被委托吸收，不会走到这里）
            TapHandler {
                onTapped: function (point) {
                    if (point.position.y > listView.contentHeight - listView.contentY)
                        root.clearSelection();
                }
            }

            delegate: Item {
                id: listRow
                required property int photoKey
                required property int amount
                readonly property var modelData: (index >= 0 && root.byKey[photoKey]) || ({mediaId: 0, name: ""})
                required property int index
                width: listView.width
                height: 52

                readonly property bool isFolder: modelData.isFolder === true
                readonly property bool isFocusedFolder: isFolder && root.focusedFolder === String(modelData.path || "")
                readonly property int mediaId: isFolder ? 0 : Number(modelData.mediaId)
                readonly property bool isSelected: index >= 0 && !isFolder && root.selected[modelData.mediaId] === true
                readonly property string markState: isFolder ? ""
                    : (root.markVersion, String(root.markMap[String(modelData.path || "")] || ""))
                // 整行元信息一次取回（四种文本共用，避免一行查八次）
                readonly property var rowInfo: isFolder ? ({}) : root.infoOf(listRow.mediaId)

                // 缩略图和网格一样「谁到图谁刷新」，不整表重绑
                property string thumbSrc: ""
                property bool rowReady: false

                function resolveSrc() {
                    if (!root.media || listRow.isFolder)
                        return "";
                    return root.media.thumbUrl(listRow.mediaId);
                }

                function askThumb() {
                    if (!root.media || listRow.isFolder)
                        return;
                    // 按设备像素比申请，避免 1.5 倍屏上放大后发糊；
                    // 一次调用完成「要图 + 拿当前 URL」。
                    listRow.thumbSrc = root.media.thumbUrlById
                            ? root.media.thumbUrlById(listRow.mediaId, Math.round(56 * root.dpr))
                            : listRow.resolveSrc();
                }

                function refreshForRow() {
                    listRow.thumbSrc = "";
                    listRow.askThumb();
                }

                Component.onCompleted: {
                    listRow.rowReady = true;
                    listRow.refreshForRow();
                }

                onMediaIdChanged: {
                    if (listRow.rowReady)
                        listRow.refreshForRow();
                }

                Connections {
                    target: root.media
                    function onThumbUrlChanged(id) {
                        if (!listRow.isFolder && Number(id) === listRow.mediaId)
                            listRow.thumbSrc = listRow.resolveSrc();
                    }
                }

                HoverHandler { id: listRowHover }

                Rectangle {
                    anchors.fill: parent
                    color: (listRow.isSelected || listRow.isFocusedFolder) ? Tokens.accentSoft
                           : (listRowHover.hovered ? Tokens.fill : "transparent")
                    border.width: 1
                    border.color: listRow.isFocusedFolder ? Tokens.accent : Tokens.separator
                    Behavior on color { ColorAnimation { duration: Tokens.durFast } }
                    Behavior on border.color { ColorAnimation { duration: Tokens.durFast } }
                }

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 10
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Tokens.spaceM

                    // 缩略图
                    Item {
                        width: 50
                        height: 46
                        anchors.verticalCenter: parent.verticalCenter

                        Rectangle {
                            anchors.centerIn: parent
                            width: 44
                            height: 44
                            radius: Tokens.radius3
                            color: Tokens.surfaceSunken
                            border.width: 1
                            border.color: Tokens.separator
                        }
                        Image {
                            anchors.centerIn: parent
                            width: 44
                            height: 44
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            cache: true
                            source: listRow.thumbSrc
                            sourceSize.width: Math.round(44 * root.dpr)
                            sourceSize.height: Math.round(44 * root.dpr)
                            visible: !listRow.isFolder && listRow.thumbSrc !== ""
                        }
                        AppIcon {
                            anchors.centerIn: parent
                            visible: listRow.isFolder
                            name: "folder"
                            size: 24
                            color: Tokens.accent
                        }
                        AppIcon {
                            anchors.centerIn: parent
                            visible: !listRow.isFolder && listRow.thumbSrc === ""
                            name: modelData.kind === "video" ? "play" : "image"
                            size: 18
                            color: Tokens.textTertiary
                        }
                    }

                    Text {
                        width: 200
                        anchors.verticalCenter: parent.verticalCenter
                        text: (modelData.stack ? "[" + modelData.stack.total + "]  " : "") + modelData.name
                        elide: Text.ElideMiddle
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        color: Tokens.textPrimary
                    }
                    Text {
                        width: 52
                        anchors.verticalCenter: parent.verticalCenter
                        text: listRow.isFolder ? "文件夹" : root.kindFrom(listRow.rowInfo)
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        color: Tokens.textSecondary
                    }
                    Text {
                        width: 84
                        anchors.verticalCenter: parent.verticalCenter
                        text: listRow.isFolder
                              ? (Number(modelData.mediaTotal || 0) + " 项")
                              : root.resolutionFrom(listRow.rowInfo)
                        elide: Text.ElideRight
                        font.family: Tokens.fontMono
                        font.pixelSize: Tokens.fontData
                        color: Tokens.textSecondary
                    }
                    Text {
                        width: 72
                        anchors.verticalCenter: parent.verticalCenter
                        text: listRow.isFolder
                              ? root.formatSize(Number(modelData.sizeTotal || 0))
                              : root.sizeFrom(listRow.rowInfo)
                        horizontalAlignment: Text.AlignRight
                        font.family: Tokens.fontMono
                        font.pixelSize: Tokens.fontData
                        color: Tokens.textSecondary
                    }
                    Text {
                        width: 132
                        anchors.verticalCenter: parent.verticalCenter
                        text: listRow.isFolder ? "—" : root.shotFrom(listRow.rowInfo)
                        elide: Text.ElideRight
                        font.family: Tokens.fontMono
                        font.pixelSize: Tokens.fontData
                        color: Tokens.textSecondary
                    }
                    Text {
                        width: 66
                        anchors.verticalCenter: parent.verticalCenter
                        text: listRow.markState === "" ? "—" : root.markLabel(listRow.markState)
                        elide: Text.ElideRight
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        color: listRow.markState === "" ? Tokens.textTertiary
                               : root.markColor(listRow.markState)
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: listRow.isFolder ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: function (mouse) {
                        root.forceActiveFocus();
                        if (listRow.isFolder) {
                            root.focusFolder(modelData.path);
                            return;
                        }
                        if (root.after && root.membership[modelData.mediaId] && mouse.button === Qt.RightButton) {
                            if (modelData.stack && !(mouse.modifiers & Qt.AltModifier)) Grouping.openGroup(modelData, "inline")
                            else Grouping.menu(modelData, mouse.x, listRow.mapToItem(root, 0, mouse.y).y)
                            return
                        }
                        if (modelData.stack && !(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier))) {
                            Grouping.openGroup(modelData, root.options.opening)
                            return
                        }
                        var idx = Number(modelData.itemIndex);
                        if (idx < 0)
                            return;
                        if (mouse.modifiers & Qt.ShiftModifier)
                            root.selectRange(idx);
                        else
                            root.selectOne(idx, (mouse.modifiers & Qt.ControlModifier) !== 0);
                    }
                    onDoubleClicked: function(mouse) {
                        if (mouse.button !== Qt.LeftButton || mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier | Qt.AltModifier)) return;
                        if (listRow.isFolder) {
                            root.navDir = 1;
                            root.navTo(modelData.path);
                        } else {
                            root.openMember(modelData);
                        }
                    }
                }
            }
        }
    }

    // ============================================================ 选中操作条
    Timer { id: feedbackTimer; interval: 1400 }
    Rectangle {
        visible: feedbackTimer.running && !root.favPickerVisible
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: selectionBar.top
        anchors.bottomMargin: Tokens.spaceS
        z: 7
        radius: Tokens.radiusM
        width: markFeedback.implicitWidth + 24
        height: 32
        color: Tokens.surface
        border.color: Tokens.separator
        Text {
            id: markFeedback
            anchors.centerIn: parent
            color: Tokens.textPrimary
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontBody
        }
    }

    component WorkspaceCapsule: LiquidCapsule {
        backdrop: root.viewMode === 0 ? grid : listArea
        captionPitch: root.viewMode === 0 ? root.cellH : 52
        captionHeight: root.viewMode === 0 ? root.cellH - root.cellSize : 32
        captionOffset: y - backdrop.y + (root.viewMode === 0
            ? grid.contentY - grid.originY
            : listView.contentY - listView.originY - listView.y + 10)
    }

    WorkspaceCapsule {
        id: selectionBar
        readonly property bool shown: root.selectionCount > 0 || root.focusedFolder !== ""
        anchors.bottom: statusBar.top
        anchors.bottomMargin: Tokens.spaceS
        anchors.horizontalCenter: parent.horizontalCenter
        width: selectionActions.implicitWidth + 32
        height: 50
        z: 6
        visible: shown
        enabled: shown && root.media && !root.media.loading
        onShownChanged: if (shown) selectionPop.restart()
        NumberAnimation {
            id: selectionPop
            target: selectionBar; property: "scale"
            from: 0.89; to: 1; duration: 340
            easing.type: Easing.OutBack; easing.overshoot: 1.8
        }

        Row {
            id: selectionActions
            anchors.centerIn: parent
            spacing: 3

            Text {
                id: selectionSummary
                layer.enabled: !!selectionBar.liquidTexture
                layer.effect: LiquidInk { subject: selectionSummary; host: selectionBar; role: 0 }
                text: root.selectionCount > 0 ? ("已选 " + root.selectionCount + " 项") : "已选 1 个文件夹"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontBody
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
                anchors.verticalCenter: parent.verticalCenter
            }

            LiquidAction {
                visible: root.selectionCount > 0
                text: "标记待删除"
                danger: true
                glyph: "trash"
                onClicked: root.batchMark("delete")
            }
            LiquidAction {
                visible: root.focusedFolder !== "" && root.selectionCount === 0
                text: "移入回收站"
                danger: true
                glyph: "trash"
                onClicked: {
                    root.pendingTrashFolder = root.focusedFolder;
                    folderTrashDialog.visible = true;
                }
            }
            LiquidAction {
                visible: root.selectionCount > 0
                text: "待定"
                glyph: "pending"
                onClicked: root.batchMark("pending")
            }
            LiquidAction {
                visible: root.selectionCount === 2
                text: "双图对比"
                onClicked: root.sequenceRequested(root.browseIds().filter(function(id) {
                    return root.selected[id] === true;
                }), true)
            }
            LiquidAction {
                visible: root.selectionCount > 0
                text: "标记收藏"
                active: true
                glyph: "star"
                onClicked: root.favPickerVisible = !root.favPickerVisible
            }
            LiquidAction {
                visible: root.selectionCount > 0
                text: "取消标记"
                onClicked: root.batchMark("")
            }
            LiquidAction {
                text: "清除选择"
                onClicked: root.clearSelection()
            }
        }

        // 收藏分类（动态，来自设置里的收藏分类管理）
        Row {
            id: favPickerRow
            anchors.bottom: parent.top
            anchors.bottomMargin: Tokens.spaceS
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Tokens.spaceXS
            z: 7
            visible: root.favPickerVisible
            enabled: root.favPickerVisible

            Repeater {
                model: (typeof settingsBridge !== "undefined" && settingsBridge)
                      ? settingsBridge.categoryList : []
                delegate: GlassButton {
                    required property var modelData
                    height: 28
                    fontSize: Tokens.fontData
                    text: modelData.name
                          + (modelData.shortcutLabel ? (" (" + modelData.shortcutLabel + ")") : "")
                    onClicked: root.batchFavoriteCategory(modelData.id)
                }
            }
        }
    }

    WorkspaceCapsule {
        id: statusBar
        objectName: "workspaceBar"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 18
        width: Math.min(748, parent.width - 176)
        height: 64
        z: 5

        // 前缘先走，后缘追上。快速连续切换时从当前位置接续。
        Rectangle {
            id: filterLens
            readonly property real targetX: 6 + 94 * root.markFilter
            property real front: targetX
            property real tail: targetX
            Behavior on front {
                NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.15 }
            }
            Behavior on tail {
                NumberAnimation { duration: 390; easing.type: Easing.OutBack; easing.overshoot: 1.35 }
            }
            x: Math.max(2, Math.min(front, tail))
            width: 94 + Math.abs(front - tail)
            height: 52 - Math.min(6, Math.abs(front - tail) * 0.12)
            anchors.verticalCenter: parent.verticalCenter
            radius: height / 2
            border.color: Tokens.dark ? "#55ffffff" : "#ecffffff"
            gradient: Gradient {
                GradientStop { position: 0; color: Qt.alpha(Tokens.accent, Tokens.dark ? 0.48 : 0.25) }
                GradientStop { position: 0.65; color: Qt.alpha(Tokens.accent, Tokens.dark ? 0.23 : 0.12) }
                GradientStop { position: 1; color: Qt.alpha(Tokens.accent, Tokens.dark ? 0.39 : 0.21) }
            }
        }

        Row {
            id: statusTools
            x: 6
            anchors.verticalCenter: parent.verticalCenter
            Repeater {
                model: ["全部", "未标记", "待定"]
                delegate: LiquidAction {
                    required property string modelData
                    required property int index
                    width: 94
                    stacked: true
                    glyph: ["grid", "unmarked", "pending"][index]
                    text: modelData + (index === 2 && root.media ? " " + root.media.pendingCount : "")
                    active: root.markFilter === index
                    highlighted: false
                    onClicked: root.setMarkFilter(index)
                }
            }
            Item {
                width: 12; height: 52
                Rectangle {
                    anchors.centerIn: parent
                    width: 1; height: 28; color: Tokens.separatorStrong
                }
            }
            LiquidAction {
                width: 94
                stacked: true
                glyph: "play"
                text: "继续浏览"
                enabled: root.items.length > 0
                onClicked: {
                    var mid = viewerBridge.resumeId();
                    root.photoActivated(root.browseIds().indexOf(mid) < 0 ? root.items[0].mediaId : mid);
                }
            }
            LiquidAction {
                id: quickReview
                width: 114
                stacked: true
                glyph: "review"
                text: "核对清单 " + (root.media ? root.media.markedCount : 0)
                active: enabled
                enabled: root.media && !root.media.loading && root.media.markedCount > 0
                onClicked: root.reviewRequested()
            }
        }

        Column {
            id: statusSummary
            layer.enabled: !!statusBar.liquidTexture
            layer.effect: LiquidInk { subject: statusSummary; host: statusBar; role: 0 }
            anchors.left: statusTools.right
            anchors.leftMargin: 16
            anchors.right: parent.right
            anchors.rightMargin: 26
            anchors.verticalCenter: parent.verticalCenter
            spacing: 3
            Text {
                width: parent.width
                text: "共 " + root.displayItems.length + " 项"
                      + (root.folderShownCount ? " · " + root.folderShownCount + " 个文件夹 · " + root.items.length + " 张图片" : "")
                      + (root.selectionCount ? " · 已选 " + root.selectionCount : "")
                      + (root.focusedFolder !== "" ? " · 已选 1 个文件夹" : "")
                elide: Text.ElideRight
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontLabel
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
            }
            Text {
                width: parent.width
                text: root.currentPath
                elide: Text.ElideMiddle
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontData
                color: Tokens.textPrimary
                opacity: 0.8
            }
        }
    }

    // ------------------------------------------------------------ 排序悬停菜单
    Timer {
        id: sortOpenTimer
        interval: 110
        repeat: false
        onTriggered: root.openSortMenu()
    }
    Timer {
        id: sortCloseTimer
        interval: 240
        repeat: false
        onTriggered: {
            if (!sortHover.hovered && !sortMenuHover.hovered)
                root.sortMenuOpen = false;
        }
    }

    Rectangle {
        id: sortMenu
        visible: root.sortMenuOpen || opacity > 0.01
        opacity: root.sortMenuOpen ? 1.0 : 0.0
        scale: root.sortMenuOpen ? 1.0 : 0.95
        transformOrigin: Item.TopRight
        transform: Translate {
            y: root.sortMenuOpen ? 0 : -6
            Behavior on y {
                NumberAnimation {
                    duration: root.sortMenuOpen ? Tokens.durFast : Tokens.durExit
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: root.sortMenuOpen ? Tokens.easeOut : Tokens.easeExit
                }
            }
        }
        Behavior on opacity {
            NumberAnimation { duration: root.sortMenuOpen ? Tokens.durFast : Tokens.durExit; easing.type: Easing.OutCubic }
        }
        Behavior on scale {
            NumberAnimation {
                duration: root.sortMenuOpen ? Tokens.durFast : Tokens.durExit
                easing.type: Easing.BezierSpline
                easing.bezierCurve: root.sortMenuOpen ? Tokens.easeSettle : Tokens.easeExit
            }
        }
        x: root.sortMenuX
        y: root.sortMenuY
        width: 178
        height: sortMenuCol.implicitHeight + 18
        radius: Tokens.radiusL
        color: Tokens.surface
        border.width: 1
        border.color: Tokens.separator
        z: 850

        HoverHandler {
            id: sortMenuHover
            onHoveredChanged: {
                if (hovered) {
                    sortCloseTimer.stop();
                } else if (!sortHover.hovered) {
                    sortCloseTimer.restart();
                }
            }
        }

        Column {
            id: sortMenuCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: 7
            spacing: 2

            Item {
                width: sortMenuCol.width
                height: 20
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: "排序方式"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontMicro
                    color: Tokens.textTertiary
                }
            }

            Repeater {
                model: [
                    { mode: 0, label: "名称" },
                    { mode: 1, label: "大小" },
                    { mode: 2, label: "拍摄时间" },
                    { mode: 3, label: "时长" }
                ]
                delegate: Rectangle {
                    required property var modelData
                    width: sortMenuCol.width
                    height: 30
                    radius: Tokens.radius5
                    color: root.sortMode === Number(modelData.mode)
                           ? Tokens.accentSoft
                           : (sortRowHover.hovered ? Tokens.fillHover : "transparent")

                    HoverHandler { id: sortRowHover }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        font.weight: root.sortMode === Number(modelData.mode)
                                     ? Font.DemiBold : Font.Normal
                        color: root.sortMode === Number(modelData.mode)
                               ? Tokens.accent : Tokens.textPrimary
                    }
                    AppIcon {
                        visible: root.sortMode === Number(modelData.mode)
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        name: "check"
                        size: 12
                        color: Tokens.accent
                    }
                    TapHandler {
                        onTapped: root.applySortChoice(Number(modelData.mode), -1)
                    }
                }
            }

            Rectangle {
                width: sortMenuCol.width
                height: 1
                color: Tokens.separator
            }

            Row {
                width: sortMenuCol.width
                height: 34
                spacing: 4

                Rectangle {
                    width: (parent.width - 8) / 2
                    height: 28
                    anchors.verticalCenter: parent.verticalCenter
                    radius: Tokens.radius5
                    color: root.sortAsc ? Tokens.accent : Tokens.fill
                    border.width: 1
                    border.color: root.sortAsc ? Tokens.accent : Tokens.separator

                    Text {
                        anchors.centerIn: parent
                        text: "↑ 升序"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        font.weight: Font.DemiBold
                        color: root.sortAsc ? Tokens.accentText : Tokens.textSecondary
                    }
                    TapHandler {
                        onTapped: root.applySortChoice(-1, 1)
                    }
                }
                Rectangle {
                    width: (parent.width - 8) / 2
                    height: 28
                    anchors.verticalCenter: parent.verticalCenter
                    radius: Tokens.radius5
                    color: !root.sortAsc ? Tokens.accent : Tokens.fill
                    border.width: 1
                    border.color: !root.sortAsc ? Tokens.accent : Tokens.separator

                    Text {
                        anchors.centerIn: parent
                        text: "↓ 降序"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        font.weight: Font.DemiBold
                        color: !root.sortAsc ? Tokens.accentText : Tokens.textSecondary
                    }
                    TapHandler {
                        onTapped: root.applySortChoice(-1, 0)
                    }
                }
            }
        }
    }

    function formatSize(bytes) {
        var b = Number(bytes || 0);
        if (b <= 0) return "0 B";
        var units = ["B", "KB", "MB", "GB", "TB"];
        var i = 0;
        while (b >= 1024 && i < units.length - 1) { b /= 1024; i += 1; }
        return (i === 0 ? b.toFixed(0) : b.toFixed(1)) + " " + units[i];
    }

    readonly property var activeDialog: folderTrashDialog.visible ? folderTrashDialog :
        largeDialog.visible ? largeDialog : archiveDialog.visible ? archiveDialog :
        clearDialog.visible ? clearDialog : undoDialog.visible ? undoDialog :
        groupMenu.visible ? groupMenu : scopeMenu.visible ? scopeMenu : null
    readonly property bool shortcutsEnabled: onScreen && visible && enabled && !searchInput.activeFocus
                                              && !activeDialog && media && !media.loading

    function handleBack() {
        if (activeDialog) { if (activeDialog.cancel) activeDialog.cancel(); else activeDialog.close() }
        else if (root.favPickerVisible) root.favPickerVisible = false;
        else if (root.sortMenuOpen) root.sortMenuOpen = false;
        else if (motion.active || root.streamGather) stopMotion()
        else if (root.expanded || root.inside) Grouping.leave()
        else if (root.selectionCount || root.focusedFolder) root.clearSelection();
        else root.goUp();
    }

    Shortcut {
        sequence: "Ctrl+Z"
        enabled: root.shortcutsEnabled
        autoRepeat: false
        onActivated: viewerBridge.undoWorkspace()
    }

    // Ctrl+A 全选（搜索框或弹窗获得焦点时不抢占文本全选）
    Shortcut {
        sequence: "Ctrl+A"
        enabled: root.shortcutsEnabled
        onActivated: root.selectAll()
    }

    // Delete / Backspace：选中图片 = 标记待删除；选中文件夹 = 确认后移入回收站
    Shortcut {
        sequence: "Delete"
        enabled: root.shortcutsEnabled
        onActivated: root.deleteSelected()
    }
    Shortcut {
        sequence: "Backspace"
        enabled: root.shortcutsEnabled
        onActivated: root.deleteSelected()
    }
}
