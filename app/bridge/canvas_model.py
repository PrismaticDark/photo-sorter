"""文件树模型：把 app.core.scanner 的 DirNode 树暴露成 QML 可用的扁平列表。

设计要点
--------
* 扫描在后台线程（QThreadPool + QRunnable）进行，结果通过信号回到主线程。
* 只有「已展开」的节点进入扁平列表（QML 用 Repeater 渲染）。
* 思维导图布局：根在 (0,0)，子节点 x = 父 x + 300，垂直方向按子树高度排布。
* 子目录过多时先只展开前 200 个，loadMore() 继续加载。
"""

from __future__ import annotations

import os
import threading
from dataclasses import dataclass
from typing import Any

from PySide6.QtCore import (
    QAbstractListModel,
    QByteArray,
    QModelIndex,
    QObject,
    QRunnable,
    Property,
    Qt,
    QThreadPool,
    Signal,
    Slot,
)

from app.core.engine import Priority, get_engine
from app.core.scanner import DirNode, scan_tree

# ---------------------------------------------------------------- 布局常量

H_GAP = 300.0          # 父子之间的水平间距
SLOT = 120.0           # 每个节点占据的垂直空间（节点高 72 + 间距 48）
CHILD_LIMIT = 200      # 单次展开最多加入的子节点数

_ROLE_NAMES = (
    "nodeId",
    "name",
    "path",
    "depth",
    "mediaCount",
    "mediaTotal",
    "sizeTotal",
    "x",
    "y",
    "expanded",
    "hasChildren",
    "parentId",
    "isRoot",
    # 别名角色：QML 的 Item 已有 x/y 属性，delegate 里用 required property
    # 声明角色会与 Item.x 冲突，故额外提供 nodeX / nodeY。
    "nodeX",
    "nodeY",
)


def _norm(p: str) -> str:
    """统一路径归一（绝对路径 + 大小写/斜杠归一），供键与比较共用。"""
    try:
        return os.path.normcase(os.path.abspath(str(p)))
    except Exception:
        return str(p)


@dataclass
class _Row:
    node: DirNode
    depth: int
    x: float
    y: float
    node_id: int
    parent_id: int


class _ScanWorker(QObject):
    """在后台线程里跑 scan_tree，把结果通过信号送回主线程。"""

    progress = Signal(int, str, int)
    finished = Signal(object, int)
    failed = Signal(str, int)

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._cancel = threading.Event()
        self._root: str = ""
        self._generation = 0

    def configure(self, root: str, generation: int = 0) -> None:
        self._root = root
        self._generation = int(generation)
        self._cancel = threading.Event()      # 新建，不复用旧 Event

    def cancel(self) -> None:
        self._cancel.set()

    def run(self, root: str | None = None, generation: int | None = None,
            cancel: threading.Event | None = None) -> None:  # pragma: no cover - 线程内执行
        # 目标目录、代际与取消标志都由任务携带，避免复用 worker 时共享状态
        # 被后续 configure 覆盖，导致旧任务把结果写进新目录的模型。
        target = self._root if root is None else root
        gen = self._generation if generation is None else int(generation)
        cancel = self._cancel if cancel is None else cancel
        if not target:
            self.finished.emit(None, gen)
            return
        try:
            tree = scan_tree(
                target,
                on_progress=lambda media_total, path: self._on_progress(
                    media_total, path, gen),
                cancel=cancel,
            )
        except Exception as exc:  # noqa: BLE001
            self.failed.emit(str(exc), gen)
            return
        self.finished.emit(tree, gen)

    def _on_progress(self, media_total: int, path: str, generation: int = 0) -> None:
        self.progress.emit(int(media_total), str(path), int(generation))


class _ScanTask(QRunnable):
    def __init__(self, worker: _ScanWorker, root: str, generation: int,
                 cancel: threading.Event) -> None:
        super().__init__()
        self._worker = worker
        self._root = root
        self._generation = generation
        self._cancel = cancel

    def run(self) -> None:  # pragma: no cover - 线程内执行
        self._worker.run(self._root, self._generation, self._cancel)


