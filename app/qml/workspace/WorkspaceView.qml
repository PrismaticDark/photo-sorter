import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Window
import glass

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
    property bool groupOpen: false
    readonly property var inspector: viewerBridge.inspector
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

    // ------------------------------------------------------------ 统一 AI 审片状态
    property bool aiBarOpen: false
    property string aiFilter: "all"
    property bool aiPreferRecycle: false
    property int aiCatIndex: 0
    // 待归档的相近组 id（点分组卡片 / 「全部归档」时填入）
    property var aiArchiveIds: []
    readonly property bool aiRunning: (typeof aiBridge !== "undefined" && aiBridge)
        ? Boolean(aiBridge.running) : false
    readonly property var folderAiStats: {
        var _v = root.aiVersion;
        if (typeof aiBridge !== "undefined" && aiBridge && root.currentPath !== "")
            return aiBridge.statsForFolder(root.currentPath);
        return ({ blue: 0, green: 0, red: 0, total: 0, local: 0, burst: 0, vlm: 0 });
    }
    // 云端 AI 默认关闭：关闭时「开始审片」只做本地判查
    readonly property bool aiCloudEnabled: (typeof aiBridge !== "undefined" && aiBridge)
        ? Boolean(aiBridge.cloudEnabled) : false
    // 相近照片分组（本地筛查 / 云端预处理后由桥接层给出）
    readonly property var aiSimilarGroups: (typeof aiBridge !== "undefined" && aiBridge)
        ? (aiBridge.similarGroups || []) : []
    readonly property bool aiBarVisible: root.aiBarOpen || root.aiRunning
        || Number(root.folderAiStats.total || 0) > 0
        || root.aiSimilarGroups.length > 0

    onAiFilterChanged: {
        root.rebuild();
    }

    // ------------------------------------------------------------ 尺寸
    readonly property int toolbarH: 52
    readonly property int statusH: 46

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
            if (root.aiFilter !== "all") {
                if (root.aiLevelFor(String(m.path || "")) !== root.aiFilter)
                    continue;
            }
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
        root.items = list;
        root.subfolders = canvas ? canvas.subfolders(root.currentPath) : [];
        // 统一展示序列：文件夹也做成和图片同款的卡片（文件夹在前）。
        // AI 等级筛选时只展示对应等级的照片，不混入文件夹。
        var display = [];
        var sub = root.subfolders || [];
        var folderCount = 0;
        if (root.aiFilter === "all" && root.markFilter === 0) {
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
        root.folderShownCount = folderCount;
        for (var ii = 0; ii < list.length; ++ii) {
            list[ii].itemIndex = ii;
            display.push(list[ii]);
        }
        // 筛选、后台重排或重新扫描后，操作范围只包含仍然可见的照片。
        if (root.selectionCount || root.anchorMediaId) {
            var kept = [];
            var anchorVisible = false;
            for (var item of list) {
                if (root.selected[item.mediaId]) kept.push(item.mediaId);
                if (root.anchorMediaId === item.mediaId) anchorVisible = true;
            }
            if (!anchorVisible) root.anchorMediaId = 0;
            if (kept.length !== root.selectionCount) root.setSelectionFromObjects(kept);
        }
        if (root.focusedFolder && !display.some(function(entry) {
            return entry.isFolder && entry.path === root.focusedFolder;
        })) root.focusedFolder = "";
        root.displayItems = display;
        // 标记映射随列表内容一起刷新（稀疏，未标记时为空字典，几乎零成本）
        if (root.media && root.media.markMap)
            root.markMap = root.media.markMap();
        root.crumbs = computeCrumbs();
        // 列表换了一批内容：立刻把新的视口范围告诉后台，缩略图按新顺序调度
        viewportTimer.restart();
        if (keepScroll && savedY > 0) {
            restoreScroll(savedY);
            Qt.callLater(function () { root.restoreScroll(savedY); });
        }
    }

    function restoreScroll(y) {
        var target = Number(y) || 0;
        if (root.viewMode === 0) {
            var maxY = Math.max(0, grid.contentHeight - grid.height);
            grid.contentY = Math.min(target, maxY);
        } else {
            var maxL = Math.max(0, listView.contentHeight - listView.height);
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
        var ids = root.selectedIds();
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

    // ------------------------------------------------------------ AI 审片等级
    // results 变化时递增 aiVersion，让单元格重新求值等级边框（避免整表重绑）。
    property int aiVersion: 0

    function _normAiKey(path) {
        return String(path || "").replace(/\\/g, "/").toLowerCase();
    }

    function aiLevelFor(path) {
        if (typeof aiBridge === "undefined" || !aiBridge || !path)
            return "";
        // 走单张查询槽：旧写法每次都把整张 results 表搬到 JS 再查一个键，
        // 每个格子、每次结果更新都要搬一遍（几百条），滚动时非常吃 CPU。
        return String(aiBridge.aiLevelOf(String(path)) || "");
    }

    function aiReasonFor(path) {
        if (typeof aiBridge === "undefined" || !aiBridge || !path)
            return "";
        return String(aiBridge.aiReasonOf(String(path)) || "");
    }

    function aiLevelColor(level) {
        if (level === "blue") return "#3B82F6";
        if (level === "green") return "#22C55E";
        if (level === "red") return "#EF4444";
        return "transparent";
    }

    function aiLevelLabel(level) {
        if (level === "blue") return "AI 收藏";
        if (level === "green") return "AI 保留";
        if (level === "red") return "AI 建议删";
        return "";
    }

    function startUnifiedAiReview() {
        if (typeof aiBridge === "undefined" || !aiBridge)
            return;
        root.aiBarOpen = true;
        var ids = root.selectedIds();
        if (!root.media || root.media.loading) return;
        if (ids.length > 0) {
            var paths = [];
            for (var i = 0; i < ids.length; ++i) {
                var p = root.media.pathOfMediaId(ids[i]);
                if (p && p !== "") paths.push(p);
            }
            if (paths.length === ids.length) aiBridge.startReview(paths);
            else App.hint("所选照片已变化，请重新选择");
            return;
        }
        if (root.currentPath !== "")
            aiBridge.startReviewFolder(root.currentPath);
    }

    function askArchiveGroup(ids, folderName, count) {
        root.aiArchiveIds = ids || [];
        var flatten = (typeof aiBridge !== "undefined" && aiBridge)
                      ? Boolean(aiBridge.similarFlatten) : false;
        var where = flatten ? "「相似照片」一个文件夹（全部摊平）"
                            : "「相似照片」下的各组子文件夹";
        if (Number(count) < 0) {
            var total = 0;
            for (var i = 0; i < root.aiArchiveIds.length; ++i) {
                var g = root.aiSimilarGroups[i];
                if (g) total += Number(g.count || 0);
            }
            aiArchiveDialog.message = "将把 " + root.aiArchiveIds.length + " 组（共 " + total
                + " 张）相近照片移动到" + where + "。\n归档后可用「撤回上一步」还原，确定继续吗？";
        } else {
            aiArchiveDialog.message = "将把 " + Number(count) + " 张相近照片移动到"
                + (flatten ? "「相似照片」文件夹" : "「相似照片/" + String(folderName || "相近照片") + "」文件夹")
                + "。\n归档后可用「撤回上一步」还原，确定继续吗？";
        }
        aiArchiveDialog.visible = true;
    }

    function activeAiCategory() {
        var cats = (typeof settingsBridge !== "undefined" && settingsBridge && settingsBridge.categoryList)
            ? settingsBridge.categoryList : [];
        if (!cats || cats.length === 0)
            return ({ id: "cat1", name: "精选" });
        var idx = root.aiCatIndex % cats.length;
        return cats[idx];
    }

    Connections {
        target: (typeof aiBridge !== "undefined") ? aiBridge : null
        function onResultsChanged() {
            root.aiVersion += 1;
            if (root.aiFilter !== "all")
                root.rebuild();
        }
        function onResultReady(path, level, reason) {
            root.aiVersion += 1;
            if (root.aiFilter !== "all")
                root.rebuild();
        }
        function onStatsChanged() {
            root.aiVersion += 1;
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
            if (bandArea.pressed || listView.moving) restart();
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
            root.groupOpen = false;
            if (next !== prev) {
                root.aiFilter = "all";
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

        // 右侧：AI 审片 / 搜索 / 排序 / 视图 / 尺寸 / 设置
        Row {
            id: rightTools
            anchors.right: parent.right
            anchors.rightMargin: Tokens.spaceL
            anchors.verticalCenter: parent.verticalCenter
            spacing: Tokens.spaceS

            // AI 审片融合入口（展开/收起工具栏下方的统一 AI 审片条）
            Rectangle {
                id: aiToggleBtn
                objectName: "aiToggleBtn"
                width: aiToggleRow.implicitWidth + 20
                height: 28
                radius: Tokens.radius5
                color: root.aiBarVisible ? Tokens.accentSoft : (aiToggleHover.hovered ? Tokens.fillHover : Tokens.fill)
                border.width: 1
                border.color: root.aiBarVisible ? Tokens.accent : Tokens.separator
                Behavior on color { ColorAnimation { duration: Tokens.durFast } }
                Behavior on border.color { ColorAnimation { duration: Tokens.durFast } }

                Row {
                    id: aiToggleRow
                    anchors.centerIn: parent
                    spacing: 5
                    Rectangle {
                        width: 7
                        height: 7
                        radius: 4
                        anchors.verticalCenter: parent.verticalCenter
                        color: root.aiRunning ? "#22C55E"
                               : (Number(root.folderAiStats.total || 0) > 0 ? Tokens.accent : Tokens.textTertiary)
                    }
                    Text {
                        text: root.aiRunning ? "AI 审片中…"
                              : (Number(root.folderAiStats.total || 0) > 0
                                 ? ("AI 审片 · " + root.folderAiStats.total) : "AI 审片")
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontData
                        font.weight: root.aiBarVisible ? Font.DemiBold : Font.Normal
                        color: root.aiBarVisible ? Tokens.accent : Tokens.textPrimary
                    }
                }
                HoverHandler { id: aiToggleHover }
                TapHandler {
                    id: aiToggleTap
                    onTapped: root.aiBarOpen = !root.aiBarOpen
                }
                ToolTip.visible: aiToggleHover.hovered
                ToolTip.text: "展开或收起 AI 审片控制条"
                ToolTip.delay: 350
            }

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

            // 设置快捷按钮
            NavButton {
                id: toolbarSettingsBtn
                objectName: "toolbarSettingsBtn"
                icon: "settings"
                tip: "打开设置（含 AI 审片配置）"
                available: true
                onClicked: root.openSettingsRequested("appearance")
            }
        }
    }

    // ============================================================ 统一 AI 审片条（融合在主工作区内）
    Item {
        id: aiBar
        objectName: "unifiedAiBar"
        anchors.top: toolbar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.aiBarVisible ? (aiBarInner.implicitHeight + Tokens.spaceS * 2) : 0
        visible: height > 1
        clip: true

        Behavior on height {
            NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }

        Rectangle {
            anchors.fill: parent
            color: Tokens.surfaceAlt
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: Tokens.separator
            }
        }

        Column {
            id: aiBarInner
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: Tokens.spaceL
            anchors.rightMargin: Tokens.spaceL
            anchors.topMargin: Tokens.spaceS
            spacing: Tokens.spaceXS

            // 第一行：开始审片 / 运行进度 + 原地分级筛选 + AI 设置入口
            Item {
                width: parent.width
                height: 30

                Row {
                    id: aiLeftRow
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Tokens.spaceS

                    GlassButton {
                        id: aiStartBtn
                        objectName: "aiStartBtn"
                        visible: !root.aiRunning
                        primary: true
                        height: 28
                        fontSize: Tokens.fontCaption
                        horizontalPadding: 12
                        verticalPadding: 0
                        text: root.aiCloudEnabled
                              ? (root.selectionCount > 0
                                 ? ("AI 审片 (已选 " + root.selectionCount + ")")
                                 : "AI 审片本文件夹")
                              : (root.selectionCount > 0
                                 ? ("本地筛查 (已选 " + root.selectionCount + ")")
                                 : "本地筛查本文件夹")
                        onClicked: root.startUnifiedAiReview()
                        HoverHandler { id: aiStartHover }
                        ToolTip.visible: aiStartHover.hovered
                        ToolTip.delay: 500
                        ToolTip.text: root.aiCloudEnabled
                                      ? "会调用云端模型复审（可在设置里关闭）"
                                      : "纯本地：直方图 / 清晰度 / 相近分组，不联网"
                    }

                    // 运行中控件
                    Row {
                        visible: root.aiRunning
                        spacing: Tokens.spaceS
                        anchors.verticalCenter: parent.verticalCenter

                        GlassProgress {
                            width: 120
                            anchors.verticalCenter: parent.verticalCenter
                            value: (typeof aiBridge !== "undefined" && aiBridge) ? Number(aiBridge.progress || 0) : 0
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: (typeof aiBridge !== "undefined" && aiBridge)
                                  ? ((aiBridge.phase === "prepare" ? "分析中 "
                                      : (aiBridge.cloudEnabled ? "AI 复审 " : "本地定级 "))
                                     + aiBridge.progressDone + "/" + aiBridge.progressTotal
                                     + (aiBridge.currentPath ? (" · " + aiBridge.currentPath) : ""))
                                  : "准备中…"
                            font.family: Tokens.fontMono
                            font.pixelSize: Tokens.fontMicro
                            color: Tokens.textSecondary
                        }
                        GlassButton {
                            height: 26
                            fontSize: Tokens.fontMicro
                            horizontalPadding: 8
                            verticalPadding: 0
                            text: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.paused) ? "继续" : "暂停"
                            onClicked: {
                                if (typeof aiBridge !== "undefined" && aiBridge) {
                                    if (aiBridge.paused) aiBridge.resumeReview();
                                    else aiBridge.pauseReview();
                                }
                            }
                        }
                        GlassButton {
                            height: 26
                            danger: true
                            fontSize: Tokens.fontMicro
                            horizontalPadding: 8
                            verticalPadding: 0
                            text: "取消"
                            onClicked: {
                                if (typeof aiBridge !== "undefined" && aiBridge)
                                    aiBridge.cancelReview();
                            }
                        }
                    }

                    // 分隔线
                    Rectangle {
                        width: 1
                        height: 16
                        anchors.verticalCenter: parent.verticalCenter
                        color: Tokens.separator
                    }

                    // 原地分级筛选（直接筛选同一个网格 / 列表）
                    GlassChip {
                        text: "全部"
                        selected: root.aiFilter === "all"
                        onClicked: root.aiFilter = "all"
                    }
                    GlassChip {
                        text: "值得收藏 " + Number(root.folderAiStats.blue || 0)
                        selected: root.aiFilter === "blue"
                        onClicked: root.aiFilter = "blue"
                    }
                    GlassChip {
                        text: "值得保留 " + Number(root.folderAiStats.green || 0)
                        selected: root.aiFilter === "green"
                        onClicked: root.aiFilter = "green"
                    }
                    GlassChip {
                        text: "建议删除 " + Number(root.folderAiStats.red || 0)
                        selected: root.aiFilter === "red"
                        onClicked: root.aiFilter = "red"
                    }

                    // 筛选时文件夹不参与 AI 分级、会被隐藏，这里明确提示一下
                    Text {
                        visible: root.aiFilter !== "all"
                                 && (root.subfolders ? root.subfolders.length : 0) > 0
                        anchors.verticalCenter: parent.verticalCenter
                        text: "仅筛选图片，文件夹已隐藏"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontMicro
                        color: Tokens.textTertiary
                    }
                }

                Row {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Tokens.spaceXS

                    GlassButton {
                        id: aiSettingsBtn
                        objectName: "aiSettingsBtn"
                        height: 26
                        icon: "settings"
                        iconSize: 13
                        fontSize: Tokens.fontCaption
                        horizontalPadding: 10
                        verticalPadding: 0
                        text: "AI 设置"
                        onClicked: root.openSettingsRequested("ai")
                    }
                }
            }

            // 第二行：批量处置 + 状态提示（有结果或有消息/可撤回记录时展示）
            Item {
                width: parent.width
                height: visible ? 28 : 0
                visible: Number(root.folderAiStats.total || 0) > 0
                         || ((typeof aiBridge !== "undefined" && aiBridge) && (aiBridge.rejectOpsCount > 0 || aiBridge.message !== ""))

                Text {
                    anchors.left: parent.left
                    anchors.right: aiBatchRow.left
                    anchors.rightMargin: Tokens.spaceM
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontFootnote
                    color: Tokens.textSecondary
                    text: (typeof aiBridge !== "undefined" && aiBridge && aiBridge.message !== "")
                          ? String(aiBridge.message)
                          : ("本目录已审 " + Number(root.folderAiStats.total || 0) + " 张"
                             + "（收藏 " + Number(root.folderAiStats.blue || 0)
                             + " · 保留 " + Number(root.folderAiStats.green || 0)
                             + " · 建议删 " + Number(root.folderAiStats.red || 0) + "）")
                }

                Row {
                    id: aiBatchRow
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Tokens.spaceXS

                    GlassButton {
                        height: 24
                        fontSize: Tokens.fontMicro
                        horizontalPadding: 8
                        verticalPadding: 0
                        visible: Number(root.folderAiStats.blue || 0) > 0
                        text: "标为收藏 → " + String(root.activeAiCategory().name || "精选")
                        onClicked: {
                            if (typeof aiBridge !== "undefined" && aiBridge) {
                                var cat = root.activeAiCategory();
                                aiBridge.confirmLevels(["blue"], String(cat.id || "cat1"));
                                root.rebuild();
                            }
                        }
                    }

                    GlassCheck {
                        id: aiRecycleCheck
                        objectName: "aiRecycleCheck"
                        anchors.verticalCenter: parent.verticalCenter
                        visible: Number(root.folderAiStats.red || 0) > 0
                        checked: root.aiPreferRecycle
                        fontSize: Tokens.fontMicro
                        text: "回收站"
                        onToggled: root.aiPreferRecycle = checked
                    }

                    GlassButton {
                        height: 24
                        danger: true
                        fontSize: Tokens.fontMicro
                        horizontalPadding: 8
                        verticalPadding: 0
                        visible: Number(root.folderAiStats.red || 0) > 0
                        text: "清理建议删除"
                        onClicked: {
                            // 会真的搬走 / 删掉文件，必须先确认：
                            // 以前点一下就直接执行，误点一次照片就没了。
                            if (typeof aiBridge === "undefined" || !aiBridge)
                                return;
                            aiRejectDialog.visible = true;
                        }
                    }

                    GlassButton {
                        height: 24
                        fontSize: Tokens.fontMicro
                        horizontalPadding: 8
                        verticalPadding: 0
                        visible: typeof aiBridge !== "undefined" && aiBridge && aiBridge.rejectOpsCount > 0
                        text: "撤回上一步"
                        onClicked: {
                            if (typeof aiBridge !== "undefined" && aiBridge)
                                aiBridge.undoReject();
                        }
                    }

                    GlassButton {
                        height: 24
                        fontSize: Tokens.fontMicro
                        horizontalPadding: 8
                        verticalPadding: 0
                        visible: Number(root.folderAiStats.total || 0) > 0
                        text: "清空结果"
                        onClicked: {
                            if (typeof aiBridge !== "undefined" && aiBridge) {
                                aiBridge.clearResults();
                                root.aiFilter = "all";
                            }
                        }
                    }
                }
            }

            // 第三行：相近照片分组（本地筛查后出现，可整组归档到一个文件夹）
            Item {
                width: parent.width
                height: visible ? 34 : 0
                visible: root.aiSimilarGroups.length > 0

                Row {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Tokens.spaceS

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "相近照片 " + root.aiSimilarGroups.length + " 组"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontFootnote
                        color: Tokens.textSecondary
                    }

                    Repeater {
                        model: root.aiSimilarGroups.slice(0, 5)
                        delegate: Item {
                            required property var modelData
                            width: 118
                            height: 30

                            Rectangle {
                                anchors.fill: parent
                                radius: Tokens.radius3
                                color: sgHover.hovered ? Tokens.fillHover : Tokens.surface
                                border.width: 1
                                border.color: Tokens.separator
                            }

                            Row {
                                anchors.left: parent.left
                                anchors.leftMargin: 4
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 6

                                Image {
                                    width: 22
                                    height: 22
                                    anchors.verticalCenter: parent.verticalCenter
                                    source: (typeof aiBridge !== "undefined" && aiBridge && modelData.thumb)
                                            ? aiBridge.thumbForPath(String(modelData.thumb)) : ""
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    cache: true
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 0
                                    Text {
                                        text: "×" + Number(modelData.count || 0) + " 张"
                                        font.family: Tokens.fontMono
                                        font.pixelSize: Tokens.fontMicro
                                        color: Tokens.textPrimary
                                    }
                                    Text {
                                        width: 78
                                        text: String(modelData.timeText || modelData.folderName || "")
                                        elide: Text.ElideRight
                                        font.family: Tokens.fontMono
                                        font.pixelSize: 9
                                        color: Tokens.textTertiary
                                    }
                                }
                            }

                            HoverHandler { id: sgHover }
                            TapHandler {
                                onTapped: root.askArchiveGroup(
                                    [modelData.id],
                                    String(modelData.folderName || "相近照片"),
                                    Number(modelData.count || 0))
                            }
                            ToolTip.visible: sgHover.hovered
                            ToolTip.delay: 400
                            ToolTip.text: "归档这组到「相似照片/"
                                          + String(modelData.folderName || "") + "」"
                        }
                    }

                    GlassButton {
                        height: 26
                        fontSize: Tokens.fontMicro
                        horizontalPadding: 8
                        verticalPadding: 0
                        visible: root.aiSimilarGroups.length > 1
                        text: "全部归档"
                        onClicked: {
                            var ids = [];
                            for (var i = 0; i < root.aiSimilarGroups.length; ++i)
                                ids.push(root.aiSimilarGroups[i].id);
                            root.askArchiveGroup(ids, "", -1);
                        }
                    }
                }
            }
        }
    }

    // AI「清理建议删除」确认框（危险操作，先问再动文件）
    // 以前用的是 Qt 原生 MessageDialog——在 Windows 上会弹成系统那种灰底
    // 老式对话框，跟整个玻璃界面完全不搭；这里换成自绘 GlassDialog。
    GlassDialog {
        id: aiRejectDialog
        // 自绘弹窗是普通 Item，必须抬到最上层，否则会被后面的照片网格盖住
        // （以前用原生窗口弹窗，不存在层级问题）
        z: 1000
        title: "清理建议删除"
        message: "将把 " + Number(root.folderAiStats.red || 0) + " 张被判为「建议删除」的照片："
                 + (root.aiPreferRecycle ? "放进系统回收站" : "移到当前目录下的 _Rejected 文件夹")
                 + "。\n处理后可点「撤回清理」还原，确定继续吗？"
        confirmText: root.aiPreferRecycle ? "放进回收站" : "移到 _Rejected"
        cancelText: "再想想"
        danger: true
        onConfirmed: {
            if (typeof aiBridge !== "undefined" && aiBridge)
                aiBridge.rejectLevels(["red"], root.aiPreferRecycle);
        }
    }

    // 相近照片归档确认框（会移动文件，先问再做）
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

    GlassDialog {
        id: aiArchiveDialog
        z: 1000
        title: "归档相近照片"
        confirmText: "开始归档"
        cancelText: "取消"
        onConfirmed: {
            if (typeof aiBridge !== "undefined" && aiBridge && root.aiArchiveIds.length > 0)
                aiBridge.archiveSimilarGroups(root.aiArchiveIds);
            root.aiArchiveIds = [];
        }
        onCancelled: root.aiArchiveIds = []
    }

    // ============================================================ 网格
    // （子文件夹不再单独占一条不可滚动的 Flow，而是作为同款卡片放进网格，
    //   整页都是文件夹时也能像图片一样上下滚动。）
    GridView {
        id: grid
        objectName: "gridView"
        anchors.top: aiBar.bottom
        anchors.topMargin: Tokens.spaceS
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: statusBar.top
        anchors.bottomMargin: 0
        anchors.leftMargin: Tokens.spaceL
        anchors.rightMargin: Tokens.spaceL
        clip: true
        visible: root.viewMode === 0
        model: root.displayItems
        cellWidth: root.cellW
        cellHeight: root.cellH
        boundsBehavior: Flickable.StopAtBounds
        // 缓存区从 400 降到 200：400 像素相当于上下各多预建两整行格子
        // （一屏 28 个 → 一共建 59 个），打开大文件夹时这多出来的 30 个
        // 委托就是纯等待。200 只多预建一行，滚动时依然不会空白。
        cacheBuffer: 200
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
            required property var modelData
            required property int index
            width: grid.cellWidth
            height: grid.cellHeight

            readonly property bool isFolder: modelData.isFolder === true
            readonly property bool isFocusedFolder: isFolder && root.focusedFolder === String(modelData.path || "")
            readonly property int mediaId: isFolder ? 0 : Number(modelData.mediaId)
            readonly property bool isSelected: !isFolder && root.selected[modelData.mediaId] === true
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
            // AI 审片等级（"" / blue / green / red）；依赖 aiVersion 触发重算
            readonly property string aiLevel: isFolder ? "" : (root.aiVersion, root.aiLevelFor(modelData.path))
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
                if (!root.media || cell.isFolder)
                    return "";
                // 新版缩略图统一是 image://thumb/<token>（内存直供），
                // 不再有「读磁盘 PNG 转 base64」的兜底。
                return root.media.thumbUrl(cell.mediaId);
            }

            function askThumb() {
                if (!root.media || cell.isFolder)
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

                // AI 审片等级边框（套在缩略图外圈，蓝=收藏 / 绿=保留 / 红=建议删除）
                Rectangle {
                    anchors.fill: parent
                    radius: Tokens.radius5
                    color: "transparent"
                    border.width: 3
                    border.color: root.aiLevelColor(cell.aiLevel)
                    visible: !cell.isFolder && cell.aiLevel !== ""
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
                    color: (cell.isFolder
                            ? ((cell.isFocusedFolder || cellHover.hovered) ? Tokens.accentSoft : Tokens.surface)
                            : ((isMarked || isSelected) ? Tokens.accentSoft : Tokens.surface))
                    border.width: cell.isFolder ? (cell.isFocusedFolder ? 2 : 1) : (isSelected ? 2 : 1)
                    border.color: (cell.isFolder
                                   ? ((cell.isFocusedFolder || cellHover.hovered) ? Tokens.accent : Tokens.separator)
                                   : (isSelected ? Tokens.accent : Tokens.separator))
                    Behavior on color { ColorAnimation { duration: Tokens.durFast } }
                    Behavior on border.color { ColorAnimation { duration: Tokens.durFast } }
                }

                // 文件夹卡片预览区：和图片缩略图同一位置、同一尺寸
                Item {
                    visible: cell.isFolder
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 40
                    anchors.margins: 3

                    Rectangle {
                        anchors.fill: parent
                        radius: Tokens.radius3
                        color: Tokens.surfaceSunken
                        border.width: 1
                        border.color: Tokens.separator
                    }
                    AppIcon {
                        anchors.centerIn: parent
                        name: "folder"
                        size: Math.round(Math.min(parent.width, parent.height) * 0.46)
                        color: Tokens.accent
                    }
                }

                // 缩略图
                Image {
                    visible: !cell.isFolder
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
                    Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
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

                // AI 审片等级角标（左上角；若有 RAW/视频角标则顺延到其下方）
                Rectangle {
                    visible: !cell.isFolder && cell.aiLevel !== ""
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.leftMargin: 6
                    anchors.topMargin: (modelData.kind === "raw" || modelData.kind === "video") ? 26 : 6
                    width: aiPillText.implicitWidth + 10
                    height: 17
                    radius: 8
                    color: root.aiLevelColor(cell.aiLevel)
                    Text {
                        id: aiPillText
                        anchors.centerIn: parent
                        text: root.aiLevelLabel(cell.aiLevel)
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontMicro
                        font.weight: Font.DemiBold
                        color: "#FFFFFF"
                    }
                }

                // RAW / 视频角标
                Rectangle {
                    visible: !cell.isFolder && (modelData.kind === "raw" || modelData.kind === "video")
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
        enabled: grid.visible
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
            root.bandActive = false;
            root.bandAutoSpeed = 0;
        }
        onCanceled: { root.bandActive = false; root.bandAutoSpeed = 0; }
        onClicked: function(mouse) {
            if (dragged) return;
            var entry = root.displayItems[pressedIndex];
            if (!entry) {
                if (!root.bandCtrl) root.clearSelection();
            } else if (entry.isFolder) {
                root.focusFolder(entry.path);
            } else if (mouse.modifiers & Qt.ShiftModifier) {
                root.selectRange(entry.itemIndex);
            } else {
                root.selectOne(entry.itemIndex, root.bandCtrl);
            }
        }
        onDoubleClicked: function(mouse) {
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
                root.photoActivated(entry.mediaId);
            }
        }
    }

    // 框选自动滚屏：鼠标停在网格下/上边缘时持续滚动并扩选
    FrameAnimation {
        id: bandScrollAnim
        running: root.bandActive && Math.abs(root.bandAutoSpeed) > 1
                 && grid.contentHeight > grid.height
        onTriggered: {
            var dt = Math.max(0.001, Math.min(0.05, frameTime));
            var maxY = Math.max(0, grid.contentHeight - grid.height);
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

    // 空状态提示：区分「真的空目录 / 搜索没匹配 / AI 筛选没结果 / 加载中」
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
            if (root.aiFilter !== "all")
                return "当前筛选条件下没有图片（文件夹不参与 AI 分级，已隐藏）。点上面的「全部」即可恢复显示。";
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
        anchors.top: aiBar.bottom
        anchors.topMargin: Tokens.spaceS
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: statusBar.top
        anchors.leftMargin: Tokens.spaceL
        anchors.rightMargin: Tokens.spaceL
        visible: root.viewMode === 1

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
                Text { width: Math.max(120, listHeader.width - 740); height: parent.height; verticalAlignment: Text.AlignVCenter; text: "AI 结论"; font.family: Tokens.fontFamily; font.pixelSize: Tokens.fontCaption; font.weight: Font.DemiBold; color: Tokens.textSecondary; elide: Text.ElideRight }
            }
        }

        ListView {
            id: listView
            objectName: "listView"
            anchors.top: listHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            clip: true
            model: root.displayItems
            boundsBehavior: Flickable.StopAtBounds
            // 列表行同样池化复用（切目录 / 滚动不重建行委托）
            reuseItems: true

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
                required property var modelData
                required property int index
                width: listView.width
                height: 52

                readonly property bool isFolder: modelData.isFolder === true
                readonly property bool isFocusedFolder: isFolder && root.focusedFolder === String(modelData.path || "")
                readonly property int mediaId: isFolder ? 0 : Number(modelData.mediaId)
                readonly property bool isSelected: !isFolder && root.selected[modelData.mediaId] === true
                readonly property string markState: isFolder ? ""
                    : (root.markVersion, String(root.markMap[String(modelData.path || "")] || ""))
                readonly property string aiLevel: isFolder ? "" : (root.aiVersion, root.aiLevelFor(modelData.path))
                readonly property string aiReason: isFolder ? "" : (root.aiVersion, root.aiReasonFor(modelData.path))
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
                        text: modelData.name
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
                    Row {
                        width: Math.max(120, listRow.width - 740)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 6
                        clip: true

                        Rectangle {
                            visible: listRow.aiLevel !== ""
                            anchors.verticalCenter: parent.verticalCenter
                            width: listAiTag.implicitWidth + 10
                            height: 18
                            radius: 9
                            color: root.aiLevelColor(listRow.aiLevel)
                            Text {
                                id: listAiTag
                                anchors.centerIn: parent
                                text: root.aiLevelLabel(listRow.aiLevel)
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontMicro
                                font.weight: Font.DemiBold
                                color: "#FFFFFF"
                            }
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.max(40, parent.width - (listRow.aiLevel !== "" ? (listAiTag.implicitWidth + 16) : 0))
                            text: listRow.aiLevel !== "" ? listRow.aiReason : "—"
                            elide: Text.ElideRight
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontCaption
                            color: listRow.aiLevel !== "" ? Tokens.textSecondary : Tokens.textTertiary
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton
                    cursorShape: listRow.isFolder ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: function (mouse) {
                        root.forceActiveFocus();
                        if (listRow.isFolder) {
                            root.focusFolder(modelData.path);
                            return;
                        }
                        var idx = Number(modelData.itemIndex);
                        if (idx < 0)
                            return;
                        if (mouse.modifiers & Qt.ShiftModifier)
                            root.selectRange(idx);
                        else
                            root.selectOne(idx, (mouse.modifiers & Qt.ControlModifier) !== 0);
                    }
                    onDoubleClicked: {
                        if (listRow.isFolder) {
                            root.navDir = 1;
                            root.navTo(modelData.path);
                        } else {
                            root.photoActivated(modelData.mediaId);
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

    Item {
        id: selectionBar
        anchors.bottom: statusBar.top
        anchors.bottomMargin: Tokens.spaceS
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(730, parent.width - Tokens.spaceXL * 2)
        height: 48
        z: 6
        visible: root.selectionCount > 0 || root.focusedFolder !== ""
        enabled: visible && root.media && !root.media.loading

        GlassSurface {
            anchors.fill: parent
            radius: Tokens.radiusL
            backdrop: null
            blurEnabled: false
            flatColor: Tokens.surface
            rimColor: Tokens.separator
            elevation: 8
        }

        Row {
            anchors.centerIn: parent
            spacing: Tokens.spaceS

            Text {
                text: root.selectionCount > 0 ? ("已选 " + root.selectionCount + " 项") : "已选 1 个文件夹"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontBody
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
                anchors.verticalCenter: parent.verticalCenter
            }

            GlassButton {
                visible: root.selectionCount > 0
                text: "标记待删除"
                danger: true
                fontSize: Tokens.fontData
                onClicked: root.batchMark("delete")
            }
            GlassButton {
                visible: root.focusedFolder !== "" && root.selectionCount === 0
                text: "移入回收站"
                danger: true
                fontSize: Tokens.fontData
                onClicked: {
                    root.pendingTrashFolder = root.focusedFolder;
                    folderTrashDialog.visible = true;
                }
            }
            GlassButton {
                visible: root.selectionCount > 0
                text: "待定"
                onClicked: root.batchMark("pending")
            }
            GlassButton {
                visible: root.selectionCount === 2
                text: "双图对比"
                onClicked: root.sequenceRequested(root.browseIds().filter(function(id) {
                    return root.selected[id] === true;
                }), true)
            }
            GlassButton {
                visible: root.selectionCount > 0
                text: "标记收藏"
                primary: true
                fontSize: Tokens.fontData
                onClicked: root.favPickerVisible = !root.favPickerVisible
            }
            GlassButton {
                visible: root.selectionCount > 0
                text: "取消标记"
                fontSize: Tokens.fontData
                onClicked: root.batchMark("")
            }
            GlassButton {
                text: "清除选择"
                fontSize: Tokens.fontData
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

    // 连拍分组仅在本地分析，不自动更改标记。
    Rectangle {
        visible: root.groupOpen
        z: 22
        anchors.bottom: statusBar.top
        anchors.left: parent.left
        anchors.margins: 12
        width: 414
        height: Math.min(360, groupList.contentHeight + 72)
        radius: 12
        color: Tokens.surface
        border.color: Tokens.separatorStrong
        MouseArea { anchors.fill: parent }
        Text {
            anchors.left: parent.left
            anchors.leftMargin: 16
            y: 19
            color: Tokens.textPrimary
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontBody
            text: root.inspector.progress < 0 ? "无法分组"
                : root.inspector.progress < 100 ? "正在本地分析  " + root.inspector.progress + "%"
                : root.inspector.groups.length ? "相似照片 · " + root.inspector.groups.length + " 组" : "未找到相似照片"
        }
        GlassButton {
            anchors.right: parent.right
            anchors.margins: 12
            y: 12
            text: root.inspector.progress >= 0 && root.inspector.progress < 100 ? "取消" : "关闭"
            onClicked: { root.groupOpen = false; root.inspector.cancelGroups(); }
        }
        ListView {
            id: groupList
            x: 14; y: 54
            width: parent.width - 28
            height: Math.max(0, parent.height - 66)
            clip: true
            model: root.inspector.groups
            delegate: Row {
                required property var modelData
                spacing: 8
                height: 38
                Text {
                    width: 210
                    height: 30
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideMiddle
                    color: Tokens.textPrimary
                    text: modelData.ids.length + " 张  ·  " + modelData.label
                }
                GlassButton { text: "浏览"; onClicked: root.sequenceRequested(modelData.ids, false) }
                GlassButton { text: "对比"; primary: true; onClicked: root.sequenceRequested(modelData.ids, true) }
            }
        }
    }

    // ============================================================ 状态栏
    Item {
        id: statusBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: root.statusH

        Rectangle {
            anchors.fill: parent
            color: Tokens.surface
            opacity: 0.94
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 1
                color: Tokens.separator
            }
        }

        Row {
            id: statusTools
            anchors.left: parent.left
            anchors.leftMargin: Tokens.spaceM
            anchors.verticalCenter: parent.verticalCenter
            spacing: 5
            Repeater {
                model: ["全部", "未标记", "待定 " + (root.media ? root.media.pendingCount : 0)]
                delegate: GlassButton {
                    required property string modelData
                    required property int index
                    text: modelData
                    primary: root.markFilter === index
                    horizontalPadding: 10
                    fontSize: Tokens.fontData
                    onClicked: root.setMarkFilter(index)
                }
            }
            GlassButton {
                text: "相似分组"
                enabled: root.items.length > 1
                fontSize: Tokens.fontData
                onClicked: {
                    root.groupOpen = !root.groupOpen;
                    if (root.groupOpen) root.inspector.groupSimilar(root.browseIds());
                    else root.inspector.cancelGroups();
                }
            }
            GlassButton {
                text: "继续浏览"
                enabled: root.items.length > 0
                fontSize: Tokens.fontData
                onClicked: {
                    var mid = viewerBridge.resumeId();
                    root.photoActivated(root.browseIds().indexOf(mid) < 0 ? root.items[0].mediaId : mid);
                }
            }
        }
        Text {
            anchors.left: statusTools.right
            anchors.leftMargin: Tokens.spaceL
            anchors.right: statusRight.left
            anchors.rightMargin: Tokens.spaceM
            anchors.verticalCenter: parent.verticalCenter
            text: root.currentPath
            elide: Text.ElideMiddle
            font.family: Tokens.fontMono
            font.pixelSize: Tokens.fontMicro
            color: Tokens.textTertiary
        }

        GlassButton {
            id: quickReview
            anchors.right: parent.right
            anchors.rightMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            text: "核对清单  " + (root.media ? root.media.markedCount : 0)
            primary: enabled
            enabled: root.media && !root.media.loading && root.media.markedCount > 0
            fontSize: Tokens.fontData
            onClicked: root.reviewRequested()
        }
        Text {
            id: statusRight
            anchors.right: quickReview.left
            anchors.rightMargin: Tokens.spaceL
            anchors.verticalCenter: parent.verticalCenter
            text: "共 " + root.displayItems.length + " 项"
                  + (root.folderShownCount > 0
                     ? ("（含 " + root.folderShownCount + " 个文件夹 · " + root.items.length + " 张图片）")
                     : "")
                  + " · 已选 " + root.selectionCount
                  + (root.focusedFolder !== "" ? " · 已选 1 个文件夹" : "")
                  + ""
            font.family: Tokens.fontMono
            font.pixelSize: Tokens.fontMicro
            color: Tokens.textSecondary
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

    readonly property var activeDialog: folderTrashDialog.visible ? folderTrashDialog
        : aiArchiveDialog.visible ? aiArchiveDialog : aiRejectDialog.visible ? aiRejectDialog : null
    readonly property bool shortcutsEnabled: onScreen && visible && enabled && !searchInput.activeFocus
                                              && !activeDialog && media && !media.loading

    function handleBack() {
        if (activeDialog) activeDialog.cancel();
        else if (root.favPickerVisible) root.favPickerVisible = false;
        else if (root.sortMenuOpen) root.sortMenuOpen = false;
        else if (root.groupOpen) { root.groupOpen = false; root.inspector.cancelGroups(); }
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
