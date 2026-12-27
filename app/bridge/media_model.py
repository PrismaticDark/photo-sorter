"""照片墙模型：某个文件夹里的媒体列表 + 缩略图后台加载。

设计要点
--------
* 列表 / 元信息探测 / 缩略图解码 / 悬停预热全部提交到统一优先级引擎
  ``app.core.engine``（P0 当前目录列举 / P1 视口缩略图 / P2 预热 / P3 探测），
  不再各自持有 QThreadPool —— 给 GUI 主线程与渲染线程留出固定余量。
* 缩略图按「是否在视口内 + 离视口多远」决定 P1 泳道内的 ``order``；
  滚动中把 P1 限到 2 路并挂起 P2，停下立刻恢复满并发。
* 用 generation 计数器丢弃快速滚动 / 切目录时过期的请求（同时同步到引擎
  通道代际，过期任务出队即丢弃）；离开视口的排队请求直接丢弃，
  再由视口兜底补队，保证「滑回来一定有图」。
* 缩略图**不再写 PNG 落盘**：圆角图直接进内存 LRU，经 ``image://thumb/<token>``
  由 ``ThumbImageProvider`` 直供 QML；磁盘上只保留 ThumbCache 的 JPEG
  （跨会话复用 + 查看器低清打底）。
* 引擎回调只把结果塞进线程安全缓冲，主线程用 16ms 定时器**合批**落地：
  消除每张缩略图一条跨线程信号带来的事件循环抖动。
"""

from __future__ import annotations

import hashlib
import json
import os
import threading
import time as _time
from bisect import bisect_left as _bisect_left
from collections import OrderedDict
from pathlib import Path
from typing import Any

from PySide6.QtCore import (
    QAbstractListModel,
    QByteArray,
    QBuffer,
    QModelIndex,
    QObject,
    Property,
    Qt,
    QTimer,
    Signal,
    Slot,
)
from PySide6.QtGui import QImage

from app.bridge.thumb_provider import ThumbImageProvider, ThumbTokenRegistry
from app.core.decoder import RAW_DECODE_VARIANT, decode_image, decode_video_frame
from app.core.engine import Priority, TaskEngine, get_engine
from app.core.media import kind_of, probe
from app.core.photo_analysis import drop_raw_duplicates
from app.core.scanner import list_media

#: 引擎结果合批窗口（毫秒）：一个 vsync 周期内到达的缩略图 / 元信息一次性落地
DRAIN_INTERVAL_MS = 16


def _shared_engine() -> TaskEngine:
    """取进程共享引擎并配置低优先级泳道预算（幂等）。"""
    eng = get_engine()
    # 查看器预取 / 悬停预热：最多 1 路，避免抢当前图与首屏缩略图的工人
    eng.set_lane_limit(Priority.PREFETCH, 1)
    # EXIF 探测 / 目录树扫描：最多 2 路
    eng.set_lane_limit(Priority.BACKGROUND, PROBE_CONCURRENT)
    # 永远给 P0（当前大图 / 当前目录列举）留出空闲工人
    eng.set_reserved_slots(1 if eng.worker_count >= 3 else 0)
    return eng

def _emit(signal: Any, *args: Any) -> bool:
    """安全 emit：对象已销毁时返回 False，不抛异常。"""
    try:
        signal.emit(*args)
        return True
    except RuntimeError:
        return False


def is_object_alive(obj: Any) -> bool:
    """QObject 的 C++ 实例是否还在。

    后台线程拿到的模型引用可能已经被销毁（退出、窗口重建），此时再
    emit 会抛 RuntimeError。拿不到 shiboken6 时保守返回 True。
    """
    if obj is None:
        return False
    try:
        import shiboken6
        return bool(shiboken6.isValid(obj))
    except Exception:
        return True


def _thumb_worker_count() -> int:
    """缩略图解码线程数。

    解码一张 1800 万像素 JPEG 到 336px 约 65ms，全是 CPU 密集型工作
    （libjpeg 熵解码单线程跑）。实测同一台 4 核 8 线程机器上：
    1 线程 15 张/秒、4 线程 47 张/秒、8 线程 76 张/秒，所以并发越高
    翻页越顺。这里按 CPU 逻辑核数放开到 8，并留出 1~2 个核给 UI 线程
    与元信息探测；可用环境变量 PHOTO_VIEWER_THUMB_WORKERS 覆盖。
    """
    env = os.environ.get("PHOTO_VIEWER_THUMB_WORKERS", "").strip()
    if env:
        try:
            return max(1, min(24, int(env)))
        except Exception:
            pass
    cpu = os.cpu_count() or 4
    # 上限从 8 收到 6：8 路整图解码 + 4 路元信息探测会把 4 核 8 线程
    # 笔记本全部占满，UI 线程抢不到 CPU，打开文件夹 / 翻页就会掉帧。
    return max(3, min(6, cpu))


MAX_CONCURRENT = _thumb_worker_count()
#: 滚动过程中的解码并发（把 CPU 让给渲染，停下后立刻恢复 MAX_CONCURRENT）
SCROLL_CONCURRENT = 2
#: 视口外「还要保留多少格」的缩略图请求。滚动时离开屏幕的请求会被丢弃，
#: 只有离视口这么近的才继续解码，避免用户滑走之后还在白烧 CPU。
THUMB_VIEW_MARGIN = 48
# 列表线程里并发 probe 的线程数。
# 这些 probe 是纯后台任务（RAW 走 rawpy、视频走 cv2，都很吃 CPU），
# 并发太高会和在看的图解码抢 CPU，表现为「一打开文件夹看图就卡」。
# 从 4 降到 2：把 CPU 留给首屏缩略图和界面事件循环。
PROBE_CONCURRENT = 2
#: 打开文件夹后先让界面把列表 / 首屏缩略图排上队，再开始 probe 元信息
PROBE_START_DELAY = 0.18
#: 文件夹列表 / 元信息快照缓存（最近打开的 N 个文件夹，来回切换秒开）
FOLDER_CACHE_LIMIT = 12
#: 跨文件夹保留的缩略图磁盘索引上限（只存路径字符串，开销很小）
THUMB_INDEX_LIMIT = 6000

#: 路径归一化（realpath）结果缓存：滚动 / 反复请求缩略图时避免重复系统调用。
_PATH_KEY_CACHE: dict[str, str] = {}
_PATH_KEY_LIMIT = 8192

_ROLE_NAMES = (
    "mediaId",
    "path",
    "name",
    "kind",
    "size",
    "width",
    "height",
    "duration",
    "camera",
    "shotTime",
    "thumbReady",
    "markState",
    "mtime",
)


def _to_data_uri(image: QImage) -> str:
    """QImage -> PNG data URI（备用通道）。

    圆角由调用方（_ThumbTask）按目标尺寸一次性画好，这里不再重复圆角，
    避免角被削两次、半径不一致。
    """
    try:
        ba = QByteArray()
        buf = QBuffer(ba)
        buf.open(QBuffer.OpenModeFlag.WriteOnly)
        image.save(buf, "PNG")
        buf.close()
        return "data:image/png;base64," + bytes(ba.toBase64()).decode("ascii")
    except Exception:
        return ""