class CanvasModel(QAbstractListModel):
    """思维导图文件树模型。"""

    scanProgressChanged = Signal(int)
    scanCurrentPathChanged = Signal(str)
    scanBusyChanged = Signal(bool)
    rootPathChanged = Signal(str)
    countChanged = Signal()

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._rows: list[_Row] = []
        self._tree: DirNode | None = None
        self._expanded: set[str] = set()
        self._child_limit: dict[str, int] = {}
        self._ids: dict[str, int] = {}
        self._id_to_node: dict[int, DirNode] = {}
        # 全树路径索引：subfolders()/_node_for_path() 用于任意深度的导航
        # （文件夹栏、侧栏目录树），不能只依赖已展开节点才有的 _ids。
        self._tree_index: dict[str, DirNode] = {}
        self._next_id = 1
        self._height_cache: dict[str, float] = {}

        self._scan_progress = 0
        self._scan_current_path = ""
        self._scan_busy = False
        self._root_path = ""
        self._scan_generation = 0

        # 目录树扫描统一走进程优先级引擎的 P3（BACKGROUND）泳道，
        # 不再单独占一个 QThreadPool；GUI / 渲染线程的余量由引擎统一预留。
        self._engine = get_engine()
        self._channel = "canvas-%x" % id(self)
        self._worker = _ScanWorker(self)
        self._worker.progress.connect(self._on_progress)
        self._worker.finished.connect(self._on_finished)
        self._worker.failed.connect(self._on_failed)

    # ------------------------------------------------------------------ 角色

    def roleNames(self) -> dict[int, QByteArray]:  # noqa: N802 (Qt 命名)
        base = int(Qt.ItemDataRole.UserRole)
        return {
            base + 1 + i: QByteArray(name.encode("utf-8"))
            for i, name in enumerate(_ROLE_NAMES)
        }

    def rowCount(self, parent: QModelIndex = QModelIndex()) -> int:  # noqa: N802
        if parent.isValid():
            return 0
        return len(self._rows)

    def data(self, index: QModelIndex, role: int = int(Qt.ItemDataRole.DisplayRole)):
        if not index.isValid() or not (0 <= index.row() < len(self._rows)):
            return None
        row = self._rows[index.row()]
        base = int(Qt.ItemDataRole.UserRole)
        r = role - base - 1
        if r < 0 or r >= len(_ROLE_NAMES):
            return None
        node = row.node
        if r == 0:
            return row.node_id
        if r == 1:
            return node.name
        if r == 2:
            return node.path
        if r == 3:
            return row.depth
        if r == 4:
            return int(node.media_count)
        if r == 5:
            return int(node.media_total)
        if r == 6:
            return int(node.size_total)
        if r == 7:
            return float(row.x)
        if r == 8:
            return float(row.y)
        if r == 9:
            return _norm(node.path) in self._expanded
        if r == 10:
            return len(node.children) > 0
        if r == 11:
            return row.parent_id
        if r == 12:
            return row.depth == 0
        if r == 13:
            return float(row.x)
        if r == 14:
            return float(row.y)
        return None

    # ------------------------------------------------------------------ 属性

    def _get_scan_progress(self) -> int:
        return self._scan_progress

    def _get_scan_current_path(self) -> str:
        return self._scan_current_path

    def _get_scan_busy(self) -> bool:
        return self._scan_busy

    def _get_root_path(self) -> str:
        return self._root_path

    def _get_count(self) -> int:
        return len(self._rows)

    scanProgress = Property(int, _get_scan_progress, notify=scanProgressChanged)
    scanCurrentPath = Property(str, _get_scan_current_path, notify=scanCurrentPathChanged)
    scanBusy = Property(bool, _get_scan_busy, notify=scanBusyChanged)
    rootPath = Property(str, _get_root_path, notify=rootPathChanged)
    count = Property(int, _get_count, notify=countChanged)

    # ------------------------------------------------------------------ 布局

    def _visible_children(self, node: DirNode) -> list[DirNode]:
        key = _norm(node.path)
        if key not in self._expanded:
            return []
        limit = self._child_limit.get(key, CHILD_LIMIT)
        return list(node.children[:limit])

    def _height(self, node: DirNode) -> float:
        # 子树高度只依赖「可见子节点」，在一次 _layout 内不变，故可缓存。
        key = _norm(node.path)
        cached = self._height_cache.get(key)
        if cached is not None:
            return cached
        kids = self._visible_children(node)
        if not kids:
            height = SLOT
        else:
            height = max(SLOT, sum(self._height(c) for c in kids))
        self._height_cache[key] = height
        return height

    def _assign_id(self, node: DirNode) -> int:
        key = _norm(node.path)
        nid = self._ids.get(key)
        if nid is None:
            nid = self._next_id
            self._next_id += 1
            self._ids[key] = nid
        self._id_to_node[nid] = node
        return nid

    def _layout(self) -> list[_Row]:
        rows: list[_Row] = []
        tree = self._tree
        if tree is None:
            return rows

        def place(node: DirNode, depth: int, x: float, band_top: float,
                  parent_id: int) -> float:
            kids = self._visible_children(node)
            heights = [self._height(c) for c in kids]
            total = sum(heights)
            height = max(SLOT, total)
            y = band_top + (height - SLOT) * 0.5
            nid = self._assign_id(node)
            rows.append(_Row(node=node, depth=depth, x=x, y=y,
                             node_id=nid, parent_id=parent_id))
            if kids:
                top = band_top + (height - total) * 0.5
                for kid, kh in zip(kids, heights):
                    place(kid, depth + 1, x + H_GAP, top, nid)
                    top += kh
            return height

        root_height = self._height(tree)
        place(tree, 0, 0.0, -root_height * 0.5, 0)
        return rows

    def _reset(self) -> None:
        # 可见性（_expanded / _child_limit）可能已变，高度缓存整体作废。
        self._height_cache.clear()
        self.beginResetModel()
        self._rows = self._layout()
        self.endResetModel()
        self.countChanged.emit()

    # ------------------------------------------------------------------ 槽

    @Slot(str)
    def setRoot(self, rootPath: str) -> None:  # noqa: N802
        """扫描指定目录（后台线程），完成后填充模型。"""
        path = str(rootPath or "").strip()
        self.cancelScan()
        if self._root_path != path:
            self._root_path = path
            self.rootPathChanged.emit(path)
        self._tree = None
        self._expanded.clear()
        self._child_limit.clear()
        self._ids.clear()
        self._id_to_node.clear()
        self._tree_index.clear()
        self._scan_progress = 0
        self._scan_current_path = ""
        self.scanProgressChanged.emit(0)
        self.scanCurrentPathChanged.emit("")
        self._reset()

        if not path:
            self._set_busy(False)
            return

        self._set_busy(True)
        self._scan_generation += 1
        generation = self._scan_generation
        self._worker.configure(path, generation)
        try:
            self._engine.bump_generation(self._channel)
        except Exception:
            pass
        self._engine.submit(
            self._worker.run, path, generation, self._worker._cancel,
            lane=int(Priority.BACKGROUND), channel=self._channel, name="scan")

    @Slot()
    def cancelScan(self) -> None:
        """取消扫描：置取消标志并作废当前代际，已排队的旧结果不会回填。"""
        self._worker.cancel()
        self._scan_generation += 1
        try:
            self._engine.bump_generation(self._channel)  # 排队中的旧扫描出队即丢弃
        except Exception:
            pass
        self._set_busy(False)
        if self._scan_current_path:
            self._scan_current_path = ""
            self.scanCurrentPathChanged.emit("")

    @Slot(int)
    def toggleExpand(self, nodeId: int) -> None:  # noqa: N802
        node = self._id_to_node.get(int(nodeId))
        if node is None:
            return
        key = _norm(node.path)
        if key in self._expanded:
            self._expanded.discard(key)
        else:
            self._expanded.add(key)
            self._child_limit.setdefault(key, CHILD_LIMIT)
        self._reset()

    @Slot(int)
    def loadMore(self, nodeId: int) -> None:  # noqa: N802
        node = self._id_to_node.get(int(nodeId))
        if node is None:
            return
        key = _norm(node.path)
        current = self._child_limit.get(key, CHILD_LIMIT)
        if current >= len(node.children):
            return
        self._child_limit[key] = current + CHILD_LIMIT
        self._reset()

    @Slot(str)
    def expandTo(self, path: str) -> None:
        """展开到指定路径：把它的所有祖先都展开。"""
        target = str(path or "")
        if not target or self._tree is None:
            return
        node = self._find(self._tree, target)
        if node is None:
            return
        chain: list[str] = []
        cur: DirNode | None = node
        while cur is not None:
            chain.append(_norm(cur.path))
            cur = cur.parent
        for p in chain:
            self._expanded.add(p)
            self._child_limit.setdefault(p, CHILD_LIMIT)
        self._reset()

    @Slot(int, result="QVariantMap")
    def nodeAt(self, index: int) -> dict:  # noqa: N802
        if not (0 <= int(index) < len(self._rows)):
            return {}
        row = self._rows[int(index)]
        result: dict = {}
        for i, name in enumerate(_ROLE_NAMES):
            role = int(Qt.ItemDataRole.UserRole) + 1 + i
            value = self.data(self.index(int(index), 0), role)
            result[name] = value
        return result

    def _node_for_path(self, path: str):
        key = _norm(str(path or ""))
        node = self._tree_index.get(key)
        if node is not None:
            return node
        # 索引尚未建立（如扫描刚完成、_reset 早于建索引的极短窗口）时回退到可见节点。
        nid = self._ids.get(key)
        if nid is None:
            return None
        return self._id_to_node.get(nid)

    @Slot(str, result="QVariantList")
    def subfolders(self, path: str) -> list:
        """返回某目录的直接子文件夹（资源管理器式导航用）。"""
        node = self._node_for_path(str(path or ""))
        if node is None:
            return []
        out: list[dict] = []
        for child in node.children:
            out.append({
                "name": str(child.name),
                "path": str(child.path),
                "mediaCount": int(child.media_count),
                "mediaTotal": int(child.media_total),
                "sizeTotal": int(child.size_total),
                "mtime": float(getattr(child, "mtime", 0.0) or 0.0),
                "hasChildren": bool(child.children),
            })
        return out

    @Slot(str, result=int)
    def indexOfPath(self, path: str) -> int:  # noqa: N802
        target = _norm(str(path or ""))
        for i, row in enumerate(self._rows):
            if _norm(row.node.path) == target:
                return i
        return -1

    @Slot(int, result="QVariantMap")
    def positionOf(self, nodeId: int) -> dict:  # noqa: N802
        """返回某个 nodeId 的画布坐标（连线和照片墙定位用）。"""
        nid = int(nodeId)
        for row in self._rows:
            if row.node_id == nid:
                result: dict = {}
                result["x"] = float(row.x)
                result["y"] = float(row.y)
                result["nodeId"] = nid
                result["path"] = row.node.path
                result["name"] = row.node.name
                return result
        return {}

    @Slot(str, result=int)
    def nodeIdOfPath(self, path: str) -> int:  # noqa: N802
        target = _norm(str(path or ""))
        nid = self._ids.get(target)
        return int(nid) if nid is not None else 0

    @Slot()
    def clear(self) -> None:
        self.cancelScan()
        self._scan_generation += 1        # 让在途扫描的结果作废
        self._tree = None
        self._expanded.clear()
        self._child_limit.clear()
        self._ids.clear()
        self._id_to_node.clear()
        self._tree_index.clear()
        self._scan_progress = 0
        self._scan_current_path = ""
        self._set_busy(False)
        self.scanProgressChanged.emit(0)
        self.scanCurrentPathChanged.emit("")
        self._reset()

    # ------------------------------------------------------------------ 内部

    @staticmethod
    def _find(node: DirNode, path: str) -> DirNode | None:
        target = _norm(path)
        if _norm(node.path) == target:
            return node
        for child in node.children:
            found = CanvasModel._find(child, path)
            if found is not None:
                return found
        return None

    def _set_busy(self, busy: bool) -> None:
        if self._scan_busy != bool(busy):
            self._scan_busy = bool(busy)
            self.scanBusyChanged.emit(self._scan_busy)

    @Slot(int, str, int)
    def _on_progress(self, media_total: int, path: str, generation: int = 0) -> None:
        # 过期任务的进度直接丢弃，避免污染当前目录的进度条。
        if int(generation) != int(self._scan_generation):
            return
        self._scan_progress = int(media_total)
        self._scan_current_path = str(path)
        self.scanProgressChanged.emit(self._scan_progress)
        self.scanCurrentPathChanged.emit(self._scan_current_path)

    def _index_tree(self, tree: DirNode | None) -> None:
        """为整棵目录树建立 归一化路径 → 节点 的索引（迭代，避免深目录递归）。"""
        self._tree_index.clear()
        if tree is None:
            return
        stack = [tree]
        while stack:
            node = stack.pop()
            self._tree_index[_norm(node.path)] = node
            stack.extend(node.children)

    @Slot(object, int)
    def _on_finished(self, tree: object, generation: int = 0) -> None:
        # 过期扫描（用户已切到别的目录）直接丢弃，避免旧树覆盖新树
        if int(generation) != int(self._scan_generation):
            return
        self._tree = tree if isinstance(tree, DirNode) else None
        self._index_tree(self._tree)
        self._set_busy(False)
        if self._tree is not None:
            key = _norm(self._tree.path)
            self._expanded.add(key)
            self._child_limit.setdefault(key, CHILD_LIMIT)
        self._reset()

    @Slot(str, int)
    def _on_failed(self, message: str, generation: int = 0) -> None:
        # 过期任务的失败不改变当前扫描状态，避免提前关掉进度条
        if int(generation) != int(self._scan_generation):
            return
        self._set_busy(False)
        self._scan_current_path = ""
        self.scanCurrentPathChanged.emit("")