def _round_image(image: QImage, radius: int = 18) -> QImage:
    """把图片裁成圆角（透明角）。"""
    from PySide6.QtGui import QPainter, QPainterPath

    w = max(1, image.width())
    h = max(1, image.height())
    r = max(0, min(int(radius), min(w, h) // 2))
    # 预乘 ARGB：QQuick 上传纹理时可直接用，省去渲染线程的格式转换
    canvas = QImage(w, h, QImage.Format.Format_ARGB32_Premultiplied)
    canvas.fill(Qt.GlobalColor.transparent)
    painter = QPainter(canvas)
    painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
    if r > 0:
        path = QPainterPath()
        path.addRoundedRect(0.0, 0.0, float(w), float(h), float(r), float(r))
        painter.setClipPath(path)
    painter.drawImage(0, 0, image)
    painter.end()
    return canvas


class _ListWorker(QObject):
    """列表任务的取消令牌持有者（真正的执行在引擎工人线程里）。"""

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._cancel = threading.Event()
        self._folder = ""
        self._generation = 0

    def configure(self, folder: str, generation: int = 0) -> None:
        self._folder = str(folder)
        self._generation = int(generation)
        # 新建 Event，而不是 clear()：clear 会把上一个在途任务的取消标志一起清掉
        self._cancel = threading.Event()

    def cancel(self) -> None:
        self._cancel.set()


def _blank_item(media_id: int, path: str) -> dict:
    return {
        "mediaId": media_id,
        "path": str(path),
        "name": str(path).replace("\\", "/").rsplit("/", 1)[-1],
        "kind": kind_of(path) or "image",
        "size": 0,
        "width": 0,
        "height": 0,
        "duration": 0.0,
        "camera": "",
        "shotTime": 0.0,
        "mtime": 0.0,
        "thumbReady": False,
        "thumbSize": 0,
        "_probed": False,
    }


def _list_job(folder: str, cancel: threading.Event, physical=False, flat=False) -> tuple:
    """引擎任务：列出一个文件夹里的媒体路径（不 probe）。"""
    if not folder:
        return ("listed", [], 0)
    try:
        paths = list_media(folder, cancel=cancel)
        if flat:
            from app.core.scanner import scan_tree
            tree = scan_tree(folder, cancel=cancel)
            queue = list(tree.children) if tree else []
            while queue and not cancel.is_set():
                child = queue.pop()
                paths.extend(list_media(child.path, cancel=cancel))
                queue.extend(child.children)
    except Exception as exc:  # noqa: BLE001
        return ("failed", str(exc), 0)
    if cancel.is_set():
        return None
    paths = list(paths)
    if physical:
        # The studio folds pairs in its projection only. Review always sees both files.
        from app.core.library import identity
        entries = {}
        for p in paths:
            if cancel.is_set():
                return None
            stamp = identity(p)
            if stamp:
                entries[p] = stamp
        return ("listed", entries, 0)
    # 同名的 JPG + RAW 是同一张照片：只留 JPG 一行，否则照片墙上一模一样的
    # 图出现两格，选中、标记、清理都要点两遍（RAW 由 pair_raw 一起带走）。
    try:
        paths = drop_raw_duplicates(paths)
    except Exception:
        pass
    return ("listed", paths, 0)


def _probe_job(path: str, cancel: threading.Event) -> dict | None:
    """引擎任务：读一个文件的元信息，返回与旧版一致的 payload。"""
    if cancel.is_set():
        return None
    try:
        info = probe(path)
    except Exception:  # noqa: BLE001
        info = None
    # 与旧 _ListWorker._probe_payload 完全同口径
    if info is None:
        try:
            size = int(os.path.getsize(path))
        except OSError:
            size = 0
        name = str(path).replace("\\", "/").rsplit("/", 1)[-1]
        return {
            "path": str(path),
            "name": name,
            "kind": kind_of(path) or "image",
            "size": size,
            "width": 0,
            "height": 0,
            "duration": 0.0,
            "camera": "",
            "shotTime": 0.0,
            "mtime": 0.0,
        }
    from app.core.metadata import details
    return {
        "path": info.path,
        "name": info.name,
        "kind": info.kind,
        "size": int(info.size),
        "width": int(info.width),
        "height": int(info.height),
        "duration": float(info.duration),
        "camera": info.camera,
        "shotTime": float(info.shot_time),
        # 没有 EXIF 拍摄时间的照片，界面用文件修改时间兜底
        "mtime": float(getattr(info, "mtime", 0.0) or 0.0),
        **details(info.path, info.kind),
    }


def _preload_job(folder: str) -> list[str]:
    """引擎任务：悬停预热，只列路径不 probe。"""
    paths = list(list_media(folder))
    try:
        paths = drop_raw_duplicates(paths)
    except Exception:
        pass
    return [str(p) for p in paths]


def _thumb_job(model: "MediaModel", engine: TaskEngine, media_id: int,
               path: str, size: int, generation: int,
               index: int) -> tuple | None:
    """引擎任务：解码一张缩略图 → 圆角 → 进内存直供 + 写磁盘 JPEG 缓存。

    返回交给主线程合批落地的结果元组；任务被作废返回 None（按丢弃处理）。
    """
    task = engine.current_task()
    if not is_object_alive(model):
        return None
    # 排队到真正开跑之间用户可能已经滚走 / 换了文件夹：这时直接放弃，
    # 把 65ms 的整图解码省下来给屏幕上真正需要的格子。
    if task is not None and task.stale():
        return None
    if (generation != model._generation
            or not model._wants_thumb(index)):
        return None
    variant = RAW_DECODE_VARIANT if kind_of(path) == "raw" else ""
    token_before = model._source_token(path)
    image = None
    try:
        image = model.cache.get(path, size, variant)
        if image is None:
            # 按目标边长解码即可，不再 size * 2（省一半解码像素）
            image = decode_image(path, max_edge=size)
            if image is None:
                image = decode_video_frame(path, max_edge=size)
            if image is not None and not image.isNull():
                try:
                    # expect：解码开始时的源文件版本。解码期间文件被替换时，
                    # ThumbCache 会拒绝把旧像素写到新版本的 key 下。
                    model.cache.put(path, size, image, variant,
                                    expect=token_before)
                except TypeError:
                    model.cache.put(path, size, image, variant)
                except Exception:
                    pass
    except Exception:
        image = None
    if image is None or image.isNull():
        return ("thumb_fail", int(media_id), int(size))
    # 解码期间源文件被改写：不要把旧像素挂到新版本上
    if model._source_token(path) != token_before:
        return ("thumb_fail", int(media_id), int(size))
    if task is not None and task.stale():
        return None
    # 原始（未圆角）缩略图放进内存 LRU：查看器高速连翻时直接拿它当快预览，
    # 不用读磁盘、不用查 SQLite、也不用重新解码。
    try:
        model._remember_raw_thumb(str(path), image)
    except Exception:
        pass
    # 圆角只在这里做一次（一次烘焙进缓存图，滚动零成本）
    try:
        rounded = _round_image(image, min(14, max(6, int(size * 0.05))))
    except Exception:
        rounded = image
    # 内存直供：token 由「路径 key + 尺寸 + 源文件版本 + 显影变体」决定，
    # 源文件被改写后 token 变化 → URL 变化 → QML 必然重载新图。
    token = model._thumb_token(path, int(size), variant, token_before)
    try:
        model._provider.register(token, rounded, (str(path), int(size), variant))
        model._token_registry.remember(token, str(path), int(size), variant)
    except Exception:
        pass
    url = "image://thumb/" + token
    return ("thumb", int(media_id), int(size), url, int(generation), token)


class MediaModel(QAbstractListModel):
    """当前文件夹的媒体列表。"""

    thumbReady = Signal(int, QImage)
    loadingChanged = Signal()
    marksChanged = Signal()
    countChanged = Signal()
    folderPathChanged = Signal()
    folderPreviewReady = Signal(str, int, int, "QVariantList")
    metaChanged = Signal()
    metadataReady = Signal(int)
    centerIndexChanged = Signal()
    #: 预热文件夹列表完成（folder, paths）
    preloaded = Signal(str, object)
    preloadFailed = Signal(str)
    #: 某个 mediaId 的缩略图 URL 变得可用（QML 侧按 mediaId 精确刷新，避免整表重绑）
    thumbUrlChanged = Signal(int)
    # 内部：线程池 → 主线程（仅本文件使用，末位分别带 file:// URL / size）
    thumbArrived = Signal(int, int, str, object, int, str)
    thumbFailed = Signal(int, int)
    #: 列表结果走 Qt 队列信号直回主线程（不经过 16ms 合批窗口）：
    #: 切目录后「列表何时出现」是感知延迟的关键路径，不能白等一帧合批。
    listResult = Signal(object, int)
    listFailed = Signal(str, int)
    #: 任务还没开跑就被判定「已经滚走」而主动放弃（不算失败，不计重试次数）
    thumbDropped = Signal(int, int)

    def __init__(self, cache: Any = None, parent: QObject | None = None) -> None:
        super().__init__(parent)
        if cache is None:
            from app.core.thumbs import ThumbCache

            cache = ThumbCache()
        self.cache = cache

        self._items: list[dict[str, Any]] = []
        # mediaId -> row，插入/清空时同步维护，供 indexOfMediaId / _row_of  O(1) 查
        self._row_of_id: dict[int, int] = {}
        self._folder = ""
        self._loading = False
        self._marks: dict[str, str] = {}  # 文件路径 -> 标记状态（跨文件夹 / 刷新保留）
        self.session = None
        self.physical = False
        self.flat = False
        self._marked_rows: dict[int, str] = {}
        self._pending_count = 0
        self._uris: dict[int, str] = {}
        self._urls: dict[int, str] = {}
        self._files: dict[int, str] = {}
        # (规范化路径, 尺寸) -> 缩略图文件 / URL。
        # 关键：缩略图按**文件路径**缓存，而不是按 mediaId。mediaId 每次重载文件夹
        # 都会变，旧版切文件夹时又把临时 PNG 全删了，于是「后退 / 前进 / 上级 /
        # 刷新」之后所有缩略图都要重新解码，期间整屏图片消失。
        self._url_by_key: dict[tuple[str, int], str] = {}
        self._file_by_key: dict[tuple[str, int], str] = {}
        self._any_url_by_path: dict[str, str] = {}
        # 路径 -> (mtime_ns, size)：内存缩略图索引的新鲜度令牌。
        # 源文件被覆盖后（即使路径不变）旧 URL 不能再被复用。
        self._thumb_tokens: dict[str, tuple[int, int]] = {}
        # mediaId 全局自增，切换文件夹不回退（标记 / 缩略图按 mediaId 存取）
        self._file_seq = 0
        self._thumb_seq = 0
        self._center_index = 0
        #: 视口内可见的行号集合（QML 滚动时按 mediaId 上报后换算）。空 = 未知。
        #: 缩略图调度按「是否在视口内 + 距视口多远」排序，
        #: 用户滚到第 200 张时不会再排在 0~199 张后面慢慢等。
        self._view_rows: list[int] = []
        self._view_lo = -1
        self._view_hi = -1
        #: 是否正在滚动（滚动中降低解码并发，把 CPU 让给界面渲染）
        self._scrolling = False
        self._scrolling_until = 0.0
        #: (mediaId, size) -> 连续失败次数（坏图不再无限重试）
        self._thumb_failures: dict[tuple[int, int], int] = {}
        self._generation = 0
        # 同一代际只允许插入一次，防止排队任务重跑导致列表重复
        self._listed_generation = -1
        # 文件夹快照缓存：folder -> {"paths": [...], "meta": {path: payload}}
        # 最近打开过的文件夹再次进入时直接同步回填，不再清空网格等异步列表。
        self._folder_cache: dict[str, dict[str, Any]] = {}
        #: 悬停预热的文件夹（正在后台列目录）
        self._preload_inflight: set[str] = set()

        self._queue: list[tuple[int, int, int, int]] = []   # (dist, index, size, gen)
        self._inflight = 0
        # 在途任务的 (mediaId, size)，用于 requestThumb 去重
        self._inflight_keys: set[tuple[int, int]] = set()
        self._lock = threading.Lock()

        # 统一优先级引擎：缩略图 / 列表 / 探测 / 预热全部走这里
        self._engine = _shared_engine()
        # 每个模型实例独立通道：引擎通道代际与 self._generation 同步
        self._channel = "media-%x" % id(self)
        # 缩略图内存直供（image://thumb/<token>）
        self._provider = ThumbImageProvider(resolver=self._resolve_thumb_from_disk)
        self._token_registry = ThumbTokenRegistry()
        # 原始（未圆角）网格缩略图内存 LRU：查看器快速切换的预览直接复用，
        # 命中时零磁盘 IO、零 SQLite 查询、零再解码。
        self._raw_thumb_lock = threading.Lock()
        self._raw_thumbs: "OrderedDict[str, QImage]" = OrderedDict()
        self._raw_thumb_bytes = 0
        try:
            _raw_mb = int(os.environ.get("PHOTO_VIEWER_RAW_THUMB_MB", "64") or 64)
        except Exception:
            _raw_mb = 64
        self._raw_thumb_budget = max(8, _raw_mb) * 1024 * 1024
        # 引擎回调 → 主线程合批缓冲（工作线程只 append，不碰 Qt 对象）
        self._result_lock = threading.Lock()
        self._result_buf: list[tuple] = []
        self._pending_tasks = 0
        self._drain_timer = QTimer(self)
        self._drain_timer.setInterval(DRAIN_INTERVAL_MS)
        self._drain_timer.timeout.connect(self._drain_results)
        # 元信息探测延迟启动（替代旧版在探测线程里 sleep 0.18s 占住工人）
        self._pending_probes: list[tuple[int, str]] = []
        self._pending_probe_generation = -1
        self._probe_timer = QTimer(self)
        self._probe_timer.setSingleShot(True)
        self._probe_timer.setInterval(int(PROBE_START_DELAY * 1000))
        self._probe_timer.timeout.connect(self._flush_pending_probes)

        # 启动即清掉上一次运行留下的临时 PNG 缩略图（旧版遗留目录）：
        # 新版缩略图全部走内存直供，不再产生 PNG；旧文件清一次即可。
        self._wipe_thumb_dir()

        self._worker = _ListWorker(self)
        # 队列连接：列表结果由引擎工人线程发出，立刻排队回主线程
        try:
            from PySide6.QtCore import Qt as _Qt
            queued = _Qt.ConnectionType.QueuedConnection
        except Exception:
            queued = None
        try:
            self.listResult.connect(self._on_listed, queued)
            self.listFailed.connect(self._on_failed, queued)
        except Exception:
            self.listResult.connect(self._on_listed)
            self.listFailed.connect(self._on_failed)

    # ------------------------------------------------------------------ 引擎接入

    @Slot(str, int, int)
    def requestFolderPreview(self, folder, count, size):
        if not folder or os.path.normcase(os.path.dirname(folder)) != os.path.normcase(self._folder):
            return
        gen = self._generation
        count = min(9, max(1, count))
        size = min(512, max(48, size))

        def preview():
            urls = []
            paths = drop_raw_duplicates(list_media(folder))
            for path in paths:
                if gen != self._generation or len(urls) == count:
                    break
                kind = kind_of(path)
                if kind == "video":
                    continue
                variant = RAW_DECODE_VARIANT if kind == "raw" else ""
                try:
                    version = self._source_token(path)
                    token = self._thumb_token(path, size, variant, version)
                    if self._provider.peek(token) is None:
                        image = self.cache.get(path, size, variant)
                        if image is None:
                            image = decode_image(path, max_edge=size)
                            if image is None or image.isNull():
                                continue
                            self.cache.put(path, size, image, variant, expect=version)
                        if self._source_token(path) != version or gen != self._generation:
                            continue
                        self._provider.register(token, image)
                        self._token_registry.remember(token, path, size, variant)
                    urls.append("image://thumb/" + token)
                except Exception:
                    continue
            return urls

        self._engine.submit(preview, lane=Priority.PREFETCH, channel=self._channel,
                            key=(self._channel, gen, folder, count, size), name="folder-preview",
                            on_done=lambda urls: gen == self._generation and
                            _emit(self.folderPreviewReady, folder, count, size, urls))

    def thumbProvider(self) -> ThumbImageProvider:  # noqa: N802
        """给 QQmlApplicationEngine.addImageProvider("thumb", ...) 用。"""
        return self._provider

    # ------------------------------------------------------------------ 原始缩略图内存 LRU

    @staticmethod
    def _raw_thumb_key(path: str) -> str:
        try:
            return os.path.normcase(os.path.abspath(str(path)))
        except Exception:
            return str(path)

    def _remember_raw_thumb(self, path: str, image: QImage) -> None:
        """记住一张未圆角的网格缩略图（供查看器快预览直取，不读盘不解码）。"""
        if not isinstance(image, QImage) or image.isNull():
            return
        key = self._raw_thumb_key(path)
        edge = int(max(image.width(), image.height()))
        nbytes = int(image.sizeInBytes())
        with self._raw_thumb_lock:
            old = self._raw_thumbs.get(key)
            if old is not None:
                try:
                    old_edge = int(max(old.width(), old.height()))
                except Exception:
                    old_edge = 0
                # 同一路径已有更大版本时不降级替换
                if old_edge >= edge:
                    self._raw_thumbs.move_to_end(key)
                    return
                self._raw_thumb_bytes -= int(old.sizeInBytes())
                self._raw_thumbs.pop(key, None)
            self._raw_thumbs[key] = image
            self._raw_thumb_bytes += nbytes
            while self._raw_thumb_bytes > self._raw_thumb_budget and len(self._raw_thumbs) > 1:
                _k, v = self._raw_thumbs.popitem(last=False)
                try:
                    self._raw_thumb_bytes -= int(v.sizeInBytes())
                except Exception:
                    pass
            if self._raw_thumb_bytes < 0:
                self._raw_thumb_bytes = 0

    def peekRawThumb(self, path: str) -> QImage | None:  # noqa: N802
        """同步取该路径已解码的网格缩略图（纯内存 LRU，微秒级，不碰磁盘）。"""
        key = self._raw_thumb_key(path)
        with self._raw_thumb_lock:
            image = self._raw_thumbs.get(key)
            if image is None:
                return None
            self._raw_thumbs.move_to_end(key)
        if isinstance(image, QImage) and not image.isNull():
            return image
        return None

    def rawThumbStats(self) -> dict:  # noqa: N802
        with self._raw_thumb_lock:
            return {"entries": len(self._raw_thumbs),
                    "bytes": self._raw_thumb_bytes,
                    "budget_bytes": self._raw_thumb_budget}

    @Slot(result="QVariantMap")
    def engineStats(self) -> dict:  # noqa: N802
        """性能诊断用：引擎 + 内存缩略图缓存实时统计。"""
        out = dict(self._engine.stats())
        out["thumb_memory"] = self._provider.stats()
        out["raw_thumb_memory"] = self.rawThumbStats()
        with self._result_lock:
            out["pending_tasks"] = int(self._pending_tasks)
            out["result_buf"] = len(self._result_buf)
        return out

    def _thumb_token(self, path: str, size: int, variant: str,
                     file_token: tuple[int, int]) -> str:
        """缩略图内容寻址 token：路径 key + 尺寸 + 源文件版本 + 显影变体。"""
        raw = "%s|%d|%d|%d|%s" % (
            self._mark_key(path), int(size), int(file_token[0]),
            int(file_token[1]), str(variant or ""),
        )
        return hashlib.sha1(raw.encode("utf-8", "replace")).hexdigest()[:24]

    def _resolve_thumb_from_disk(self, token: str) -> QImage | None:
        """内存 LRU 淘汰后的兜底：按 token 元数据回磁盘 JPEG 缓存重建圆角图。

        在 Qt 的图片加载线程里执行（绝不在 GUI 主线程），重建成功后直接
        重新登记进内存 LRU。
        """
        meta = self._token_registry.get(token)
        if meta is None:
            return None
        path, size, variant = meta
        image = None
        try:
            image = self.cache.get(path, size, variant)
        except Exception:
            image = None
        if image is None or image.isNull():
            try:
                getter = getattr(self.cache, "get_closest", None)
                if callable(getter):
                    image = getter(path, min(int(size), 720), variant)
            except Exception:
                image = None
        if image is None or image.isNull():
            return None
        try:
            rounded = _round_image(image, min(14, max(6, int(int(size) * 0.05))))
        except Exception:
            rounded = image
        try:
            self._provider.register(token, rounded, (path, int(size), variant))
        except Exception:
            pass
        return rounded

    def _ensure_drain_timer(self) -> None:
        if not self._drain_timer.isActive():
            self._drain_timer.start()

    def _complete(self, entry: tuple) -> None:
        """引擎工作线程回调：只写缓冲 + 扣在途计数，绝不碰 Qt 对象。"""
        with self._result_lock:
            self._result_buf.append(entry)
            self._pending_tasks = max(0, self._pending_tasks - 1)

    def _finish_pending(self) -> None:
        """任务已通过直连信号交付 / 作废：只扣在途计数，不写缓冲。"""
        with self._result_lock:
            self._pending_tasks = max(0, self._pending_tasks - 1)

    def _submit_task(self, fn, args: tuple, *, lane: int, order: float = 0.0,
                     key: Any = None, use_channel: bool = True,
                     on_done, on_drop, on_error, name: str = "") -> None:
        with self._result_lock:
            self._pending_tasks += 1
        self._ensure_drain_timer()
        self._engine.submit(
            fn, *args,
            lane=int(lane), order=float(order), key=key,
            channel=(self._channel if use_channel else None),
            on_done=on_done, on_drop=on_drop, on_error=on_error,
            name=name,
        )

    def _drain_results(self) -> None:
        """主线程 16ms 合批：把引擎回调塞进缓冲的结果一次性落地。"""
        with self._result_lock:
            if not self._result_buf:
                if self._pending_tasks <= 0:
                    self._drain_timer.stop()
                return
            entries = self._result_buf
            self._result_buf = []
        deadline = _time.monotonic() + 0.004
        for offset, entry in enumerate(entries):
            if offset and offset % 8 == 0 and _time.monotonic() >= deadline:
                with self._result_lock:
                    self._result_buf[0:0] = entries[offset:]
                break
            try:
                kind = entry[0]
                if kind == "thumb":
                    self._on_thumb_arrived(*entry[1:])
                elif kind == "thumb_fail":
                    self._on_thumb_failed(*entry[1:])
                elif kind == "thumb_drop":
                    self._on_thumb_dropped(*entry[1:])
                elif kind == "meta":
                    self._on_meta(*entry[1:])
                elif kind == "listed":
                    self._on_listed(*entry[1:])
                elif kind == "failed":
                    self._on_failed(*entry[1:])
                elif kind == "preloaded":
                    self._on_preloaded(*entry[1:])
                elif kind == "preload_failed":
                    self._on_preload_failed(*entry[1:])
            except Exception:
                import sys
                import traceback
                print("[media_model] 合批结果处理异常:", file=sys.stderr)
                traceback.print_exc()
                continue
        with self._result_lock:
            more = bool(self._result_buf) or self._pending_tasks > 0
        if not more and self._drain_timer.isActive():
            self._drain_timer.stop()

    def _flush_pending_probes(self) -> None:
        """PROBE_START_DELAY 到点：把攒下的探测任务提交到 P3 泳道。"""
        entries = self._pending_probes
        gen = int(self._pending_probe_generation)
        self._pending_probes = []
        if not entries or gen != self._generation:
            return
        self._submit_probes_now(gen, entries)

    def _submit_probes(self, generation: int,
                       entries: list[tuple[int, str]]) -> None:
        """安排一批探测任务：先等 PROBE_START_DELAY，再提交到 P3 泳道。

        延迟用主线程单次定时器实现，不再像旧版那样让一个探测线程
        ``cancel.wait(0.18)`` 干睡占住工人。
        """
        if not entries:
            return
        self._pending_probes = list(entries)
        self._pending_probe_generation = int(generation)
        # 延迟从「切进文件夹那一刻」开始算，而不是从合批落地后开始算，
        # 不让 16ms 合批窗口把探测启动往后推。
        remain = PROBE_START_DELAY - (_time.monotonic() - float(getattr(self, "_folder_set_at", 0.0) or 0.0))
        self._probe_timer.start(max(0, int(remain * 1000)))

    def _submit_probes_now(self, generation: int,
                           entries: list[tuple[int, str]]) -> None:
        cancel = self._worker._cancel
        for row_index, path in entries:
            def _ok(payload, row_index=row_index, gen=generation):
                if payload is None:
                    self._complete(("meta_none",))
                else:
                    self._complete(("meta", int(row_index), payload, int(gen)))
            self._submit_task(
                _probe_job, (str(path), cancel),
                lane=Priority.BACKGROUND, order=float(row_index),
                on_done=_ok,
                on_drop=lambda: self._complete(("meta_none",)),
                on_error=lambda exc: self._complete(("meta_none",)),
                name="probe",
            )

    # ------------------------------------------------------------------ 角色

    def roleNames(self) -> dict[int, QByteArray]:  # noqa: N802
        base = int(Qt.ItemDataRole.UserRole)
        return {
            base + 1 + i: QByteArray(name.encode("utf-8"))
            for i, name in enumerate(_ROLE_NAMES)
        }

    def rowCount(self, parent: QModelIndex = QModelIndex()) -> int:  # noqa: N802
        if parent.isValid():
            return 0
        return len(self._items)

    def data(self, index: QModelIndex, role: int = int(Qt.ItemDataRole.DisplayRole)):
        if not index.isValid() or not (0 <= index.row() < len(self._items)):
            return None
        item = self._items[index.row()]
        base = int(Qt.ItemDataRole.UserRole)
        r = role - base - 1
        if r < 0 or r >= len(_ROLE_NAMES):
            return None
        if r == 0:
            return int(item["mediaId"])
        if r == 1:
            return item["path"]
        if r == 2:
            return item["name"]
        if r == 3:
            return item["kind"]
        if r == 4:
            return int(item["size"])
        if r == 5:
            return int(item["width"])
        if r == 6:
            return int(item["height"])
        if r == 7:
            return float(item["duration"])
        if r == 8:
            return item["camera"]
        if r == 9:
            return float(item["shotTime"])
        if r == 10:
            return bool(item["thumbReady"])
        if r == 11:
            return self._mark_of(item)
        if r == 12:
            return float(item.get("mtime", 0.0))
        return None

    # ------------------------------------------------------------------ 属性

    def _get_count(self) -> int:
        return len(self._items)

    @staticmethod
    def _mark_key(path: str) -> str:
        """标记按文件路径归一存储，跨文件夹 / 刷新 / 重开目录都稳定。

        必须走 realpath：junction / 符号链接 / 8.3 短名指向同一个文件时，
        纯 abspath 会算出不同 key，导致标记、缩略图缓存、展开节点、撤销查找
        互相失配（同一个文件在两处看起来是两张图）。

        性能：realpath 是系统调用，滚动时每格每次请求都要算一遍，
        几百格就是几百次。这里按原路径缓存结果（同一文件整个会话只算一次），
        命中直接返回，单次开销从 ~20µs 降到 ~0.2µs。
        """
        raw = str(path or "")
        cached = _PATH_KEY_CACHE.get(raw)
        if cached is not None:
            return cached
        try:
            key = os.path.normcase(os.path.realpath(os.path.abspath(raw)))
        except Exception:
            key = raw
        if len(_PATH_KEY_CACHE) >= _PATH_KEY_LIMIT:
            _PATH_KEY_CACHE.clear()
        _PATH_KEY_CACHE[raw] = key
        return key

    def _mark_of(self, item: dict) -> str:
        """取一行的标记状态（'' / favorite / delete）。

        realpath 是文件系统调用，几百行每次都算会让「打开大文件夹」明显卡顿。
        所以：没有任何标记时直接短路；有标记时把算出来的 key 缓存在行里，
        同一个文件整个会话只算一次。
        """
        return item.get("_state", "")

    def _get_marked_count(self) -> int:
        # 核对清单 / ProcessBridge 只处理当前目录的媒体；徽标必须与清单口径
        # 一致，否则会出现「徽标有 N 项、清单却是空的」。
        return len(self._marked_rows) - self._pending_count

    pendingCount = Property(int, lambda self: self._pending_count, notify=marksChanged)

    def markedRows(self):
        return sorted(self._marked_rows)

    def _get_folder_path(self) -> str:
        return self._folder

    def _get_center_index(self) -> int:
        return self._center_index

    def _get_loading(self) -> bool:
        return bool(self._loading)

    def _set_loading(self, value: bool) -> None:
        v = bool(value)
        if v == self._loading:
            return
        self._loading = v
        self.loadingChanged.emit()

    count = Property(int, _get_count, notify=countChanged)
    markedCount = Property(int, _get_marked_count, notify=marksChanged)
    folderPath = Property(str, _get_folder_path, notify=folderPathChanged)
    loading = Property(bool, _get_loading, notify=loadingChanged)
    centerIndex = Property(int, _get_center_index, notify=centerIndexChanged)

    # ------------------------------------------------------------------ 槽

    @Slot(str)
    @Slot(str)
    def preloadFolder(self, folder: str) -> None:  # noqa: N802
        """预热某个文件夹的列表快照（鼠标悬停子文件夹时调用，不切换当前列表）。"""
        target = str(folder or "").strip()
        if not target or target == self._folder:
            return
        if target in self._folder_cache or target in self._preload_inflight:
            return
        if len(self._folder_cache) >= FOLDER_CACHE_LIMIT:
            return
        self._preload_inflight.add(target)

        def _ok(paths, target=target):
            data = [str(p) for p in paths] if isinstance(paths, (list, tuple)) else []
            self._complete(("preloaded", target, data))

        def _fail(target=target):
            self._complete(("preload_failed", target))

        # 悬停预热走 P2 泳道（挂起时让路给视口缩略图），按目标路径去重
        self._submit_task(
            list_media if self.physical else _preload_job, (target,),
            lane=Priority.PREFETCH, order=0.0,
            use_channel=False,
            on_done=_ok, on_drop=_fail, on_error=lambda exc: _fail(),
            name="preload",
        )

    @Slot(str, object)
    def _on_preloaded(self, folder: str, paths: object) -> None:
        target = str(folder or "")
        self._preload_inflight.discard(target)
        if not target or target in self._folder_cache:
            return
        items = [str(p) for p in paths] if isinstance(paths, (list, tuple)) else []
        entry = self._cache_store_entry(target)
        entry["paths"] = items
        entry["meta"] = {}

    @Slot(str)
    def _on_preload_failed(self, folder: str) -> None:
        self._preload_inflight.discard(str(folder or ""))

    def _cache_store_entry(self, folder: str) -> dict[str, Any]:
        """取/建文件夹缓存项，并把最近使用的放到末尾（LRU）。"""
        entry = self._folder_cache.pop(folder, None)
        if entry is None:
            entry = {"paths": [], "meta": {}}
        self._folder_cache[folder] = entry
        while len(self._folder_cache) > FOLDER_CACHE_LIMIT:
            oldest = next(iter(self._folder_cache))
            if oldest == folder:
                break
            self._folder_cache.pop(oldest, None)
        return entry

    def _apply_items(self, folder: str, paths: list[str],
                     meta_map: dict[str, dict] | None = None) -> None:
        """原子替换整表：一次 beginResetModel / endResetModel。"""
        meta_map = meta_map or {}
        self.beginResetModel()
        self._items = []
        self._marked_rows.clear()
        self._pending_count = 0
        self._row_of_id = {}
        self._urls = {}
        self._uris = {}
        self._files = {}
        for path in paths:
            media_id = self._next_media_id()
            item = _blank_item(media_id, path)
            stamp = self._folder_cache.get(folder, {}).get("stamps", {}).get(path)
            if stamp:
                item.update(_stamp=stamp, size=stamp[0], mtime=stamp[1] / 1e9)
            meta = meta_map.get(str(path))
            if isinstance(meta, dict) and meta:
                keep_id = item["mediaId"]
                item.update(meta)
                item["mediaId"] = keep_id
                item["path"] = str(path)
                item["_probed"] = True
                item["thumbReady"] = False
                item["thumbSize"] = 0
            if self.session is not None:
                state = self.session.restore(path, stamp) if self.session.marks else ""
            else:
                state = self._marks.get(self._mark_key(path), "") if self._marks else ""
            if state:
                item["_state"] = state
                self._marked_rows[len(self._items)] = state
                self._pending_count += int(state == "pending")
            self._items.append(item)
            self._row_of_id[media_id] = len(self._items) - 1
        self.endResetModel()

    @Slot(str)
    def setFolder(self, dirPath: str) -> None:  # noqa: N802
        folder = str(dirPath or "").strip()
        self._folder_set_at = _time.monotonic()
        self._worker.cancel()
        # 临时缩略图 PNG 在会话内一律不删（见 _prune_thumbs 的说明）。
        # setFolder("") 只清「当前列表」相关状态，按路径的缩略图索引保留：
        # 处理完成后 refreshAfterProcess 会先清空再重载同一文件夹，
        # 索引留着才能瞬间复用已有缩略图，而不是整屏重新解码。
        with self._lock:
            self._generation += 1
            generation = self._generation
            self._queue.clear()
            # 换了文件夹，行号全部重排：视口集合先作废，等 QML 下一次上报。
            self._view_rows = []
            self._view_lo = -1
            self._view_hi = -1
            self._center_index = 0
            self._thumb_failures.clear()
            # _inflight 是物理在途任务数，旧代任务仍在跑时不能清零，
            # 否则旧任务回包会扣减新代的计数，导致并发超额 / 调度错乱。
            self._inflight_keys.clear()
        # 引擎通道代际同步 +1：旧代的排队缩略图 / 探测任务出队即丢弃，
        # 不再白跑一次解码（旧版只能等它们跑完再丢弃结果）。
        try:
            self._engine.bump_generation(self._channel)
        except Exception:
            pass
        # 还没到点的探测批次属于旧代际：直接作废
        self._pending_probes = []
        self._pending_probe_generation = -1
        try:
            self._probe_timer.stop()
        except Exception:
            pass
        self._listed_generation = -1

        if not folder:
            # 关闭 / 处理完成后的清空重载：把这个文件夹的快照缓存也清掉，
            # 让紧随其后的 openFolder 拿到磁盘上的最新内容，而不是旧缓存。
            if self._folder:
                self._folder_cache.pop(self._folder, None)
            with self._lock:
                self._files.clear()
            self._items.clear()
            self._marked_rows.clear()
            self._pending_count = 0
            self._row_of_id.clear()
            self._uris.clear()
            self._urls.clear()
            self.beginResetModel()
            self.endResetModel()
            self.marksChanged.emit()
            self.countChanged.emit()
            if self._folder != folder:
                self._folder = folder
                self.folderPathChanged.emit()
            self._set_loading(False)
            return

        # 命中文件夹快照缓存：同步回填路径 + 已 probe 的元信息，秒开不闪空；
        # 随后仍在后台重新列一次目录（检测文件增删），内容没变就什么都不动。
        cached = None if self.physical else self._folder_cache.get(folder)
        if cached and cached.get("paths"):
            self._cache_store_entry(folder)
            self._folder = folder
            self._apply_items(folder, list(cached["paths"]), cached.get("meta"))
            self.marksChanged.emit()
            self.countChanged.emit()
            self.folderPathChanged.emit()
            self._set_loading(False)
            self._worker.configure(folder, generation)
            # 后台静默刷新目录（只校验路径增删；未缓存的行才补 probe）
            self._start_list(folder, generation, self._worker._cancel)
            return

        # 未命中缓存：保留旧画面直到新列表就绪（避免先闪成空白再刷出来），
        # 同时标记 loading 让 QML 可以显示轻量加载提示。
        self._folder = folder
        self._set_loading(True)
        self.folderPathChanged.emit()
        self._worker.configure(folder, generation)
        # 抓住本次任务的 Event：configure 刚新建了它，之后 worker.cancel()
        # 才会作用在「下一个」任务上，不会误清本次的取消标志。
        self._start_list(folder, generation, self._worker._cancel)

    def _start_list(self, folder: str, generation: int,
                    cancel: threading.Event) -> None:
        """把当前目录列举提交到 P0 泳道（切目录关键路径）。"""
        def _ok(result, gen=int(generation)):
            self._finish_pending()
            if not result:
                return
            kind = result[0]
            if kind == "listed":
                self.listResult.emit(result[1], gen)
            elif kind == "failed":
                self.listFailed.emit(result[1], gen)

        self._submit_task(
            _list_job, (folder, cancel, self.physical, self.flat),
            lane=Priority.CURRENT, order=-1.0,
            on_done=_ok,
            on_drop=self._finish_pending,
            on_error=lambda exc, gen=int(generation): (
                self._finish_pending(), self.listFailed.emit(str(exc), gen)),
            name="list",
        )

    def _row_snapshot(self, item: dict) -> dict:
        """把一行内部数据摊成 QML 用的字典（不再逐角色绕 data()）。"""
        return {
            "mediaId": int(item["mediaId"]),
            "path": item["path"],
            "name": item["name"],
            "kind": item["kind"],
            "size": int(item["size"]),
            "width": int(item["width"]),
            "height": int(item["height"]),
            "duration": float(item["duration"]),
            "camera": item["camera"],
            "shotTime": float(item["shotTime"]),
            "thumbReady": bool(item["thumbReady"]),
            "markState": self._mark_of(item),
            "mtime": float(item.get("mtime", 0.0)),
        }

    @Slot(int, result="QVariantMap")
    def get(self, index: int) -> dict:  # noqa: A003
        """单行快照。

        以前是逐角色 ``self.data(self.index(idx, 0), role)``：每取一个字段
        都要造一个 QModelIndex，一行要造 13 个，实测 0.35ms/行。直接读字典
        可以降到 0.02ms 量级；QML 里成百上千行循环取数据时，这点差别就是
        上百毫秒的卡顿。
        """
        idx = int(index)
        if not (0 <= idx < len(self._items)):
            return {}
        return self._row_snapshot(self._items[idx])

    @Slot(result=str)
    def snapshotJson(self) -> str:  # noqa: N802
        """整表快照，序列化成 JSON 字符串交给 QML。

        为什么绕一道 JSON：QML 侧直接拿到 400 个「跨语言包装过」的对象再拼成
        数组，赋给 ``property var`` 时要逐条转成 QVariantMap，实测 400 张要
        600ms 以上；而 ``JSON.parse`` 出来的才是纯 JS 对象，同样 400 张赋值
        只要 10ms。照片墙每次刷新都要走这条路，差别就是「打开文件夹卡不卡」。
        """
        rows = []
        for it in self._items:
            rows.append({
                "mediaId": int(it["mediaId"]),
                "path": it["path"],
                "name": it["name"],
                "kind": it["kind"],
                "size": int(it["size"]),
                "width": int(it["width"]),
                "height": int(it["height"]),
                "duration": float(it["duration"]),
                "camera": it["camera"],
                "shotTime": float(it["shotTime"]),
                "markState": self._mark_of(it),
            })
        try:
            return json.dumps(rows, ensure_ascii=False, separators=(",", ":"))
        except Exception:
            return "[]"

    @Slot(int, result="QVariantMap")
    def infoOfId(self, mediaId: int) -> dict:
        """mediaId -> 整行快照（找不到返回空字典）。

        给照片墙的格子取「最新元信息」用：以前一格要查四次（分辨率、大小
        各查一遍，每遍还要先 indexOfMediaId 再 get），现在一次拿全。
        """
        row = self._row_of_id.get(int(mediaId))
        if row is None or not (0 <= row < len(self._items)):
            return {}
        return self._row_snapshot(self._items[row])

    @Slot(int, result=int)
    def indexOfMediaId(self, mediaId: int) -> int:  # noqa: N802
        """mediaId -> 行号；找不到返回 -1（QML 侧据此回退）。"""
        return self._row_of_id.get(int(mediaId), -1)

    @Slot(int, result=str)
    def pathOfMediaId(self, mediaId: int) -> str:  # noqa: N802
        """mediaId -> 文件绝对路径；找不到返回空串。

        为什么需要它：mediaId 是「每次载入文件夹时重新编号」的，
        界面点一张图时拿到的是**旧一轮列表**的 id，进入查看器会重新载入目录，
        id 全部换了号，再按 id 查就查不到、只能回退到第一张。
        文件路径跨重载不变，所以定位一律以路径为准。
        """
        row = self._row_of_id.get(int(mediaId))
        if row is None or not (0 <= row < len(self._items)):
            return ""
        return str(self._items[row].get("path") or "")

    @Slot(str, result=int)
    def indexOfPath(self, path: str) -> int:  # noqa: N802
        """按文件路径查找行号（拖入单个媒体文件直接定位用）；找不到返回 -1。"""
        target = self._mark_key(str(path or ""))
        if not target:
            return -1
        for i, item in enumerate(self._items):
            p = str(item.get("path") or "")
            if p and self._mark_key(p) == target:
                return i
        return -1

    @Slot(int)
    def setCenterIndex(self, index: int) -> None:  # noqa: N802
        """QML 传入视口中心所在的行号，用于缩略图优先级排序。"""
        new = int(index)
        if new == self._center_index:
            return
        self._center_index = new
        self.centerIndexChanged.emit()

    @Slot(int, int)
    def setViewport(self, first: int, last: int) -> None:  # noqa: N802
        """QML 上报当前可见的**行号**区间（含两端），内部换算成 mediaId 再处理。

        注意：QML 里的行号是「排序 / 搜索之后」的序号，和模型行号不是一回事，
        所以这里必须用 QML 传来的 mediaId 版本（setViewportIds）。保留本方法只为
        兼容旧调用：按区间把能对上的行号当作可见行。
        """
        lo = max(0, int(first))
        hi = max(lo, int(last))
        if hi - lo > 4000:
            hi = lo + 4000
        rows = [i for i in range(lo, hi + 1) if 0 <= i < len(self._items)]
        self._apply_view_rows(rows)

    @Slot("QVariantList")
    def setViewportIds(self, ids: object) -> None:  # noqa: N802
        """QML 上报当前可见格子对应的 mediaId 列表（推荐入口）。

        mediaId 一进入模型就固定了，不受排序、搜索、AI 过滤影响，
        用它算「哪些格子真的在屏幕上」才不会错位。
        """
        rows: list[int] = []
        items = ids if isinstance(ids, (list, tuple)) else []
        get = self._row_of_id.get
        for raw in items:
            try:
                row = get(int(raw))
            except Exception:
                continue
            if row is not None:
                rows.append(int(row))
        self._apply_view_rows(rows)

    def _apply_view_rows(self, rows: list[int]) -> None:
        rows = sorted(set(int(r) for r in rows if 0 <= int(r) < len(self._items)))
        if not rows:
            return
        if rows == self._view_rows:
            return
        self._view_rows = rows
        self._view_lo = rows[0]
        self._view_hi = rows[-1]
        self._center_index = rows[len(rows) // 2]
        pruned = 0
        with self._lock:
            if self._queue:
                keep = []
                for entry in self._queue:
                    if self._wants_thumb(entry[1]):
                        keep.append(entry)
                    else:
                        pruned += 1
                if pruned:
                    self._queue = keep
                # 按新视口重算排队距离
                self._queue = [(self._row_distance(idx), idx, size, gen)
                               for (_d, idx, size, gen) in self._queue]
        self._schedule()
        # 兜底补队：视口上报可能比委托创建晚一步，导致某次请求被当成
        # 「已经滚走」丢掉。这里把「在视口内但仍然没图」的格子重新排队，
        # 保证滑回来一定有图，不会留白。
        self._requeue_visible()

    def _requeue_visible(self) -> None:
        """把「在视口内但还缺缩略图」的格子重新排进队列（兜底，防留白）。"""
        rows = self._view_rows
        if not rows:
            return
        total = len(self._items)
        added = 0
        with self._lock:
            queued = {(e[1], e[2]) for e in self._queue}
            inflight = set(self._inflight_keys)
            generation = self._generation
            for idx in rows:
                if not (0 <= idx < total):
                    continue
                item = self._items[idx]
                want = int(item.get("askedSize", 0) or 0)
                if want <= 0:
                    continue
                if item.get("thumbReady") and int(item.get("thumbSize", 0)) == want:
                    continue
                mid = int(item["mediaId"])
                if (mid, want) in inflight or (idx, want) in queued:
                    continue
                # 连续失败两次的（坏图 / 不支持的格式）不要再自动补队
                if int(self._thumb_failures.get((mid, want), 0)) >= 2:
                    continue
                self._queue.append((0, idx, want, generation))
                queued.add((idx, want))
                added += 1
        if added:
            self._schedule()

    @Slot(bool)
    def setScrolling(self, value: bool) -> None:  # noqa: N802
        """QML 拖动 / 惯性滚动期间把缩略图解码压到 2 路。

        滚动时真正吃帧的是 UI 线程和 GPU，8 个解码线程把 4 核 CPU 占满之后，
        滚动就会掉帧、拖影。滚动中只留 2 路解码（够维持「边滚边出图」），
        一停下立刻恢复满并发把这一屏补齐 —— 手感和出图速度都照顾到。
        """
        value = bool(value)
        # 保险丝：万一某次「滚动开始」没有配对的「滚动结束」（例如滚动中切
        # 视图模式），5 秒后自动恢复满并发，不会永久卡在 2 路解码。
        self._scrolling = value
        self._scrolling_until = (_time.monotonic() + 5.0) if value else 0.0
        # 引擎泳道闸门：滚动中把 P1 缩略图限到 2 路、挂起 P2 预热；
        # 一停下立刻恢复满并发。
        try:
            if value:
                self._engine.set_lane_limit(Priority.VIEWPORT, SCROLL_CONCURRENT)
                self._engine.set_lane_paused(Priority.PREFETCH, True)
            else:
                self._engine.set_lane_limit(Priority.VIEWPORT, None)
                self._engine.set_lane_paused(Priority.PREFETCH, False)
        except Exception:
            pass
        if not value:
            self._schedule()

    def _is_scrolling(self) -> bool:
        return self._scrolling and _time.monotonic() < self._scrolling_until

    def _row_distance(self, index: int) -> int:
        """某行到「当前可见行集合」的最近距离（行数）。"""
        rows = self._view_rows
        if not rows:
            return 0
        pos = _bisect_left(rows, index)
        best = 10 ** 9
        for j in (pos - 1, pos):
            if 0 <= j < len(rows):
                d = abs(rows[j] - index)
                if d < best:
                    best = d
        return best if best < 10 ** 9 else 10 ** 6

    def _wants_thumb(self, index: int) -> bool:
        """该行是否还值得解码（在视口内，或距视口不超过 THUMB_VIEW_MARGIN 行）。"""
        if index < 0 or not self._view_rows:
            return True
        return self._row_distance(index) <= THUMB_VIEW_MARGIN

    @Slot(int, int)
    def requestThumb(self, index: int, size: int) -> None:  # noqa: N802
        idx = int(index)
        if not (0 <= idx < len(self._items)):
            return
        item = self._items[idx]
        media_id = int(item["mediaId"])
        want = max(32, int(size))
        if item.get("thumbReady") and int(item.get("thumbSize", 0)) == want:
            return
        # 命中「路径 + 尺寸」缓存：直接复用磁盘上已有的缩略图，不重新解码，
        # 也不排队 —— 重载同一个文件夹时缩略图是瞬间出现的。
        path_key = self._mark_key(str(item.get("path", "")))
        with self._lock:
            cached_token = self._file_by_key.get((path_key, want), "")
            cached_url = self._url_by_key.get((path_key, want), "")
        fresh = bool(self._thumb_tokens.get(path_key)
                     and self._thumb_tokens.get(path_key)
                     == self._source_token(str(item.get("path", ""))))
        if not fresh and (cached_url or cached_token):
            # 源文件已被覆盖 / 修改：把该路径的旧内存索引摘掉，重新解码。
            with self._lock:
                for k in [k for k in self._file_by_key if k[0] == path_key]:
                    self._file_by_key.pop(k, None)
                    self._url_by_key.pop(k, None)
                self._any_url_by_path.pop(path_key, None)
                self._thumb_tokens.pop(path_key, None)
            cached_token = ""
            cached_url = ""
        if cached_url and cached_token and fresh:
            # 内存 / 磁盘缓存里已有：直接复用 URL（image://thumb/<token>），
            # 若内存 LRU 已淘汰，Qt 加载线程会由提供器回磁盘 JPEG 兜底重建。
            item["thumbReady"] = True
            item["thumbSize"] = want
            self._urls[media_id] = cached_url
            self._files[media_id] = cached_token
            self._notify_row(idx)
            self.thumbUrlChanged.emit(media_id)
            return
        with self._lock:
            for entry in self._queue:
                if entry[1] == idx and entry[2] == want:
                    item["askedSize"] = want
                    return
            # 已在解码的去重，避免同一张图被重复投进线程池
            if (media_id, want) in self._inflight_keys:
                item["askedSize"] = want
                return
            item["askedSize"] = want
            generation = self._generation
            dist = abs(idx - self._center_index)
            self._queue.append((dist, idx, want, generation))
        self._schedule()

    @Slot(int, int)
    def requestThumbById(self, mediaId: int, size: int) -> None:  # noqa: N802
        """按 mediaId 请求缩略图。

        QML 侧**必须**用这个而不是 requestThumb(index)：网格里的 index 是
        「排序 / 搜索之后的序号」，和媒体模型的行号不是一回事。旧版用 index
        请求，排序或搜索后请求到的是别的文件，于是大量图片永远拿不到缩略图
        （表现为图片随机消失）。
        """
        row = self._row_of_id.get(int(mediaId))
        if row is None:
            return
        self.requestThumb(row, size)

    @Slot(int, result=str)
    def thumbDataUri(self, mediaId: int) -> str:  # noqa: N802
        """PNG data URI（兼容旧调用方；新版 QML 直接走 image://thumb/）。

        只从内存直供缓存里取（拿不到就回磁盘缓存重建一次），不落 PNG 盘。
        """
        mid = int(mediaId)
        uri = self._uris.get(mid, "")
        if uri:
            return uri
        token = self._token_of_media(mid)
        if not token:
            return ""
        image = self._provider.peek(token)
        if image is None:
            try:
                image = self._resolve_thumb_from_disk(token)
            except Exception:
                image = None
        if not isinstance(image, QImage) or image.isNull():
            return ""
        try:
            import base64

            ba = QByteArray()
            buf = QBuffer(ba)
            buf.open(QBuffer.OpenModeFlag.WriteOnly)
            image.save(buf, "PNG")
            buf.close()
            uri = "data:image/png;base64," + base64.b64encode(bytes(ba)).decode("ascii")
            self._uris[mid] = uri
            return uri
        except Exception:
            return ""

    def _token_of_media(self, media_id: int) -> str:
        """mediaId -> 缩略图内存 token（优先 _files，其次按路径+尺寸索引）。"""
        mid = int(media_id)
        token = str(self._files.get(mid, "") or "")
        if token:
            return token
        row = self._row_of_id.get(mid)
        if row is None or not (0 <= row < len(self._items)):
            return ""
        item = self._items[row]
        key = (self._mark_key(str(item.get("path", ""))),
               int(item.get("thumbSize", 0) or 0))
        with self._lock:
            token = str(self._file_by_key.get(key, "") or "")
        return token

    @Slot(int, int, result=str)
    def thumbUrlById(self, mediaId: int, size: int) -> str:  # noqa: N802
        """一次跨语言调用完成「要图 + 拿当前 URL」。

        语义：已有对应尺寸的 URL 就直接返回；没有就顺带按尺寸发起请求并
        返回当前 URL（通常为空串，等 thumbUrlChanged 通知后再取）。
        把旧版「requestThumbById + thumbUrl + thumbDataUri」三次逐格调用
        压成一次，一屏 40 格就少 ~80 次跨语言往返。
        """
        mid = int(mediaId)
        row = self._row_of_id.get(mid)
        if row is None:
            return ""
        item = self._items[row]
        want = max(32, int(size))
        if item.get("thumbReady") and int(item.get("thumbSize", 0)) == want:
            url = self.thumbUrl(mid)
            if url:
                return url
        self.requestThumb(row, want)
        return self.thumbUrl(mid)

    @Slot(int, result=str)
    def thumbUrl(self, mediaId: int) -> str:  # noqa: N802
        """缩略图的 ``image://thumb/<token>`` URL（QML Image 用它当 source）。"""
        mid = int(mediaId)
        url = self._urls.get(mid, "")
        if url:
            return url
        # mediaId 换了（重载 / 换文件夹）但文件没变：按路径把旧缩略图找回来，
        # 这样列表重建时图片不会先空白一下。
        row = self._row_of_id.get(mid)
        if row is None:
            return ""
        item = self._items[row]
        path_key = self._mark_key(str(item.get("path", "")))
        size = int(item.get("thumbSize", 0) or 0)
        with self._lock:
            if size:
                url = self._url_by_key.get((path_key, size), "")
                token = self._file_by_key.get((path_key, size), "")
                if url and self._thumb_tokens.get(path_key) == self._source_token(
                        str(item.get("path", ""))):
                    self._urls[mid] = url
                    if token:
                        self._files[mid] = token
                    return url
            url = self._any_url_by_path.get(path_key, "")
        if url and self._thumb_tokens.get(path_key) == self._source_token(
                str(item.get("path", ""))):
            self._urls[mid] = url
            return url
        return ""

    @Slot(int, result="QImage")
    def thumbImage(self, mediaId: int) -> QImage:  # noqa: N802
        mid = int(mediaId)
        token = self._token_of_media(mid)
        if token:
            image = self._provider.peek(token)
            if isinstance(image, QImage) and not image.isNull():
                return image
            try:
                rebuilt = self._resolve_thumb_from_disk(token)
                if isinstance(rebuilt, QImage) and not rebuilt.isNull():
                    return rebuilt
            except Exception:
                pass
        return QImage()

    # ------------------------------------------------------------------ 标记

    @Slot(int, str)
    def setMark(self, index: int, markState: str) -> None:  # noqa: N802
        self.setMarks([index], markState)

    @Slot("QVariantList", str)
    def setMarks(self, indices, markState):
        self.apply_states((int(i), str(markState or "")) for i in indices)

    def apply_states(self, updates):
        """一次操作可恢复不同的旧标记，整批只通知一次。"""
        changed = [row for row, state in updates if self._set_mark(row, state)]
        if not changed:
            return
        self.marksChanged.emit()
        for idx in changed:
            self._notify_row(idx)

    def _set_mark(self, idx, state):
        if self._loading or not 0 <= idx < len(self._items):
            return False
        item = self._items[idx]
        old = item.get("_state", "")
        if old == state:
            return False
        self._pending_count += int(state == "pending") - int(old == "pending")
        item["_state"] = state
        if state:
            self._marked_rows[idx] = state
        else:
            self._marked_rows.pop(idx, None)
        if self.session is not None:
            self.session.record(item["path"], state, item.get("_stamp"))
        else:
            key = self._mark_key(item["path"])
            if state:
                self._marks[key] = state
            else:
                self._marks.pop(key, None)
        return True

    @Slot(int, result=str)
    def markOf(self, index: int) -> str:  # noqa: N802
        idx = int(index)
        return self._marked_rows.get(idx, "")

    @Slot(result="QVariantMap")
    def markMap(self) -> dict:
        """当前列表「路径 -> 标记状态」映射（只含已标记项）。

        QML 网格 / 列表的每个委托据此直接查 JS 字典，不再逐格跨语言调
        ``markOf``；标记变化时由 marksChanged 触发重新取一次（稀疏、很小）。
        """
        return {self._items[i]["path"]: state for i, state in self._marked_rows.items()}

    @Slot()
    def clearMarks(self) -> None:
        # 只清当前目录。其他目录的选片记录仍要在下次进入时恢复。
        self.setMarks(list(self._marked_rows), "")

    @Slot(result="QVariantList")
    def markedList(self) -> list:
        out: list[dict] = []
        for row in self.markedRows():
            item = self._items[row]
            entry: dict = {}
            entry["mediaId"] = int(item["mediaId"])
            entry["path"] = item["path"]
            entry["name"] = item["name"]
            entry["kind"] = item["kind"]
            entry["markState"] = self._marked_rows[row]
            out.append(entry)
        return out

    # ------------------------------------------------------------------ 内部

    @staticmethod
    def _qml_dir() -> Path:
        return Path.home() / ".photo_viewer" / "thumbs" / "qml"

    def _wipe_thumb_dir(self) -> None:
        """清空临时缩略图目录（只在启动时调用一次）。"""
        try:
            folder = self._qml_dir()
            if not folder.is_dir():
                return
            for png in folder.glob("*.png"):
                try:
                    png.unlink(missing_ok=True)
                except Exception:
                    pass
        except Exception:
            pass


    def _notify_row(self, row: int) -> None:
        if not (0 <= row < len(self._items)):
            return
        base = int(Qt.ItemDataRole.UserRole)
        # thumbReady(第 11 个角色) + markState(第 12 个角色)
        self.dataChanged.emit(
            self.index(row, 0),
            self.index(row, 0),
            [base + 11, base + 12],
        )

    def _schedule(self) -> None:
        while True:
            with self._lock:
                # 滚动中只跑 2 路：剩下的算力留给界面渲染
                limit = SCROLL_CONCURRENT if self._is_scrolling() else MAX_CONCURRENT
                if self._inflight >= limit or not self._queue:
                    return
                # 排序键：视口内的先解（0），视口外的后解（1）；同一档再按
                # 离视口最近可见行的距离。这样「滚到哪里，哪里先出图」。
                visible = set(self._view_rows)
                if visible:
                    self._queue.sort(key=lambda e: (
                        0 if e[1] in visible else 1,
                        self._row_distance(e[1]), e[1]))
                else:
                    self._queue.sort(key=lambda e: (e[0], e[1]))
                _dist, idx, size, generation = self._queue.pop(0)
                if generation != self._generation or not (0 <= idx < len(self._items)):
                    continue
                if not self._wants_thumb(idx):
                    # 已经滚走的请求：不解码、不占并发，直接丢弃
                    continue
                item = self._items[idx]
                media_id = int(item["mediaId"])
                path = str(item["path"])
                self._inflight += 1
                self._inflight_keys.add((media_id, size))
            # 提交到引擎 P1 泳道（视口缩略图）；order = 离视口距离，
            # 同一批任务里越靠近当前屏幕越先跑。
            try:
                dist = float(self._row_distance(idx))
            except Exception:
                dist = 0.0

            def _ok(result, mid=media_id, sz=size):
                if result is None:
                    self._complete(("thumb_drop", mid, sz))
                else:
                    self._complete(result)

            def _drop(mid=media_id, sz=size):
                self._complete(("thumb_drop", mid, sz))

            def _err(exc, mid=media_id, sz=size):
                self._complete(("thumb_fail", mid, sz))

            self._submit_task(
                _thumb_job,
                (self, self._engine, media_id, path, size, generation, idx),
                lane=Priority.VIEWPORT, order=dist,
                on_done=_ok, on_drop=_drop, on_error=_err,
                name="thumb",
            )

    @Slot(object, int)
    def _on_listed(self, paths: object, generation: int = 0) -> None:
        # 过期任务（用户已切到别的文件夹）直接丢弃，避免旧列表混入新列表
        if int(generation) != int(self._generation):
            return
        # 同一代际只允许插入一次：快速切换时排队的任务可能重跑同一代际
        if self._listed_generation == int(generation):
            return
        self._listed_generation = int(generation)
        stamps = paths if isinstance(paths, dict) else {}
        items = [str(p) for p in (paths if isinstance(paths, (list, tuple, dict)) else [])]
        # 更新文件夹快照缓存（路径列表 + 保留仍在列表里的元信息）
        folder = self._folder
        entry = self._cache_store_entry(folder) if folder else None
        if entry is not None:
            if self.physical:
                previous = entry.get("stamps", {})
                entry["meta"] = {p: m for p, m in entry["meta"].items()
                                 if p in stamps and previous.get(p) == stamps[p]}
                entry["stamps"] = stamps
            entry["paths"] = items
            path_set = set(items)
            meta = entry.get("meta") or {}
            entry["meta"] = {p: m for p, m in meta.items() if p in path_set}

        if not items:
            if self._items:
                self._apply_items(folder, [], {})
            self._set_loading(False)
            self.marksChanged.emit()
            self.countChanged.emit()
            return

        current_paths = [str(it.get("path", "")) for it in self._items]
        if current_paths == items and not self.physical:
            # 命中缓存后的静默刷新：目录内容没变，保持当前列表 /
            # 已加载的缩略图与滚动位置，什么都不用重建；只补还没 probe 完的行。
            was_loading = self._get_loading()
            self._set_loading(False)
            if was_loading:
                self.marksChanged.emit()
            missing = [(row, str(it["path"])) for row, it in enumerate(self._items)
                       if not it.get("_probed")]
            if missing:
                self._submit_probes(int(generation), missing)
            return

        meta_map = entry.get("meta") if entry is not None else {}
        self._apply_items(folder, items, meta_map)
        missing = [(row, str(it["path"])) for row, it in enumerate(self._items)
                   if not it.get("_probed")]
        if missing:
            self._submit_probes(int(generation), missing)
        self._set_loading(False)
        self.marksChanged.emit()
        self.countChanged.emit()

    def _prune_thumbs(self) -> None:
        """把「当前文件夹用不到」的路径从缓存里摘掉（只清内存索引，不删文件）。

        为什么不再删文件：缩略图 URL 会被核对清单 / 查看器 / QML Image 缓存
        持有，任何时刻删磁盘文件都会让已经显示出来的照片变成空白（
        「图片随机消失」的根因就在这）。磁盘回收改为**只在启动时**
        清空临时目录（见 _wipe_thumb_dir），会话内一律不删。

        性能注意：这里要拿每条媒体的归一化 key，而 _mark_key 会走 realpath
        （一次文件系统调用）。几百张图时实测要 800ms+，正好卡在「打开文件夹」
        那一瞬间——所以先做空缓存短路，再把结果按路径缓存进行里，同一文件
        整个会话只算一次。
        """
        try:
            if not (self._file_by_key or self._any_url_by_path or self._thumb_tokens):
                # 这一轮还没有任何缩略图索引，没有任何东西需要摘
                return
            keep = set()
            for it in self._items:
                key = it.get("_markKey")
                if key is None:
                    key = self._mark_key(str(it.get("path", "")))
                    it["_markKey"] = key
                keep.add(key)
            with self._lock:
                for k in [k for k in self._file_by_key if k[0] not in keep]:
                    self._file_by_key.pop(k, None)
                    self._url_by_key.pop(k, None)
                for k in list(self._any_url_by_path):
                    if k not in keep:
                        self._any_url_by_path.pop(k, None)
                for k in list(self._thumb_tokens):
                    if k not in keep:
                        self._thumb_tokens.pop(k, None)
        except Exception:
            pass

    @Slot(int, object, int)
    def _on_meta(self, index: int, payload: object, generation: int = 0) -> None:
        # 过期任务的元信息同样丢弃，避免写脏新列表
        if int(generation) != int(self._generation):
            return
        idx = int(index)
        if not (0 <= idx < len(self._items)) or not isinstance(payload, dict):
            return
        if self.physical and self._items[idx].get("_stamp"):
            stamp = self._items[idx]["_stamp"]
            if payload.get("size") != stamp[0]:
                return
        self._items[idx].update(payload)
        self._items[idx]["_probed"] = True
        # 顺手写进文件夹快照缓存：下次再进这个文件夹连 probe 都省了
        entry = self._folder_cache.get(self._folder)
        if entry is not None:
            meta = entry.get("meta")
            if meta is None:
                meta = {}
                entry["meta"] = meta
            meta[str(self._items[idx].get("path", ""))] = dict(payload)
        self.dataChanged.emit(
            self.index(idx, 0),
            self.index(idx, 0),
            # 角色 2..10 = path..shotTime，角色 13 = mtime
            [int(Qt.ItemDataRole.UserRole) + i for i in list(range(2, 11)) + [13]],
        )
        self.metaChanged.emit()
        self.metadataReady.emit(idx)

    @Slot(str, int)
    def _on_failed(self, message: str, generation: int = 0) -> None:
        # 列表失败也要结束 loading，否则 QML 侧会一直等「加载完成」
        if int(generation) != int(self._generation):
            return
        # 无缓存切换时显示的仍是上个目录，加载失败也不能把旧表留给新目录。
        if self._get_loading():
            self._on_listed([], generation)
        else:
            self._set_loading(False)

# 缩略图结果（引擎回调合批后由主线程 _drain_results 调到这里）
    def _on_thumb_arrived(self, media_id: int, size: int, url: str,
                          generation: int, token: str = "") -> None:
        mid = int(media_id)
        sz = int(size)
        with self._lock:
            self._inflight = max(0, self._inflight - 1)
            self._inflight_keys.discard((mid, sz))
            self._thumb_failures.pop((mid, sz), None)
        row = self._row_of(mid)
        if row is None:
            self._schedule()
            return
        item = self._items[row]
        # 过期请求：只释放并发额度，不写任何 URL / UI，避免新文件夹同序号
        # 项串上一文件夹的缩略图。
        if int(generation) != self._generation:
            self._schedule()
            return
        # 不允许较慢到达的小尺寸结果覆盖已经拿到的更大尺寸缩略图。
        if item.get("thumbReady") and int(item.get("thumbSize", 0)) > sz:
            self._schedule()
            return
        item["thumbReady"] = True
        item["thumbSize"] = sz
        self._urls[mid] = str(url)
        if token:
            self._files[mid] = str(token)
        source_path = str(item.get("path", ""))
        if token and url and source_path:
            path_key = self._mark_key(source_path)
            key = (path_key, sz)
            with self._lock:
                self._file_by_key[key] = str(token)
                self._url_by_key[key] = str(url)
                self._any_url_by_path[path_key] = str(url)
                self._thumb_tokens[path_key] = self._source_token(source_path)
                # 跨文件夹保留最近用过的缩略图索引（LRU 上限），
                # 这样「后退 / 上级 / 切回上一个文件夹」能直接复用缩略图。
                while len(self._file_by_key) > THUMB_INDEX_LIMIT:
                    old_key = next(iter(self._file_by_key))
                    self._file_by_key.pop(old_key, None)
                    self._url_by_key.pop(old_key, None)
                while len(self._any_url_by_path) > THUMB_INDEX_LIMIT:
                    old_path = next(iter(self._any_url_by_path))
                    self._any_url_by_path.pop(old_path, None)
                    self._thumb_tokens.pop(old_path, None)
        self._notify_row(row)
        self.thumbUrlChanged.emit(mid)
        try:
            image = self._provider.peek(str(token)) if token else None
        except Exception:
            image = None
        self.thumbReady.emit(mid, image if isinstance(image, QImage) else QImage())
        self._schedule()

    @staticmethod
    def _source_token(path: str) -> tuple[int, int]:
        try:
            st = os.stat(path)
            return (int(st.st_mtime_ns), int(st.st_size))
        except OSError:
            return (0, 0)

    @Slot(int, int)
    def _on_thumb_failed(self, media_id: int, size: int) -> None:
        with self._lock:
            self._inflight = max(0, self._inflight - 1)
            self._inflight_keys.discard((int(media_id), int(size)))
            # 记失败次数：坏图 / 不支持的格式不能无限重试，
            # 否则视口每次刷新都会把它重新排队、白白烧一次解码。
            key = (int(media_id), int(size))
            self._thumb_failures[key] = int(self._thumb_failures.get(key, 0)) + 1
        self._schedule()

    @Slot(int, int)
    def _on_thumb_dropped(self, media_id: int, size: int) -> None:
        """任务因「已经滚出视口」主动放弃：只归还并发名额，不算失败。"""
        with self._lock:
            self._inflight = max(0, self._inflight - 1)
            self._inflight_keys.discard((int(media_id), int(size)))
        self._schedule()

    def _next_media_id(self) -> int:
        # mediaId 全局自增，切换文件夹不回退
        self._file_seq += 1
        return self._file_seq

    def _row_of(self, media_id: int) -> int | None:
        return self._row_of_id.get(int(media_id))
