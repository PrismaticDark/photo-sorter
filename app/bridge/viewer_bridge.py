"""沉浸式查看器桥接层：逐张看图 / 标记 / 收藏 / 撤销。

设计要点
--------
* **绝不碰磁盘**：查看器阶段只打标记，复制 / 校验 / 删除由后续流水线负责。
* **解码全部在后台线程**：主线程只收结果，绝不做大图解码。
* **自适应清晰度**：解码边长 = 视口长边 × dpr × qualityScale，
  并夹在原始像素尺寸以内（不放大）。
* **推测式预取**：当前图解码完成后，后台继续解码「后 2 张 + 前 1 张」。

标记状态字符串约定
------------------
* ``""``            无标记
* ``"delete"``      待删除
* ``"fav0"`` .. ``"fav9"``  收藏到对应文件夹（``fav0`` -> ``收藏``，
  ``favN`` -> ``收藏 N``）

收藏语义
--------
* 数字键 1-9 = 移动到收藏文件夹，0 = 复制到收藏文件夹；
  **但查看器阶段一律只打标记**，不移动、不复制、不删除任何文件。
"""

from __future__ import annotations

import os
import threading
import time
from collections import OrderedDict
from bisect import bisect_left, insort
from app.bridge.inspector import Inspector
from app.bridge.group_bridge import GroupBridge
from typing import Any

from PySide6.QtCore import (
    Q_ARG,
    Property,
    QObject,
    QMetaObject,
    QRunnable,
    QSize,
    Qt,
    QThreadPool,
    QThread,
    QTimer,
    QUrl,
    Signal,
    Slot,
)
from PySide6.QtGui import QImage
from PySide6.QtQuick import QQuickImageProvider

from app.core.decoder import (RAW_DECODE_VARIANT, decode_image, decode_video_frame,
                             is_animated_image)
from app.core.engine import Priority, get_engine
from app.core import video_hdr
from app.core.marks import encode_fav, is_fav, parse_fav

# ------------------------------------------------------------------ 常量

#: 查看器大图内存缓存预算（字节）：按「总字节数」而不是「固定张数」淘汰。
#: 4K 大图一张就 ~33MB，固定 9 张在 45MP+ 连翻时能吃掉 300MB+；反过来
#: 低分辨率图一张才几 MB，固定 9 张又浪费了可用的缓存空间。
#: 默认 768MB，可用环境变量 PHOTO_VIEWER_VIEWER_CACHE_MB 覆盖。
#: 缓存越大，前后翻页越容易直接命中内存，硬切零等待。
CACHE_BYTE_BUDGET = max(64, int(os.environ.get("PHOTO_VIEWER_VIEWER_CACHE_MB", "768") or 768)) * 1024 * 1024
#: 硬上限（张）：极端情况下（全是极小预览图）也不让字典无限膨胀
CACHE_ITEM_HARD_LIMIT = 128
#: 兼容旧引用（旧版「固定 9 张」的常量；现在实际淘汰按字节预算 + 硬上限）
CACHE_LIMIT = 9
#: 预取：后面几张（当前方向的主翻页方向，多预取几张保证硬切直接命中）
PREFETCH_AHEAD = 4
#: 预取：前面几张
PREFETCH_BEHIND = 2
#: 两次翻页间隔小于该值视为「高速连翻」（秒）
RAPID_NAV_SECONDS = 0.16
#: 高速连翻且没有磁盘缩略图时，先按该比例的低边长解码占位
PREVIEW_EDGE_FACTOR = 0.55
#: 预览解码的最小边长
MIN_PREVIEW_EDGE = 320
#: 高速连翻时单帧预览的最大边长（固定小图，避免每步都解码 1080p）
RAPID_PREVIEW_EDGE = 720
#: 圆环邻图按需解码的最大距离（当前索引 ±N）
RING_NEIGHBOR_RADIUS = 3
#: 目标解码边长需要比已用边长大出这个比例，才重新解码当前图
EDGE_REDECODE_RATIO = 1.08
#: 「始终呈现原图」模式下，缓存边长至少达到目标边长的这个比例才允许呈现
ORIGINAL_EDGE_MIN_RATIO = 0.98
#: qualityScale 允许范围
MIN_QUALITY_SCALE = 0.6
MAX_QUALITY_SCALE = 1.0
#: 图像提供器 id
PROVIDER_ID = "viewer"
#: 当前图解码线程数：与预取线程池分离，快速翻页时当前图不用排在预取后面
CURRENT_DECODE_THREADS = 2
#: 预取泳道并发：2 路（引擎始终为当前图 P0 预留空闲工人，不会挡住当前图）
PREFETCH_THREADS = 2
#: 翻页后保持安静的时长（秒）：缩短到几乎立即开始预取，停手即补全前后邻图
PREFETCH_QUIET_SECONDS = 0.05
#: 视频画面显示期间在引擎泳道上登记的闸门 owner（与滚动松闸互不覆盖）
VIDEO_HOLD_OWNER = "viewer-video"
#: 连续输入采用稳定节拍：最小间隔压到一帧，连翻吃满输入节奏（约 60 张/秒上限）。
NAV_MIN_INTERVAL = 0.016
NAV_INTERVAL_CEIL = 0.120


def _transparent_placeholder() -> QImage:
    """未命中缓存时返回的 1×1 全透明占位图。

    绝不能返回未初始化的 QImage：它的随机像素会被 PreserveAspectFit
    放大成整屏纯色块。全透明则透出主题底色（浅色主题下接近纯白）。
    """
    image = QImage(1, 1, QImage.Format.Format_ARGB32_Premultiplied)
    image.fill(Qt.GlobalColor.transparent)
    return image


def favorite_dir_name(n: int) -> str:
    """兼容旧调用：收藏目标文件夹名（0 -> 收藏，1..9 -> 收藏 N）。

    新版请使用 :class:`ViewerBridge` 的分类接口（``categoryName`` /
    ``favoriteCategory``）；此函数仅为旧 QML / 旧数据保留。
    """
    try:
        value = int(n)
    except Exception:
        value = 0
    if value <= 0:
        return "收藏"
    return "收藏 %d" % value


# ------------------------------------------------------------------ 按键文案

#: 按键名 -> 给用户看的中文 / 符号标签（与设置界面显示保持一致）
KEY_LABELS: dict[str, str] = {
    "Space": "空格",
    "Escape": "Esc",
    "Esc": "Esc",
    "Tab": "Tab",
    "Insert": "Insert",
    "Delete": "Delete",
    "Del": "Delete",
    "Home": "Home",
    "End": "End",
    "PageUp": "PageUp",
    "PageDown": "PageDown",
    "Left": "←",
    "Right": "→",
    "Up": "↑",
    "Down": "↓",
    "Enter": "回车",
    "Return": "回车",
    "AltLeft": "左 Alt",
    "AltRight": "右 Alt",
    "CtrlLeft": "左 Ctrl",
    "CtrlRight": "右 Ctrl",
    "ShiftLeft": "左 Shift",
    "ShiftRight": "右 Shift",
}


def _shot_time_text(shot_seconds: object, mtime_seconds: object = 0.0) -> str:
    """EXIF 拍摄时间 -> "YYYY-MM-DD HH:MM"；没有 EXIF 时退回文件修改时间。"""
    try:
        value = float(shot_seconds or 0.0)
    except Exception:
        value = 0.0
    if value <= 0:
        try:
            value = float(mtime_seconds or 0.0)
        except Exception:
            value = 0.0
    if value <= 0:
        return "—"
    try:
        import time as _time

        return _time.strftime("%Y-%m-%d %H:%M", _time.localtime(value))
    except Exception:
        return "—"


def key_label(name: str) -> str:
    """按键名 -> 中文 / 符号标签；未知键名原样返回。"""
    text = str(name or "").strip()
    if not text:
        return ""
    if text in KEY_LABELS:
        return KEY_LABELS[text]
    if len(text) == 1:
        return text.upper() if text.isalpha() else text
    return text


# ------------------------------------------------------------------ 解码任务


class _DecodeSignals(QObject):
    """后台线程 -> 主线程的结果通道。"""

    # mediaId, version, QImage, scale, generation
    done = Signal(int, int, object, float, int)
    #: 后台线程先读出的磁盘缩略图（低清打底，随后再用高清覆盖）
    thumbReady = Signal(int, int, object, int)
    failed = Signal(int, str, int)           # mediaId, path, generation
    #: 任务主动放弃（已缓存 / 已离开邻域）：必须回报，否则 _inflight 永远留着该 id
    skipped = Signal(int, int)               # mediaId, generation


def _decode_job(signals: _DecodeSignals, media_id: int, path: str,
                kind: str, max_edge: int, version: int, scale: float,
                generation: int = 0, bridge: "ViewerBridge | None" = None,
                force: bool = False, prefetch: bool = False,
                fast_preview: bool = False, original_nav: bool = False) -> None:
    """引擎任务：解码一张图 / 一帧视频封面（在统一引擎工人线程里执行）。

    结果通过 ``_DecodeSignals``（Qt 队列连接）回到主线程。任务被引擎
    代际作废 / 取消时不会跑到这里，由 ``on_drop`` 统一发 skipped。
    """
    try:
        # 快速切换后，过期（已不在当前邻域）的预取任务、以及已经不是当前图
        # 的旧解码任务直接空跑退出，把 CPU 让给当前图。
        # 注意：放弃时必须发 skipped，否则调用方的 _inflight 会一直留着该
        # mediaId，之后这张图永远被当成「正在解码」，界面一直空白。
        if bridge is not None and not bridge.should_decode(
                media_id, force, prefetch):
            signals.skipped.emit(media_id, generation)
            return
        # 先拿低清打底（绝不在 UI 线程同步读盘）；缩略图经 thumbReady 回主线程后
        # QML 马上有画面，高清随后覆盖。
        # 「始终呈现原图」模式：跳过缩略图快通道 / 低清打底，
        # 直接按目标边长从原图解码，画面始终是原图清晰度。
        if not force and bridge is not None and not original_nav:
            try:
                # 1) 纯内存直供：工作区网格缩略图（未圆角）已在内存 LRU 里时，
                #    零磁盘 IO、零 SQLite、零再解码，毫秒级直接出预览帧。
                mem = bridge._memory_thumb(path)
                if isinstance(mem, QImage) and not mem.isNull():
                    if fast_preview:
                        signals.done.emit(media_id, version, mem, scale, generation)
                        return
                    signals.thumbReady.emit(media_id, version, mem, generation)
                    if max(mem.width(), mem.height()) >= int(max_edge) * 0.92:
                        signals.done.emit(media_id, version, mem, scale, generation)
                        return
                else:
                    variant = RAW_DECODE_VARIANT if kind == "raw" else ""
                    thumb = bridge._disk_thumb(
                        path, min(int(max_edge), 720), variant)
                    if isinstance(thumb, QImage) and not thumb.isNull():
                        # 「高速预览快通道」：连翻时只要磁盘缩略图缓存里已有网格
                        # 缩略图，就直接把它当成这一帧的结果返回，绝不再往下解原图。
                        if fast_preview:
                            signals.done.emit(media_id, version, thumb,
                                              scale, generation)
                            return
                        signals.thumbReady.emit(media_id, version, thumb, generation)
                        # 磁盘缩略图已经覆盖目标边长：不用再白解一遍更糊的图
                        if max(thumb.width(), thumb.height()) >= int(max_edge) * 0.92:
                            signals.done.emit(media_id, version, thumb,
                                              scale, generation)
                            return
            except Exception:
                pass
        # RAW 大图快预览：先抽内嵌 JPEG（毫秒级）当低清打底，再走显影，
        # 避免「打开 RAW 先黑一秒」。仅当目标边长 > 720 且还没有缩略图打底时。
        # 原图模式下不做低清打底，直接显影到目标边长。
        if kind == "raw" and not fast_preview and not original_nav and int(max_edge) > 720:
            try:
                from app.core.decoder import decode_raw_embedded
                preview = decode_raw_embedded(path, max_edge=int(max_edge))
                if isinstance(preview, QImage) and not preview.isNull():
                    signals.thumbReady.emit(media_id, version, preview, generation)
            except Exception:
                pass
        image: QImage | None = None
        try:
            if kind == "video":
                image = decode_video_frame(path, max_edge=max_edge)
            else:
                image = decode_image(path, max_edge=max_edge, kind_hint=kind)
        except Exception:
            image = None
        if image is None or image.isNull():
            signals.failed.emit(media_id, path, generation)
            return
        signals.done.emit(media_id, version, image, scale, generation)
    except Exception:
        try:
            signals.failed.emit(media_id, path, generation)
        except Exception:
            pass


# ------------------------------------------------------------------ 图像提供器


class ViewerImageProvider(QQuickImageProvider):
    """``image://viewer/<mediaId>?v=<version>`` 的同步提供器。

    * 命中缓存：立刻返回缓存里的 QImage（不阻塞）。
    * 未命中：返回 1×1 透明图，并触发后台解码，绝不阻塞 UI 线程。
    """

    def __init__(self, bridge: "ViewerBridge") -> None:
        try:
            super().__init__(QQuickImageProvider.ImageType.Image)
        except Exception:  # pragma: no cover - 兼容旧枚举写法
            super().__init__(QQuickImageProvider.PixelType)
        self._bridge = bridge

    # -- 内部 ------------------------------------------------------------
    @staticmethod
    def _parse(id: str) -> tuple[int, int]:
        text = str(id or "")
        version = 0
        if "?" in text:
            head, _, tail = text.partition("?")
            text = head
            for part in tail.split("&"):
                if part.startswith("v="):
                    try:
                        version = int(part[2:])
                    except Exception:
                        version = 0
        try:
            media_id = int(text)
        except Exception:
            media_id = 0
        return media_id, version

    # -- 接口 ------------------------------------------------------------
    def requestImage(self, id: str, requestedSize: QSize, *args: Any) -> QImage:  # noqa: N802
        if id.startswith("inspect/"):
            return self._bridge._inspector.image(id[8:])
        media_id, _version = self._parse(id)
        if media_id > 0 and self._bridge is not None:
            # 只查缓存并立刻返回；命中/未命中都不在此线程改共享状态。
            cached = self._bridge.cachedImage(media_id)
            if cached is not None:
                return cached
            # 未命中：排队回主线程触发解码，避免与主线程并发改
            # _cache / _inflight / _versions（也避免在加载线程碰媒体模型）。
            QMetaObject.invokeMethod(
                self._bridge,
                "_on_provider_request",
                Qt.QueuedConnection,
                Q_ARG("int", int(media_id)),
            )
        return _transparent_placeholder()


# ------------------------------------------------------------------ 桥接对象


class ViewerBridge(QObject):
    """QML 上下文里的查看器桥接对象。"""

    currentChanged = Signal(int)
    currentUpdated = Signal()
    imageChanged = Signal(int, int)
    markChanged = Signal(int, str)
    undoChanged = Signal()
    finishedChanged = Signal()
    #: 用户主动退出查看器（按 Esc / 点返回）：应当回到照片工作区，
    #: 而不是因为「有标记」就跳去核对清单。
    exitRequested = Signal()
    largeFileNotice = Signal(int, str)
    countChanged = Signal()
    #: 用户执行了「标记删除」（区别于撤销恢复成 delete）：QML 据此播删除过渡动画
    deleteMarked = Signal()
    #: 用户执行「标记并前进」前发出（index, 新标记状态）：QML 据此播放上滑/下滑过渡
    markAdvance = Signal(int, str)
    markRestored = Signal(int, str)
    shortcutHintsChanged = Signal()
    qualityChanged = Signal(float)
    loadingChanged = Signal()
    errorChanged = Signal()
    feedback = Signal(str)
    categoriesChanged = Signal()
    metadataChanged = Signal()
    positionSaved = Signal()
    orderChanged = Signal()
    #: 当前视频的 HDR 标签变化（"PQ"/"HLG"/"Dolby Vision"/""）
    videoHdrChanged = Signal()
    #: 后台线程探测完当前视频 HDR 特性后回到主线程（path, generation, label）
    videoHdrProbed = Signal(str, int, str)
    _order = None
    _reverse = None

    def __init__(self, media_model: Any, config: Any, perf: Any = None,
                 parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._model = media_model
        self._classification = GroupBridge(media_model, config, self)
        self._inspector = Inspector(media_model, self)
        self._session = getattr(media_model, "session", None)
        self._skipped = []
        self._direction = 1
        self._burst = 0
        self._meta_timer = QTimer(self)
        self._meta_timer.setSingleShot(True)
        self._meta_timer.timeout.connect(self._refresh_metadata)
        self._ahead_timer = QTimer(self)
        self._ahead_timer.setSingleShot(True)
        self._ahead_timer.timeout.connect(self._prefetch_previews)
        if hasattr(media_model, "metadataReady"):
            media_model.metadataReady.connect(self._metadata_ready)
        if hasattr(media_model, "modelReset"):
            media_model.modelReset.connect(self.clearSession)
        self._config = config
        self._perf = perf

        self._index = -1
        self._loading = False
        self._error_text = ""
        self._finished = False
        # 每个操作记录一组 (mediaId, 旧标记)，不依赖排序或查看器筛选子集。
        # modelReset 会清空栈，避免跨目录复用。
        self._undo_stack: list[tuple[list[tuple[int, str]], str]] = []
        #: current 属性缓存：QML 一次切换里会多次读 bridge.current，
        #: 每次重新拼 dict 太浪费；在 currentUpdated 发出前统一失效。
        self._current_cache: dict | None = None
        #: 当前视频的 HDR 标签与正在探测的路径（仅当前项为视频时非空）
        self._video_hdr = ""
        self._hdr_path = ""
        #: QML 视频画面当前是否真的在显示（决定是否压住后台引擎泳道）
        self._video_displayed = False
        # 画面确认显示后才延迟探测 HDR：避免起播瞬间再拉起一个 ffprobe 子进程
        # 与 4K 高码率视频抢 CPU / 磁盘 IO（HDR 标仍会在半秒左右出现）
        self._hdr_timer = QTimer(self)
        self._hdr_timer.setSingleShot(True)
        self._hdr_timer.setInterval(320)
        self._hdr_timer.timeout.connect(self._run_video_hdr_probe)
        self.videoHdrProbed.connect(self._on_video_hdr_probed)
        #: 会话代际：切换文件夹时递增，用于丢弃上一文件夹未完成的解码结果，
        #: 避免 mediaId 复用导致的串图（见 clearSession）。
        self._generation = 0

        self._view_w = 0
        self._view_h = 0
        self._dpr = 1.0
        self._edge_used = 0
        self._scale_used = -1.0

        self._cache_lock = threading.RLock()
        self._cache: "OrderedDict[int, dict]" = OrderedDict()
        self._versions: dict[int, int] = {}
        self._desired_edge: dict[int, int] = {}
        self._inflight: set[int] = set()
        #: 每个 mediaId 已重解的次数（防止元数据缺失时无限重解）
        self._redecode_count: dict[int, int] = {}
        #: 在途任务期间收到 force 解码时记下的目标边长，完成后再补解一次
        self._retry_edge: dict[int, int] = {}
        #: 高速连翻期间按低边长解出来的「预览图」mediaId，停手后需要补全尺寸
        self._preview_ids: set[int] = set()
        self._large_notified: set[int] = set()

        # 解码任务统一提交到进程共享的优先级引擎：
        #   当前图 / 连翻预览 → P0 CURRENT（引擎永远预留空闲工人，不会排在缩略图后面）
        #   邻图 / 前后预取   → P2 PREFETCH（该泳道全局限 2 路，不抢当前图）
        self._engine = get_engine()
        self._channel = "viewer-%x" % id(self)
        # 预取泳道全局限 2 路（与缩略图预热共用 P2）：加速前后邻图预取，
        # 当前图走 P0 且引擎预留空闲工人，不会被预取挡住。
        try:
            self._engine.set_lane_limit(Priority.PREFETCH, PREFETCH_THREADS)
        except Exception:
            pass
        #: 正在引擎里跑的「当前图」mediaId（用于翻页限速判断线程是否占满）
        self._current_inflight: set[int] = set()
        # 磁盘缩略图缓存（复用 MediaModel 的 ThumbCache 实例）：当前图先命中
        # 它就能立刻显示，再后台解原图平滑替换，避免纯色占位。
        self._thumb_cache = getattr(media_model, "cache", None)
        #: 当前浏览中心（序号），用于丢弃已离开邻域的在途预取任务
        self._nav_center = -1
        #: 最近一次翻页时间：连续翻页/连删期间暂停预取，避免抢 CPU
        self._last_nav_time = 0.0
        #: 本次翻页是否发生在上一张之后很短时间内（高速连翻）
        self._rapid_nav = False
        #: 用户翻页限速：上一次真正翻页的时间与合并等待中的方向（-1 / 0 / +1）
        self._last_step_time = 0.0
        self._pending_nav_dir = 0
        #: 动态翻页最小间隔（秒）：每次翻页时按出图/缓存/压力反馈自适应
        self._nav_interval = NAV_MIN_INTERVAL
        self._late_steps = 0
        self._ready_steps = 0
        #: 当前图从翻页到出第一帧的实测延迟（秒，指数平滑）；0 表示还没样本
        self._decode_latency = 0.0
        #: 本次翻页后当前图还没有任何画面可显示（正在等后台首帧）
        self._nav_awaiting_ready = False
        self._nav_wait_started = 0.0
        self._nav_flush_timer = QTimer(self)
        self._nav_flush_timer.setSingleShot(True)
        self._nav_flush_timer.setTimerType(Qt.TimerType.PreciseTimer)
        self._nav_flush_timer.timeout.connect(self._flush_pending_nav)
        self._prefetch_timer = QTimer(self)
        self._prefetch_timer.setSingleShot(True)
        self._prefetch_timer.setInterval(int(PREFETCH_QUIET_SECONDS * 1000) + 20)
        self._prefetch_timer.timeout.connect(self._on_prefetch_timer)
        self._signals = _DecodeSignals(self)
        self._signals.done.connect(self._on_decode_done)
        self._signals.thumbReady.connect(self._on_thumb_ready)
        self._signals.failed.connect(self._on_decode_failed)
        self._signals.skipped.connect(self._on_decode_skipped)

        self._image_provider = ViewerImageProvider(self)

        try:
            self._model.countChanged.connect(self.countChanged.emit)
        except Exception:
            pass

        self._quality = self._get_quality_scale()
        self._quality_timer = QTimer(self)
        self._quality_timer.setInterval(1000)
        self._quality_timer.timeout.connect(self._poll_quality)
        if self._perf is not None:
            self._quality_timer.start()

    # ------------------------------------------------------------------ 属性

    classification = Property(QObject, lambda self: self._classification, constant=True)
    inspector = Property(QObject, lambda self: self._inspector, constant=True)
    lastPhoto = Property(str, lambda self: self._session.last if self._session else "",
                         notify=positionSaved)

    @Slot(result=int)
    def resumeId(self):
        if not self._session:
            return 0
        path = self._session.position(self._model.folderPath)
        row = self._model.indexOfPath(path) if path else -1
        return int(self._model.get(row)["mediaId"]) if row >= 0 else 0

    def _row(self, index):
        if self._order is None:
            return index
        return self._order[index] if 0 <= index < len(self._order) else -1

    def _position(self, row):
        return row if self._reverse is None else self._reverse.get(row, -1)

    @Slot("QVariantList", int, result=bool)
    def openSequence(self, ids, media_id):
        """序列用媒体 ID 冻结，翻页、撤销和预取都经过同一映射。"""
        if getattr(self._model, "loading", False):
            return False
        rows = list(dict.fromkeys(self._model.indexOfMediaId(int(mid)) for mid in ids))
        rows = [r for r in rows if r >= 0]
        row = self._model.indexOfMediaId(media_id)
        if row < 0 or (ids and row not in rows):
            return False
        self._order = rows or None
        self._reverse = {r: i for i, r in enumerate(rows)} if rows else None
        self._skipped.clear()
        self._index = -1
        self._current_cache = None
        self._last_nav_time = self._last_step_time = 0.0
        self._burst = 0
        self._ahead_timer.stop()
        self.orderChanged.emit()
        self.countChanged.emit()
        self.openIndex(self._position(row))
        return True

    @Slot(int, result="QVariantMap")
    def itemAt(self, index):
        return self._item(index)

    @Slot(int, int, int, result=int)
    def neighbor(self, index, direction, steps):
        count = self._get_count()
        while steps > 0:
            index += direction
            if not 0 <= index < count:
                return -1
            k = bisect_left(self._skipped, index)
            if k == len(self._skipped) or self._skipped[k] != index:
                steps -= 1
        return index

    @Slot(int, result=int)
    def logicalPosition(self, index):
        return index - bisect_left(self._skipped, index)

    def _distance(self, index, center):
        # 预取、缩略图回传与圆环布局使用同一坐标，已跳过的照片不占位置。
        skipped = self._skipped
        if not skipped:
            return index - center
        return (index - bisect_left(skipped, index)) - (center - bisect_left(skipped, center))

    @Slot(int)
    def _metadata_ready(self, row):
        position = self._position(row)
        if self._index >= 0 and position >= 0 and abs(self._distance(position, self._index)) <= 2:
            if not self._meta_timer.isActive():
                self._meta_timer.start(24)

    def _refresh_metadata(self):
        if self._index >= 0:
            self._emit_current_updated()
            self.metadataChanged.emit()
            self._notify_large(self._index)

    def _get_count(self) -> int:
        if self._order is not None:
            return len(self._order)
        try:
            return int(self._model.count)
        except Exception:
            return 0

    def _get_current_index(self) -> int:
        return int(self._index)

    def _get_current(self) -> dict:
        cached = self._current_cache
        if cached is not None:
            return cached
        item = self._item(self._index)
        if not item:
            return {}
        result = {
            "mediaId": int(item.get("mediaId", 0)),
            "path": str(item.get("path", "")),
            "name": str(item.get("name", "")),
            "kind": str(item.get("kind", "image")),
            "size": int(item.get("size", 0)),
            "width": int(item.get("width", 0)),
            "height": int(item.get("height", 0)),
            "duration": float(item.get("duration", 0.0)),
            "camera": str(item.get("camera", "")),
            "shotTime": float(item.get("shotTime", 0.0)),
            "shotTimeText": _shot_time_text(item.get("shotTime", 0.0),
                                            item.get("mtime", 0.0)),
            "markState": self._mark_state(self._index),
            "isLarge": self._is_large(int(item.get("size", 0))),
            "favoriteDir": self._favorite_dir_of(self._mark_state(self._index)),
        }
        self._current_cache = result
        return result

    def _emit_current_updated(self) -> None:
        """current / currentMediaId 等属性变更：先失效缓存再广播。"""
        self._current_cache = None
        self.currentUpdated.emit()

    def _get_current_media_id(self) -> int:
        item = self._item(self._index)
        try:
            return int(item.get("mediaId", 0))
        except Exception:
            return 0

    def _original_nav(self) -> bool:
        """查看器翻页是否始终呈现原图（默认开启，可在设置里关闭）。

        开启时：不使用内存 / 磁盘缩略图打底，不生成高速低清预览，
        也不接受自适应压力降分辨率 —— 每张图始终按显示尺寸从原图解码。
        """
        try:
            return bool(getattr(self._config, "viewer_original_nav", True))
        except Exception:
            return True

    def _get_quality_scale(self) -> float:
        # 始终呈现原图：固定 1.0，避免快速连翻推高系统压力后自动降清晰度。
        if self._original_nav():
            return 1.0
        if self._perf is None:
            return 1.0
        try:
            value = float(self._perf.quality_scale)
        except Exception:
            return 1.0
        return max(MIN_QUALITY_SCALE, min(MAX_QUALITY_SCALE, value))

    def _get_loading(self) -> bool:
        return bool(self._loading)

    def _get_error_text(self) -> str:
        return str(self._error_text)

    def _get_undo_depth(self) -> int:
        return len(self._undo_stack)

    def _get_finished(self) -> bool:
        return bool(self._finished)

    def _get_video_source(self) -> str:
        item = self._item(self._index)
        if not item:
            return ""
        if str(item.get("kind", "")) != "video":
            return ""
        path = str(item.get("path", ""))
        if not path:
            return ""
        return QUrl.fromLocalFile(path).toString()

    # -- 视频：HDR 探测 / 播放闸门 -----------------------------------------

    def _set_video_hdr(self, value: str) -> None:
        value = str(value or "")
        if value == self._video_hdr:
            return
        self._video_hdr = value
        self.videoHdrChanged.emit()

    def _prepare_video_meta(self, item: dict | None) -> None:
        """切换当前项后：重置/异步探测当前视频的 HDR 标签，并维护播放闸门。"""
        kind = str(item.get("kind", "")) if item else ""
        path = str(item.get("path", "")) if item else ""
        if kind != "video" or not path:
            self._hdr_timer.stop()
            self._hdr_path = ""
            self._set_video_hdr("")
            self._video_displayed = False
            self._release_video_hold()
            return
        self._hdr_timer.stop()
        self._hdr_path = path
        hit = video_hdr.cached(path)
        if hit is not None:
            self._set_video_hdr(hit)
            return
        self._set_video_hdr("")
        # 画面已经在显示（如 HDR→非缓存视频切换）才排延迟探测；否则等 QML
        # 调 setVideoDisplayed(True) 后再开始计时。
        if self._video_displayed:
            self._hdr_timer.start()

    def _spawn_video_hdr_probe(self, path: str) -> None:
        generation = self._generation

        def _work(p=path, gen=generation):
            try:
                label = video_hdr.probe(p)
            except Exception:
                label = ""
            try:
                self.videoHdrProbed.emit(str(p), int(gen), str(label))
            except Exception:
                pass

        try:
            threading.Thread(target=_work, name="viewer-video-hdr",
                             daemon=True).start()
        except Exception:
            pass

    @Slot()
    def _run_video_hdr_probe(self) -> None:
        path = self._hdr_path
        if not path or not self._video_displayed:
            return
        item = self._item(self._index)
        if not item or str(item.get("kind", "")) != "video":
            return
        if str(item.get("path", "")) != path:
            return
        hit = video_hdr.cached(path)
        if hit is not None:
            self._set_video_hdr(hit)
            return
        self._spawn_video_hdr_probe(path)

    @Slot(str, int, str)
    def _on_video_hdr_probed(self, path: str, generation: int, label: str) -> None:
        if int(generation) != int(self._generation):
            return
        if str(path) != self._hdr_path:
            return
        item = self._item(self._index)
        if not item or str(item.get("kind", "")) != "video":
            return
        if str(item.get("path", "")) != str(path):
            return
        self._set_video_hdr(label)

    def _apply_video_hold(self) -> None:
        """视频画面显示期间：P2 预取 / P3 探测挂起，P1 缩略图限 1 路。"""
        try:
            self._engine.hold_lane(Priority.VIEWPORT, VIDEO_HOLD_OWNER,
                                   paused=False, limit=1)
            self._engine.hold_lane(Priority.PREFETCH, VIDEO_HOLD_OWNER,
                                   paused=True)
            self._engine.hold_lane(Priority.BACKGROUND, VIDEO_HOLD_OWNER,
                                   paused=True)
        except Exception:
            pass

    def _release_video_hold(self) -> None:
        try:
            for lane in (Priority.VIEWPORT, Priority.PREFETCH,
                         Priority.BACKGROUND):
                self._engine.release_lane(lane, VIDEO_HOLD_OWNER)
        except Exception:
            pass

    @Slot(bool)
    def setVideoDisplayed(self, displayed: bool) -> None:  # noqa: N802
        """QML → 桥接：屏幕上是否真的在显示视频画面（播放器已可见）。

        显示时把后台缩略图 / 预取 / 探测压下去，把 CPU 与 GPU 让给 4K60
        高码率视频；画面收起（切到图片 / 对比模式 / 离开查看器）后恢复，
        并补解一次当前视频封面供静态画面使用。重复调用幂等。
        """
        displayed = bool(displayed)
        if displayed:
            self._video_displayed = True
            self._apply_video_hold()
            if self._hdr_path and self._video_hdr == "" \
                    and not self._hdr_timer.isActive() \
                    and video_hdr.cached(self._hdr_path) is None:
                self._hdr_timer.start()
            return
        was = self._video_displayed
        self._video_displayed = False
        self._hdr_timer.stop()
        self._release_video_hold()
        if not was or self._index < 0:
            return
        item = self._item(self._index)
        if item and str(item.get("kind", "")) == "video":
            self._decode_index(self._index, prefetch=False)

    def _get_animation_source(self) -> str:
        """当前项若是 GIF / 动态 WebP / APNG，返回文件 URL 供 QML 的 AnimatedImage 播放。

        以前动图只解第一帧，查看器里永远是静态图；这里把真文件交给
        AnimatedImage，多帧才能真的动起来。
        """
        item = self._item(self._index)
        if not item:
            return ""
        if str(item.get("kind", "image")) != "image":
            return ""
        path = str(item.get("path", ""))
        if not path:
            return ""
        if not is_animated_image(path):
            return ""
        return QUrl.fromLocalFile(path).toString()

    def _get_shortcut_hints(self) -> dict:
        shortcuts = {}
        try:
            shortcuts = dict(getattr(self._config, "shortcuts", {}) or {})
        except Exception:
            shortcuts = {}
        out: dict[str, str] = {}
        for key in ("prev", "next", "mark_delete", "mark_pending", "undo", "back"):
            out[key] = key_label(shortcuts.get(key, ""))
        # 动态收藏分类：favcat_<id> -> 分类名 / 键位提示
        for cat in self._categories():
            cid = str(cat.get("id", ""))
            key = "favcat_" + cid
            label = key_label(shortcuts.get(key, ""))
            out[key] = label
            out["cat_" + cid] = str(cat.get("name", ""))
        return out

    count = Property(int, _get_count, notify=countChanged)
    currentIndex = Property(int, _get_current_index, notify=currentChanged)
    current = Property("QVariantMap", _get_current, notify=currentUpdated)
    currentMediaId = Property(int, _get_current_media_id, notify=currentUpdated)
    qualityScale = Property(float, _get_quality_scale, notify=qualityChanged)
    loading = Property(bool, _get_loading, notify=loadingChanged)
    videoSource = Property(str, _get_video_source, notify=currentUpdated)
    videoHdr = Property(str, lambda self: self._video_hdr, notify=videoHdrChanged)
    animationSource = Property(str, _get_animation_source, notify=currentUpdated)
    errorText = Property(str, _get_error_text, notify=errorChanged)
    undoDepth = Property(int, _get_undo_depth, notify=undoChanged)
    finished = Property(bool, _get_finished, notify=finishedChanged)
    shortcutHints = Property("QVariantMap", _get_shortcut_hints,
                             notify=shortcutHintsChanged)

    # ------------------------------------------------------------------ 槽

    @Slot(int)
    def openIndex(self, index: int) -> None:  # noqa: N802
        """跳到指定序号（0 基）。"""
        self._cancel_pending_nav()
        self.resetFinished()
        try:
            idx = int(index)
        except Exception:
            return
        count = self._get_count()
        if count <= 0:
            return
        if idx < 0:
            idx = 0
        if idx >= count:
            idx = count - 1
        previous = self._index
        self._direction = -1 if idx < previous else 1
        pos = bisect_left(self._skipped, idx)
        if pos < len(self._skipped) and self._skipped[pos] == idx:
            self._skipped.pop(pos)
        self._index = idx
        self._current_cache = None
        self._nav_center = idx
        self._set_error("")
        # 记录当前视口 / 画质对应的目标边长：QML 的 onCurrentChanged 会紧接着
        # 调 syncViewport() -> requestImage()，如果这里仍留着 -1，requestImage
        # 会把每一张翻页都当成「视口变了」而 force 重解原图，直接绕过下面的
        # 磁盘缩略图快路径 —— 于是切换时只能先显示 1×1 占位块。
        # 视口尺寸还没测到（首次进入查看器）时保持 -1，交给 requestImage 的
        # 首次请求走非强制解码（同样可先吃缩略图缓存）。
        if self._view_w > 0 and self._view_h > 0:
            self._scale_used = self._get_quality_scale()
            self._edge_used = self._target_edge(idx)
        else:
            self._scale_used = -1.0
            self._edge_used = 0
        now = time.monotonic()
        # 动态限速反馈：翻页前上一张是否已经出画面（超过 0.6s 还没画面视为
        # 坏图/超时，不再惩罚间隔），以及新当前项是否已有内存缓存（有缓存
        # 就能立刻显示，可以放心提速）。
        prev_loading = bool(self._nav_awaiting_ready
                            and self._nav_wait_started > 0.0
                            and (now - self._nav_wait_started) < 0.6)
        new_item = self._item(idx)
        new_mid = int(new_item.get("mediaId", 0)) if new_item else 0
        entry = None
        if new_mid > 0:
            with self._cache_lock:
                entry = self._cache.get(new_mid)
        has_entry = entry is not None
        if now - self._last_nav_time > RAPID_NAV_SECONDS:
            self._nav_interval = NAV_MIN_INTERVAL
            self._late_steps = self._ready_steps = 0
        else:
            self._adapt_nav_interval(prev_loading)
        self._nav_awaiting_ready = not has_entry
        self._nav_wait_started = now if not has_entry else 0.0
        # 两次翻页间隔很短 = 高速连翻；单次慢速翻页不算
        self._rapid_nav = (self._last_nav_time > 0.0
                           and (now - self._last_nav_time) < RAPID_NAV_SECONDS)
        self._last_nav_time = now
        self._burst = self._burst + 1 if self._rapid_nav else 0
        if self._session and new_item:
            self._session.remember(new_item["path"])
            self.positionSaved.emit()
        self._prepare_video_meta(new_item)
        self.currentChanged.emit(idx)
        self._emit_current_updated()
        self._notify_large(idx)
        self._decode_index(idx, prefetch=False)
        if self._rapid_nav:
            if not self._ahead_timer.isActive():
                self._ahead_timer.start(8)
            self._prefetch_timer.start()

    @Slot()
    def resetFinished(self) -> None:
        """复位「已看完」状态；QML 切回查看器时也会调用。"""
        self._set_finished(False)

    def _cancel_pending_nav(self) -> None:
        """取消尚未执行的合并翻页（跳到指定图 / 标记前进 / 切换文件夹时）。"""
        self._pending_nav_dir = 0
        try:
            self._nav_flush_timer.stop()
        except Exception:
            pass

    def _step_now(self, direction: int) -> None:
        """立刻向指定方向翻一步（不加限速，内部调用）。"""
        count = self._get_count()
        if count <= 0:
            return
        target = self.neighbor(self._index, direction, 1)
        if target < 0 and direction < 0 and self._index == 0:
            target = self.neighbor(count, -1, 1)
        if target >= 0:
            self._last_step_time = time.monotonic()
            self.openIndex(target)
        elif direction > 0:
            self._set_finished(True)
        else:
            self.feedback.emit("前面的照片均已标记，可用撤销或时间轴返回")

    def _request_step(self, direction: int) -> None:
        """用户主动翻页：带最小间隔限速 + 间隔内请求合并。

        * 正常单步（距上次翻页 >= 当前动态间隔）立刻执行，不增加手感延迟；
        * 长按连发 / 快速狂点落在间隔内时，只记成「最多一步」的待执行请求，
          到时间点补发；同向连按合并为一步，反向连按相互抵消；
        * 已到末张继续「下一张」：直接置 finished，不进入排队。
        """
        count = self._get_count()
        if count <= 0:
            return
        step = 1 if direction > 0 else -1
        if step > 0 and self._index + 1 >= count:
            self._cancel_pending_nav()
            self._set_finished(True)
            return
        now = time.monotonic()
        # 已有等待中的一步：与本次请求合并（净步数限制在 [-1, 1]）
        if self._pending_nav_dir != 0:
            total = self._pending_nav_dir + step
            if total == 0:
                self._cancel_pending_nav()
            else:
                self._pending_nav_dir = max(-1, min(1, total))
            return
        interval = self._current_nav_interval()
        elapsed = now - self._last_step_time if self._last_step_time > 0.0 else 1e9
        if elapsed < interval:
            self._pending_nav_dir = step
            wait_ms = int(round((interval - elapsed) * 1000))
            self._nav_flush_timer.start(max(1, wait_ms))
            return
        self._step_now(step)

    def _current_nav_interval(self) -> float:
        return self._nav_interval

    def _adapt_nav_interval(self, prev_loading: bool) -> None:
        # 单次缓存命中或未命中都不改速度。连续两次未出图才放慢，恢复更保守。
        if prev_loading:
            self._ready_steps = 0
            self._late_steps += 1
            if self._late_steps >= 2:
                self._nav_interval = min(NAV_INTERVAL_CEIL, self._nav_interval + 0.012)
                self._late_steps = 0
        else:
            self._late_steps = 0
            self._ready_steps += 1
            if self._ready_steps >= 8:
                self._nav_interval = max(NAV_MIN_INTERVAL, self._nav_interval - 0.005)
                self._ready_steps = 0

    def _note_current_ready(self, media_id: int) -> None:
        """当前图第一次有画面（缩略图打底 / 解码完成）：记录实测出图延迟。

        只统计「翻页后一直在等首帧」的那一次；随后高清覆盖或预取完成不再
        重复计入，保证延迟反映的是用户感知到的等待时间。
        """
        if not self._nav_awaiting_ready:
            return
        if int(media_id) != self._get_current_media_id():
            return
        now = time.monotonic()
        started = self._nav_wait_started if self._nav_wait_started > 0.0 else now
        latency = max(0.0, now - started)
        if self._decode_latency <= 0.0:
            self._decode_latency = latency
        else:
            self._decode_latency = self._decode_latency * 0.7 + latency * 0.3
        self._nav_awaiting_ready = False

    def _flush_pending_nav(self) -> None:
        """限速计时器到点：补发合并后的一步。"""
        direction = self._pending_nav_dir
        self._pending_nav_dir = 0
        if direction == 0:
            return
        now = time.monotonic()
        if self._last_step_time > 0.0:
            remaining = self._current_nav_interval() - (now - self._last_step_time)
            if remaining > 0.001:
                # 定时器略早触发时再等一小会儿，保持稳定节奏
                self._pending_nav_dir = direction
                self._nav_flush_timer.start(max(1, int(round(remaining * 1000))))
                return
        self._step_now(direction)

    @Slot()
    def next(self) -> None:  # noqa: A003
        """下一张；到末尾时 finished 置 true 并停在最后一张。"""
        self._request_step(1)

    @Slot()
    def prev(self) -> None:  # noqa: A003
        """上一张；已在第一张时循环到最后一张。"""
        self._request_step(-1)

    @Slot()
    def refreshMarks(self):
        self._skipped = [idx for idx in self._skipped if self._mark_state(idx)]
        self._emit_current_updated()
        self.metadataChanged.emit()

    @Slot()
    def clearMark(self) -> None:  # noqa: N802
        """取消当前项的标记（保留在撤销栈里以便恢复）。"""
        if self._index < 0:
            return
        old_state = self._mark_state(self._index)
        if not old_state:
            return
        self._apply_mark("", "已取消当前标记")

    @Slot()
    def markDelete(self) -> None:  # noqa: N802
        """把当前项标记为待删除，并自动跳到下一张。"""
        self._mark_and_advance("delete", "已标记待删除")

    @Slot("QVariantList", str, result=bool)
    def markWorkspace(self, ids, state):
        if not ids or self._model.loading:
            return False
        changes = []
        rows = []
        for mid in dict.fromkeys(map(int, ids)):
            row = self._model.indexOfMediaId(mid)
            if row < 0:
                self.feedback.emit("所选照片已变化，请重新选择")
                return False
            old = self._model.markOf(row)
            if old != state:
                changes.append((mid, old))
                rows.append(row)
        if changes:
            self._model.setMarks(rows, state)
            self._undo_stack.append((changes, state))
            self.undoChanged.emit()
            self._current_cache = None
        return True

    @Slot()
    def undoWorkspace(self):
        self._undo_marks(False)

    @Slot()
    def undo(self) -> None:
        self._undo_marks(True)

    def _undo_marks(self, in_viewer):
        if not self._undo_stack:
            self.feedback.emit("没有可撤销的操作")
            return
        if self._model.loading:
            self.feedback.emit("文件夹正在加载，请稍后重试")
            return
        changes, expected = self._undo_stack[-1]
        updates = []
        for mid, old in changes:
            row = self._model.indexOfMediaId(mid)
            if row < 0 or self._model.markOf(row) != expected:
                # 核对清单等位置已修改过其中一项，不能部分回滚或覆盖新决定。
                self._undo_stack.pop()
                self.undoChanged.emit()
                self.feedback.emit("照片或标记已变化，已跳过这次撤销")
                return
            updates.append((row, old))
        self._cancel_pending_nav()
        self._model.apply_states(updates)
        self._undo_stack.pop()
        self.undoChanged.emit()
        index = self._position(updates[0][0]) if len(updates) == 1 else -1
        if index >= 0:
            self.markChanged.emit(index, updates[0][1])
        if in_viewer and index >= 0 and index != self._index:
            # 只对仍在跳过集合里的单张标记播放回程，批量操作和取消标记不参与。
            pos = bisect_left(self._skipped, index)
            if pos < len(self._skipped) and self._skipped[pos] == index:
                self.markRestored.emit(index, expected)
            self.openIndex(index)
        else:
            self.refreshMarks()
        self.feedback.emit("已撤销 %d 项标记" % len(updates))

    @Slot(str)
    def favoriteCategory(self, catId: str) -> None:  # noqa: N802
        """收藏到指定分类（动态 id），只打标记，然后自动跳到下一张。"""
        cid = str(catId or "").strip()
        if not cid:
            return
        self._mark_and_advance(encode_fav(cid),
                               "已收藏到 %s" % self.categoryName(cid))

    @Slot(int)
    def favorite(self, n: int) -> None:
        """兼容旧调用：把 0..9 映射到 ``legacyN`` 分类。"""
        try:
            value = int(n)
        except Exception:
            return
        if value < 0 or value > 9:
            return
        self.favoriteCategory("legacy%d" % value)

    @Slot(int, int, float)
    def requestImage(self, viewW: int, viewH: int, dpr: float) -> None:  # noqa: N802
        """按视口大小请求当前项大图（后台解码）。"""
        self._view_w = max(0, int(viewW))
        self._view_h = max(0, int(viewH))
        try:
            self._dpr = max(0.1, float(dpr))
        except Exception:
            self._dpr = 1.0
        if self._index < 0:
            return

        edge = self._target_edge(self._index)
        need = False
        force = False
        if self._scale_used < 0:
            # 本张图第一次请求视口：走普通解码路径（先吃磁盘缩略图缓存），
            # 不强制重解原图，否则缩略图快路径会被绕过。
            need = True
        elif self._edge_used > 0 and edge > 0:
            # 只在目标边长「变大」时重解（窗口放大 / 画质调高）。
            # 变小时不重解：当前已解好的图仍能正常显示，只是稍占内存，
            # 而重解会立刻推高 CPU，进一步拉低系统压力与自适应画质，
            # 再触发下一轮重解 —— 播放时就会持续卡顿。
            if edge > self._edge_used * EDGE_REDECODE_RATIO:
                need = True
                force = True
        if not need:
            if self._edge_used <= 0:
                self._scale_used = self._get_quality_scale()
                self._edge_used = edge
            return
        self._scale_used = self._get_quality_scale()
        self._edge_used = edge
        media_id = self._get_current_media_id()
        if media_id > 0:
            self._desired_edge[media_id] = edge
        # 视口/画质真的变大才强制按新边长重解；首次请求允许缩略图快路径。
        self._decode_index(self._index, prefetch=False, force=force)

    @Slot()
    def reloadShortcuts(self) -> None:
        """配置里的快捷键变了：刷新提示文案与分类列表。"""
        self.shortcutHintsChanged.emit()
        self.categoriesChanged.emit()

    @Slot()
    def refreshOriginalPreference(self) -> None:  # noqa: N802
        """设置「始终呈现原图」切换后立刻生效：清掉低清缓存并补解原图。"""
        value = self._get_quality_scale()
        if abs(value - self._quality) > 0.0001:
            self._quality = value
            self.qualityChanged.emit(value)
        if self._original_nav() and self._index >= 0:
            self._purge_low_quality()
            self._upgrade_current_if_needed()
            self._schedule_prefetch(self._index)

    @Slot()
    def clearSession(self) -> None:
        """进入新文件夹时调用：清空撤销栈 / finished / 解码缓存与会话代际。

        媒体列表的 mediaId 每次从 1 重新编号，若沿用旧缓存，新文件夹第 N 项
        会命中上一文件夹第 N 项的图像（串图）。因此这里必须同时清掉解码缓存、
        版本号与在途任务，并递增代际，让仍在后台运行的旧解码任务完成后被丢弃。
        """
        self._order = self._reverse = None
        self._skipped.clear()
        self._burst = 0
        self._ahead_timer.stop()
        self._generation += 1
        # 视频 HDR 标签 / 播放闸门随会话一起复位，避免切目录后残留上一目录状态
        self._hdr_timer.stop()
        self._hdr_path = ""
        self._video_displayed = False
        self._release_video_hold()
        self._set_video_hdr("")
        # 引擎通道代际同步 +1：旧会话还在排队的解码 / 预取任务出队即丢弃
        try:
            self._engine.bump_generation(self._channel)
        except Exception:
            pass
        self._index = -1
        with self._cache_lock:
            self._cache.clear()
        self._versions.clear()
        self._desired_edge.clear()
        self._inflight.clear()
        self._current_inflight.clear()
        self._retry_edge.clear()
        self._preview_ids.clear()
        self._redecode_count.clear()
        self._scale_used = -1.0
        self._edge_used = 0
        self._large_notified.clear()
        self._nav_center = -1
        self._last_nav_time = 0.0
        self._rapid_nav = False
        self._last_step_time = 0.0
        self._nav_interval = NAV_MIN_INTERVAL
        self._late_steps = 0
        self._ready_steps = 0
        self._decode_latency = 0.0
        self._nav_awaiting_ready = False
        self._nav_wait_started = 0.0
        self._cancel_pending_nav()
        try:
            self._prefetch_timer.stop()
        except Exception:
            pass
        self._set_loading(False)
        self._undo_stack.clear()
        self.undoChanged.emit()
        # mediaId 会重新编号，界面必须跟着回到「无当前项」
        self._current_cache = None
        self.currentChanged.emit(-1)
        self._emit_current_updated()
        self._set_error("")
        self._set_finished(False)

    @Slot(str, result=bool)
    def handleAction(self, name: str) -> bool:
        """统一动作入口。name 与 config.shortcuts 的键一致。"""
        action = str(name or "").strip()
        if not action:
            return False
        if action == "next":
            self.next()
            return True
        if action == "prev":
            self.prev()
            return True
        if action == "mark_delete":
            self.markDelete()
            return True
        if action == "mark_pending":
            self.markPending()
            return True
        if action == "undo":
            self.undo()
            return True
        if action == "back":
            # Esc = 退出查看器回到工作区。旧版这里置 finished=True，
            # 于是只要文件夹里有标记，就被当成「看完了」直接跳核对清单，
            # 用户根本出不来回不到网格。
            self.exitRequested.emit()
            return True
        if action.startswith("favcat_"):
            cid = action[len("favcat_"):]
            if cid:
                self.favoriteCategory(cid)
                return True
        if action.startswith("favorite_"):
            tail = action[len("favorite_"):]
            try:
                value = int(tail)
            except Exception:
                return False
            if value < 0 or value > 9:
                return False
            self.favorite(value)
            return True
        return False

    @Slot(result="QVariantMap")
    def summary(self) -> dict:
        """返回 ``{"delete": [...], "favorite": [...], "large": [...]}``。"""
        deletes: list[dict] = []
        favorites: list[dict] = []
        larges: list[dict] = []
        count = self._get_count()
        for index in range(count):
            item = self._item(index)
            if not item:
                continue
            state = self._mark_state(index)
            size = int(item.get("size", 0))
            entry = {
                "index": index,
                "mediaId": int(item.get("mediaId", 0)),
                "path": str(item.get("path", "")),
                "name": str(item.get("name", "")),
                "size": size,
                "kind": str(item.get("kind", "image")),
                "markState": state,
            }
            if self._is_large(size):
                large_entry = dict(entry)
                large_entry["isLarge"] = True
                larges.append(large_entry)
            if state == "delete":
                deletes.append(entry)
            elif state.startswith("fav"):
                fav_entry = dict(entry)
                fav_entry["target"] = self._favorite_dir_of(state)
                fav_entry["targetDir"] = fav_entry["target"]
                favorites.append(fav_entry)
        return {"delete": deletes, "favorite": favorites, "large": larges}

    @Slot(int, result=str)
    def favoriteDirName(self, n: int) -> str:  # noqa: N802
        """收藏目标文件夹名（0 -> 收藏，N -> 收藏 N）。"""
        return favorite_dir_name(n)

    @Slot(result=str)
    def imageUrl(self) -> str:
        """当前大图的 URL（image://viewer/<mediaId>?v=<version>）。"""
        media_id = self._get_current_media_id()
        if media_id <= 0:
            return ""
        return "image://%s/%d?v=%d" % (PROVIDER_ID, media_id,
                                       self._version_of(media_id))

    @Slot(int, result=str)
    def cachedUrl(self, mid):
        with self._cache_lock:
            entry = self._cache.get(mid)
            if entry is None:
                return ""
            return f"image://{PROVIDER_ID}/{mid}?v={entry['version']}"

    @Slot(int, result=str)
    def imageUrlAt(self, index: int) -> str:  # noqa: N802
        """指定索引的图片 URL（圆环邻图用）；无效索引返回空串。"""
        try:
            idx = int(index)
        except Exception:
            return ""
        count = self._get_count()
        if idx < 0 or idx >= count:
            return ""
        item = self._item(idx)
        if not item:
            return ""
        try:
            media_id = int(item.get("mediaId", 0))
        except Exception:
            media_id = 0
        if media_id <= 0:
            return ""
        return "image://%s/%d?v=%d" % (PROVIDER_ID, media_id,
                                       self._version_of(media_id))

    @Slot("QVariantList", result="QVariantList")
    def imageUrlsAt(self, indices: list) -> list:  # noqa: N802
        """批量取多个索引的图片 URL（一次跨语言调用，圆环刷新 URL 用）。"""
        out: list = []
        if not isinstance(indices, (list, tuple)):
            return out
        count = self._get_count()
        for raw in indices:
            try:
                idx = int(raw)
            except Exception:
                out.append("")
                continue
            if idx < 0 or idx >= count:
                out.append("")
                continue
            item = self._item(idx)
            try:
                media_id = int(item.get("mediaId", 0)) if item else 0
            except Exception:
                media_id = 0
            if media_id <= 0:
                out.append("")
                continue
            out.append("image://%s/%d?v=%d" % (PROVIDER_ID, media_id,
                                               self._version_of(media_id)))
        return out

    @Slot("QVariantList", result="QVariantList")
    def ringItems(self, indices: list) -> list:  # noqa: N802
        """批量取圆环卡片元信息（一次跨语言调用替代逐槽 ringItem）。"""
        out: list = []
        if not isinstance(indices, (list, tuple)):
            return out
        for raw in indices:
            try:
                idx = int(raw)
            except Exception:
                out.append({})
                continue
            out.append(self.ringItem(idx))
        return out

    @Slot(int, result="QVariantMap")
    def ringItem(self, index: int) -> dict:  # noqa: N802
        """圆环卡片元信息：index/mediaId/url/kind/width/height/animationSource。"""
        try:
            idx = int(index)
        except Exception:
            return {}
        count = self._get_count()
        if idx < 0 or idx >= count:
            return {}
        item = self._item(idx)
        if not item:
            return {}
        try:
            media_id = int(item.get("mediaId", 0))
        except Exception:
            media_id = 0
        if media_id <= 0:
            return {}
        path = str(item.get("path", ""))
        kind = str(item.get("kind", "image"))
        animation = ""
        if kind == "image" and path and is_animated_image(path):
            animation = QUrl.fromLocalFile(path).toString()
        return {
            "index": idx,
            "mediaId": media_id,
            "url": "image://%s/%d?v=%d" % (PROVIDER_ID, media_id,
                                           self._version_of(media_id)),
            "kind": kind,
            "width": int(item.get("width", 0) or 0),
            "height": int(item.get("height", 0) or 0),
            "duration": float(item.get("duration", 0.0) or 0.0),
            "animationSource": animation,
        }

    @Slot(int, int, result="QVariantList")
    def ringWindow(self, center: int, radius: int) -> list:  # noqa: N802
        """以 center 为中心、半径 radius 的圆环卡片列表（越界项忽略）。"""
        try:
            c = int(center)
            r = max(0, int(radius))
        except Exception:
            return []
        out: list = []
        for idx in range(c - r, c + r + 1):
            info = self.ringItem(idx)
            if info:
                out.append(info)
        return out

    @Slot(result="QImage")
    def currentImage(self) -> QImage:
        """当前大图的 QImage（兜底通道；未就绪时返回空图）。"""
        media_id = self._get_current_media_id()
        if media_id <= 0:
            return QImage()
        cached = self.cachedImage(media_id)
        if cached is None:
            return QImage()
        return cached

    @Slot(result="QQuickImageProvider")
    def imageProvider(self) -> "ViewerImageProvider":
        """返回图像提供器实例（由集成方注册到 engine）。"""
        return self._image_provider

    # ------------------------------------------------------------------ 内部

    def _item(self, index: int) -> dict:
        try:
            data = self._model.get(self._row(int(index)))
        except Exception:
            return {}
        return data if isinstance(data, dict) else {}

    def _mark_state(self, index: int) -> str:
        if index < 0:
            return ""
        try:
            return str(self._model.markOf(self._row(int(index))) or "")
        except Exception:
            return ""

    def _large_threshold(self) -> int:
        try:
            mb = int(getattr(self._config, "large_file_mb", 1280))
        except Exception:
            mb = 1280
        return max(1, mb) * 1024 * 1024

    def _is_large(self, size: int) -> bool:
        threshold = self._large_threshold()
        if threshold <= 0:
            return False
        return int(size) > threshold

    def _categories(self) -> list[dict]:
        """config 里的动态收藏分类列表（防御式拷贝）。"""
        try:
            cats = getattr(self._config, "favorite_categories", None)
        except Exception:
            cats = None
        if not isinstance(cats, list):
            return []
        return [dict(item) for item in cats if isinstance(item, dict)]

    def _category_of(self, cat_id: object) -> dict:
        cid = str(cat_id or "")
        for cat in self._categories():
            if str(cat.get("id", "")) == cid:
                return cat
        return {}

    @Slot(str, result=str)
    def categoryName(self, catId: str) -> str:  # noqa: N802
        """分类 id -> 分类名称（QML 直接可用）。"""
        cat = self._category_of(catId)
        name = str(cat.get("name", "")).strip()
        return name or str(catId or "")

    def _get_category_list(self) -> list:
        """分类列表（id / name / mode / 快捷键），供菜单与设置页使用。"""
        shortcuts = {}
        try:
            shortcuts = dict(getattr(self._config, "shortcuts", {}) or {})
        except Exception:
            shortcuts = {}
        out: list[dict] = []
        for cat in self._categories():
            cid = str(cat.get("id", ""))
            binding = str(shortcuts.get("favcat_" + cid, ""))
            out.append({
                "id": cid,
                "name": str(cat.get("name", "")),
                "mode": str(cat.get("mode", "move")),
                "shortcut": binding,
                "shortcutLabel": key_label(binding),
            })
        return out

    categoryList = Property("QVariantList", _get_category_list,
                            notify=categoriesChanged)

    def _favorite_dir_of(self, state: str) -> str:
        cid = parse_fav(state)
        if cid is None:
            return ""
        return self.categoryName(cid)

    def _notify_large(self, index: int) -> None:
        item = self._item(index)
        if not item:
            return
        size = int(item.get("size", 0))
        if not self._is_large(size):
            return
        media_id = int(item.get("mediaId", 0))
        if media_id in self._large_notified:
            return
        self._large_notified.add(media_id)
        self.largeFileNotice.emit(index, str(item.get("name", "")))

    def _set_finished(self, value: bool) -> None:
        value = bool(value)
        if value == self._finished:
            return
        self._finished = value
        self.finishedChanged.emit()

    @Slot()
    def markPending(self):
        if self._mark_state(self._index) == "pending":
            self.clearMark()
        else:
            self._mark_and_advance("pending", "已设为待定，暂不处理")

    def _mark_and_advance(self, new_state: str, message: str) -> None:
        """标记当前项后自动前进到下一张。

        查看器的「标记删除 / 收藏」都走这里：写完标记后直接 next()，最后
        一张则沿用 next() 的 finished 流程进入核对清单。已经是同一标记时
        也继续前进（_apply_mark 会跳过重复写入与撤销记录），避免连续审片
        时卡在先前已标记过的图片上。
        """
        index = self._index
        if index < 0 or index >= self._get_count():
            return
        # 标记前进不排队限速，但先清掉按键连翻留下的一步，避免标记后多跳一张
        self._cancel_pending_nav()
        if not self._apply_mark(new_state, message):
            return
        if self.neighbor(index, 1, 1) >= 0:
            insort(self._skipped, index)
            self.markAdvance.emit(index, str(new_state))
        if str(new_state) == "delete":
            self.deleteMarked.emit()
        self._step_now(1)

    def _apply_mark(self, new_state: str, message: str) -> bool:
        index = self._index
        if index < 0:
            return False
        old_state = self._mark_state(index)
        if old_state == new_state:
            return True
        try:
            self._model.setMark(self._row(index), new_state)
        except Exception:
            self.feedback.emit("标记失败，请重试")
            return False
        if self._mark_state(index) != new_state:
            self.feedback.emit("未保存标记，请稍后重试")
            return False
        mid = int(self._item(index)["mediaId"])
        self._undo_stack.append(([(mid, old_state)], new_state))
        self.markChanged.emit(index, new_state)
        self.undoChanged.emit()
        self._emit_current_updated()
        self._notify_large(index)
        self.feedback.emit(message)
        return True

    def _version_of(self, media_id: int) -> int:
        return int(self._versions.get(int(media_id), 0))

    def _original_edge(self, index: int, item: dict | None = None) -> int:
        if item is None:
            item = self._item(index)
        try:
            w = int(item.get("width", 0))
            h = int(item.get("height", 0))
        except Exception:
            return 0
        if w <= 0 or h <= 0:
            return 0
        return max(w, h)

    def _target_edge(self, index: int, item: dict | None = None) -> int:
        """当前视口下应有的解码边长（已夹在原始尺寸以内）。

        按「单张详情」真实显示尺寸反推目标边长：用图片自身宽高比在视口里
        fit（与 ViewerRing.fitDetailW/H 一致：宽 94%、高 90%），而不是一律
        按视口长边解码。宽屏下 4:3 / 竖幅照片能少解几十个百分点像素，
        DCT 降采样后解码、上传纹理、内存缓存全部跟着变快。
        """
        if item is None:
            item = self._item(index)
        try:
            w = int(item.get("width", 0) or 0)
            h = int(item.get("height", 0) or 0)
        except Exception:
            w = h = 0
        sw = max(0, int(self._view_w))
        sh = max(0, int(self._view_h))
        if sw > 0 and sh > 0:
            if w > 0 and h > 0:
                aspect = w / h
                dw = sw * 0.94
                dh = dw / aspect
                limit_h = sh * 0.90
                if dh > limit_h:
                    dh = limit_h
                    dw = dh * aspect
                display_px = max(dw, dh)
            else:
                # 元数据未到时保守按视口算；稍后元数据到达只会让目标变小，
                # 已解码的图清晰度仍然够，不需要回退重解。
                display_px = max(sw * 0.94, sh * 0.90)
            view_px = max(64, int(round(display_px)))
        else:
            view_px = 1280
        scale = self._get_quality_scale()
        edge = 0
        if self._original_nav():
            # 始终呈现原图：直接按「显示尺寸 × 设备像素比」全量解码，
            # 不受自适应画质压力降档影响。
            edge = int(round(view_px * self._dpr))
        elif self._perf is not None:
            try:
                edge = int(self._perf.decode_edge(view_px, self._dpr))
            except Exception:
                edge = 0
        if edge <= 0:
            edge = int(view_px * self._dpr * scale)
        edge = max(64, edge)
        original = max(w, h)
        if original > 0:
            edge = min(edge, original)
        return edge

    # -- 缓存 ----------------------------------------------------------
    def _put_cache(self, media_id: int, image: QImage, scale: float = 1.0,
                   thumb: bool = False) -> None:
        """把图解到内存 LRU（不 emit，由调用方决定何时通知 QML）。"""
        with self._cache_lock:
            self._cache[media_id] = {
                "version": int(self._versions.get(media_id, 0)),
                "image": image,
                "scale": float(scale),
                "edge": int(max(image.width(), image.height())),
                "thumb": bool(thumb),
            }
            self._cache.move_to_end(media_id)
            self._evict_cache()

    def _disk_thumb(self, path: str, edge: int,
                    variant: str = "") -> QImage | None:
        """从磁盘缩略图缓存取一张最接近目标边长的图（可能低清）。"""
        cache = self._thumb_cache
        if cache is None:
            return None
        getter = getattr(cache, "get_closest", None)
        if not callable(getter):
            return None
        try:
            return getter(path, int(edge), variant or "")
        except Exception:
            return None

    def _memory_thumb(self, path: str) -> QImage | None:
        """查工作区网格缩略图的内存 LRU（纯内存，不读盘不解码）。"""
        try:
            getter = getattr(self._model, "peekRawThumb", None)
            if not callable(getter):
                return None
            image = getter(str(path))
            if isinstance(image, QImage) and not image.isNull():
                return image
        except Exception:
            pass
        return None

    @staticmethod
    def _entry_edge(entry: Any) -> int:
        """缓存条目的实际最长边像素。"""
        if not isinstance(entry, dict):
            return 0
        image = entry.get("image")
        if isinstance(image, QImage) and not image.isNull():
            return int(max(image.width(), image.height()))
        return 0

    def _entry_original_ready(self, entry: Any, edge: int) -> bool:
        """原图模式下，缓存条目是否足够清晰、可以直接呈现。"""
        if not isinstance(entry, dict) or bool(entry.get("thumb")):
            return False
        cached_edge = self._entry_edge(entry)
        if cached_edge <= 0:
            return False
        return edge <= 0 or cached_edge >= int(edge * ORIGINAL_EDGE_MIN_RATIO)

    def _purge_low_quality(self) -> None:
        """原图模式开启 / 生效时清掉所有低清缓存（缩略图 / 低清预览 / 旧降档图）。

        清掉后同步推进版本并广播 imageChanged：QML 里旧 URL 及其已缓存的
        低清纹理立即失效，不会在翻页瞬间再闪一下糊图；当前图与邻图随后
        按目标边长重解原图。
        """
        with self._cache_lock:
            items = list(self._cache.items())
        dropped: list[tuple[int, int]] = []
        for media_id, entry in items:
            edge = self._entry_edge(entry)
            drop = bool(entry.get("thumb")) or edge <= 0
            if not drop:
                index = self._index_of_media_id(media_id)
                if index >= 0:
                    target = self._target_edge(index)
                    if target > 0 and edge < int(target * ORIGINAL_EDGE_MIN_RATIO):
                        drop = True
            if not drop:
                continue
            with self._cache_lock:
                if self._cache.get(media_id) is not entry:
                    continue
                self._cache.pop(media_id, None)
                new_version = int(self._versions.get(media_id, 0)) + 1
                self._versions[media_id] = new_version
            dropped.append((media_id, new_version))
        for media_id, new_version in dropped:
            self.imageChanged.emit(media_id, new_version)

    def _store_thumb_now(self, media_id: int, image: QImage,
                         scale: float | None = None) -> int:
        """把内存缩略图直接写入查看器缓存（thumb=True），推进版本并返回版本号。"""
        with self._cache_lock:
            new_version = int(self._versions.get(int(media_id), 0)) + 1
            self._versions[int(media_id)] = new_version
            self._cache[int(media_id)] = {
                "version": new_version,
                "image": image,
                "scale": float(scale if scale is not None else self._get_quality_scale()),
                "edge": int(max(image.width(), image.height())),
                "thumb": True,
            }
            self._cache.move_to_end(int(media_id))
            self._evict_cache()
        return new_version

    def should_decode(self, media_id: int, force: bool = False,
                      prefetch: bool = False) -> bool:
        """该 mediaId 是否仍值得解码。

        * 非预取任务（当前图 / 强制重解）：只在它仍是当前浏览项时才解码；
          快速翻页后遗留的旧当前图任务直接放弃，不浪费线程。
        * 预取任务：在当前浏览中心邻域内、且尚未缓存时才解码；
          force 时忽略缓存。
        """
        try:
            mid = int(media_id)
        except Exception:
            return False
        if not force:
            with self._cache_lock:
                entry = self._cache.get(mid)
            # 缓存里只是连翻时的低清缩略图（thumb=True）时仍允许解码升级；
            # 只有真正的高清真图才算「不必再解」。
            if entry is not None:
                if self._original_nav():
                    hint = self._index_of_media_id(mid)
                    want = self._target_edge(hint) if hint >= 0 else 0
                    if self._entry_original_ready(entry, want):
                        return False
                elif not bool(entry.get("thumb")):
                    return False
        index = self._index_of_media_id(mid)
        if index < 0:
            return False
        center = self._nav_center
        if not prefetch:
            # 高速连翻时当前图很快变成邻图：±2 以内仍值得解出来，
            # 这样预览帧能及时出现在圆环里，不会一路都是透明占位。
            return center < 0 or abs(self._distance(index, center)) <= 2
        if center < 0:
            return True
        distance = self._distance(index, center) * self._direction
        return abs(distance) <= PREFETCH_AHEAD + 1 or (self._is_rapid_nav() and 0 < distance <= 8)

    def cachedImage(self, media_id: int) -> QImage | None:  # noqa: N802
        """同步取缓存里的 QImage（供图像提供器线程安全使用，绝不阻塞）。"""
        key = int(media_id)
        with self._cache_lock:
            entry = self._cache.get(key)
            if entry is None:
                return None
            self._cache.move_to_end(key)
            image = entry.get("image")
            thumb = bool(entry.get("thumb"))
        # 原图模式：缩略图 / 连翻预览绝不交给 QML 绘制（即使旧 URL 仍被引用）。
        if thumb and self._original_nav():
            return None
        if isinstance(image, QImage) and not image.isNull():
            return image
        return None

    def ensureDecoded(self, media_id: int) -> None:  # noqa: N802
        """确保某张图正在解码（供图像提供器在未命中时调用）。

        * 当前图：走正常当前图解码。
        * 邻图（当前 ±RING_NEIGHBOR_RADIUS 以内）：先同步吃磁盘缩略图缓存
          （一有就入内存缓存、版本 +1、发 imageChanged，圆环邻图立刻有画面），
          命中后不再立刻全尺寸解码；没有缩略图才排进预取池低优先级解码。
        * 邻域以外的请求直接忽略，避免圆环边缘槽一次把整圈都解出来。
        """
        media_id = int(media_id)
        if media_id <= 0:
            return
        index = self._index_of_media_id(media_id)
        with self._cache_lock:
            cached_entry = self._cache.get(media_id)
        if cached_entry is not None:
            if not self._original_nav():
                return
            want = self._target_edge(index) if index >= 0 else 0
            if self._entry_original_ready(cached_entry, want):
                return
        if media_id in self._inflight:
            return
        if index < 0:
            return
        if index == self._index:
            self._decode_index(index, prefetch=False)
            return
        # 只服务当前索引附近的邻图
        if self._index < 0 or abs(self._distance(index, self._index)) > RING_NEIGHBOR_RADIUS:
            return
        # 关键：这里不再在 UI 线程同步读磁盘缩略图（那会在切图瞬间卡一帧）。
        # 统一交给后台解码任务：先在工作线程读缩略图发 thumbReady 打底，
        # 再解高清覆盖。
        self._decode_index(index, prefetch=True)

    @Slot(int)
    def _on_provider_request(self, media_id: int) -> None:
        """图像提供器未命中回调（已排队回主线程执行）。"""
        self.ensureDecoded(media_id)

    def _index_of_media_id(self, media_id: int) -> int:
        try:
            return self._position(int(self._model.indexOfMediaId(int(media_id))))
        except Exception:
            pass
        count = self._get_count()
        for i in range(count):
            item = self._item(i)
            if int(item.get("mediaId", 0)) == int(media_id):
                return i
        return -1

    # -- 解码 ----------------------------------------------------------
    def _is_rapid_nav(self) -> bool:
        """最近一小段时间内翻过页（高速连翻中）。"""
        return (self._rapid_nav
                and (time.monotonic() - self._last_nav_time) < RAPID_NAV_SECONDS)

    def _decode_index(self, index: int, prefetch: bool, force: bool = False) -> None:
        item = self._item(index)
        if not item:
            return
        media_id = int(item.get("mediaId", 0))
        path = str(item.get("path", ""))
        kind = str(item.get("kind", "image"))
        if media_id <= 0 or not path:
            return
        if kind == "video" and not prefetch and self._video_displayed:
            # 当前视频已交给 QML MediaPlayer（硬解）显示：不再用 OpenCV 软解
            # 首帧，避免 4K60 高码率视频起播瞬间被软解抢走 CPU。
            self._set_loading(False)
            return
        edge = self._target_edge(index, item)
        # _desired_edge 是请求时记下的边长；元数据可能那时还没到（未夹取），
        # 这里再按「当前视口 + 原始尺寸」夹一次，保证绝不放大解码。
        wanted = self._desired_edge.get(media_id)
        if wanted is not None and 0 < int(wanted) < edge:
            edge = int(wanted)
        if media_id in self._inflight:
            if force:
                # 已有任务在途：记下这次要求的边长，等它完成后补解一次，
                # 否则视口放大后会一直用旧的低清图。
                self._retry_edge[media_id] = edge
            return

        original_nav = self._original_nav()
        with self._cache_lock:
            entry = self._cache.get(media_id)
        if not prefetch and not force and entry is not None:
            cached_edge = self._entry_edge(entry)
            if original_nav:
                # 「始终呈现原图」：只接受足够清晰的原图缓存。
                # 任何缩略图 / 连翻预览 / 旧自适应降档图都绝不呈现：立即
                # 作废旧 URL 并直接按目标边长重解，不等待静默定时器。
                if self._entry_original_ready(entry, edge):
                    self.imageChanged.emit(media_id, int(entry.get("version", 0)))
                    if media_id == self._get_current_media_id():
                        self._set_loading(False)
                    self._schedule_prefetch(index)
                    return
                with self._cache_lock:
                    if self._cache.get(media_id) is entry:
                        self._cache.pop(media_id, None)
                        new_version = int(self._versions.get(media_id, 0)) + 1
                        self._versions[media_id] = new_version
                    else:
                        new_version = 0
                if new_version:
                    self.imageChanged.emit(media_id, new_version)
                entry = None
            else:
                original = self._original_edge(index, item)
                # 缓存里只有远小于当前视口的旧图（窗口放大 / 画质调高，或只是
                # 缩略图）：先继续显示它，同时后台补解高清，不要停在这张低清图上。
                upgrade = (cached_edge > 0
                           and edge > cached_edge * EDGE_REDECODE_RATIO
                           and (original > 0 or bool(entry.get("thumb"))))
                self.imageChanged.emit(media_id, int(entry.get("version", 0)))
                if not upgrade:
                    if media_id == self._get_current_media_id():
                        self._set_loading(False)
                    self._schedule_prefetch(index)
                    return
                # 慢速切换也先保留已有缩略图 / 低清图，等动画停稳（静默定时器
                # 后）再后台补高清：避免在圆环移动过程中重载纹理掉帧。
                if media_id == self._get_current_media_id():
                    self._set_loading(False)
                if not self._prefetch_timer.isActive():
                    self._prefetch_timer.start()
                return

        # 「高速预览快通道」：高速连翻（或连翻期间的预取）只用小边长预览：
        #   * 磁盘缩略图缓存命中 → 直接返回缩略图（见 _DecodeTask）；
        #   * 没命中 → 也只解一张 ≤RAPID_PREVIEW_EDGE 的小图，停手后再补全尺寸。
        # 关键是别让连翻每一步都往线程池塞一张要解几十毫秒的中等图，
        # 否则请求越排越多，界面就会整屏空白。
        # 「始终呈现原图」（默认）下禁用该快通道：连翻也直接解码原图。
        rapid_preview = (not force) and (not original_nav) and self._is_rapid_nav()
        # 内存直供快通道：高速连翻时若工作区网格缩略图已在内存 LRU 里，
        # 直接落地成 thumb=True 的预览帧，不提交解码任务（零磁盘 IO / 零解码）。
        if rapid_preview:
            mem = self._memory_thumb(path)
            if isinstance(mem, QImage) and not mem.isNull():
                with self._cache_lock:
                    cur_entry = self._cache.get(media_id)
                cur_edge = 0
                cur_thumb = True
                if cur_entry is not None:
                    cur_thumb = bool(cur_entry.get("thumb"))
                    ci = cur_entry.get("image")
                    if isinstance(ci, QImage) and not ci.isNull():
                        cur_edge = int(max(ci.width(), ci.height()))
                if cur_entry is not None and not cur_thumb:
                    # 已有高清缓存：绝不覆写成低清缩略图
                    if not prefetch and media_id == self._get_current_media_id():
                        self._set_loading(False)
                    return
                mem_edge = int(max(mem.width(), mem.height()))
                if cur_entry is None or cur_edge < mem_edge:
                    new_version = self._store_thumb_now(media_id, mem)
                    self.imageChanged.emit(media_id, new_version)
                if not prefetch and media_id == self._get_current_media_id():
                    self._set_loading(False)
                    self._note_current_ready(media_id)
                    if not self._prefetch_timer.isActive():
                        self._prefetch_timer.start()
                return
        edge_decode = edge
        preview_mode = False
        if rapid_preview:
            reduced = max(MIN_PREVIEW_EDGE,
                          min(RAPID_PREVIEW_EDGE, int(edge * PREVIEW_EDGE_FACTOR)))
            if reduced < edge:
                edge_decode = reduced
            preview_mode = True

        scale = self._get_quality_scale()
        version = self._versions.get(media_id, 0) + 1
        self._versions[media_id] = version
        self._inflight.add(media_id)
        if not prefetch:
            self._current_inflight.add(media_id)
        if preview_mode:
            self._preview_ids.add(media_id)
        else:
            self._preview_ids.discard(media_id)
        if not prefetch and media_id == self._get_current_media_id():
            self._set_loading(True)
        # 当前图 / 连翻预览走 P0（高优先级），预取走 P2（限 1 路）：
        # 引擎给 P0 预留了空闲工人，快速切换时当前图永远不会排在预取或
        # 缩略图任务后面；同一 mediaId 的在途任务按 key 去重。
        lane = Priority.PREFETCH if prefetch else Priority.CURRENT
        if rapid_preview and not prefetch:
            lane = Priority.CURRENT

        def _on_engine_drop(mid=media_id, gen=self._generation,
                            pref=prefetch) -> None:
            """任务还在排队就被引擎作废（切目录 / 取消）：必须回报 skipped，
            否则 _inflight 永远留着该 mediaId，之后这张图一直被当成在解码。"""
            try:
                self._signals.skipped.emit(int(mid), int(gen))
            except Exception:
                pass

        self._engine.submit(
            _decode_job,
            self._signals, media_id, path, kind, edge_decode,
            version, scale, self._generation, self, force, prefetch,
            rapid_preview, original_nav,
            lane=int(lane),
            order=0.0 if not prefetch else abs(1),
            key=("viewer", id(self), int(media_id)),
            channel=self._channel,
            on_drop=_on_engine_drop,
            on_error=lambda exc, mid=media_id, p=path, gen=self._generation:
                self._signals.failed.emit(int(mid), str(p), int(gen)),
            name="decode" if not prefetch else "prefetch",
        )

    def _set_loading(self, value: bool) -> None:
        value = bool(value)
        if value == self._loading:
            return
        self._loading = value
        self.loadingChanged.emit()

    def _set_error(self, value: str) -> None:
        value = str(value or "")
        if value == self._error_text:
            return
        self._error_text = value
        self.errorChanged.emit()

    @Slot()
    def _poll_quality(self) -> None:
        value = self._get_quality_scale()
        if abs(value - self._quality) > 0.001:
            self._quality = value
            self.qualityChanged.emit(value)
            # 画质变化可能需要重新解码当前图
            self.requestImage(self._view_w, self._view_h, self._dpr)

    @Slot(int, int, object, int)
    def _on_thumb_ready(self, media_id: int, version: int, image: object,
                        generation: int = 0) -> None:
        """后台线程读出的磁盘缩略图落地：先打底显示，之后高清会覆盖。"""
        media_id = int(media_id)
        if int(generation) != int(self._generation):
            return
        if not isinstance(image, QImage) or image.isNull():
            return
        # 原图模式下缩略图回传一律忽略（切换设置前遗留的后台任务可能还会到达）。
        if self._original_nav():
            return
        index = self._index_of_media_id(media_id)
        if index < 0 or self._index < 0 or abs(self._distance(index, self._index)) > RING_NEIGHBOR_RADIUS:
            return
        with self._cache_lock:
            existing = self._cache.get(media_id)
            if existing is not None and not bool(existing.get("thumb")):
                return
            entry = self._cache.get(media_id)
            if (entry is not None
                    and int(entry.get("edge", 0)) >= max(image.width(), image.height())
                    and bool(entry.get("thumb"))):
                return
            self._versions[media_id] = int(self._versions.get(media_id, 0)) + 1
            new_version = int(self._versions[media_id])
            self._cache[media_id] = {
                "version": new_version,
                "image": image,
                "scale": self._get_quality_scale(),
                "edge": int(max(image.width(), image.height())),
                "thumb": True,
            }
            self._cache.move_to_end(media_id)
            self._evict_cache()
        self.imageChanged.emit(media_id, new_version)
        if media_id == self._get_current_media_id():
            self._set_loading(False)
            self._note_current_ready(media_id)

    @Slot(int, int, object, float, int)
    def _on_decode_done(self, media_id: int, version: int, image: object,
                        scale: float, generation: int = 0) -> None:
        media_id = int(media_id)
        self._inflight.discard(media_id)
        self._current_inflight.discard(media_id)
        is_preview = media_id in self._preview_ids
        self._preview_ids.discard(media_id)
        # 过期任务（用户已切到别的文件夹）：丢弃，绝不写进新会话的缓存
        if int(generation) != int(self._generation):
            return
        if not isinstance(image, QImage) or image.isNull():
            self._on_decode_failed(media_id, "", int(generation))
            return
        original_nav = self._original_nav()
        index = self._index_of_media_id(media_id)
        if original_nav and index >= 0:
            actual = int(max(image.width(), image.height()))
            desired = self._target_edge(index)
            low = bool(is_preview) or (
                desired > 0 and actual < int(desired * ORIGINAL_EDGE_MIN_RATIO))
            retry_count = int(self._redecode_count.get(media_id, 0))
            if low and (retry_count < 2 or is_preview):
                # 原图模式绝不接受低清结果（切换设置前遗留的预览任务 /
                # 旧自适应降档任务 / 缩略图打底）：不写入缓存，作废旧 URL，
                # 立刻按目标边长重解原图。
                with self._cache_lock:
                    existing = self._cache.get(media_id)
                    existing_ok = (existing is not None
                                   and self._entry_original_ready(existing, desired))
                    if existing_ok:
                        new_version = 0
                    else:
                        self._cache.pop(media_id, None)
                        new_version = int(self._versions.get(media_id, 0)) + 1
                        self._versions[media_id] = new_version
                if new_version:
                    self.imageChanged.emit(media_id, new_version)
                if media_id == self._get_current_media_id():
                    self._set_loading(True)
                self._redecode_count[media_id] = retry_count + 1
                self._decode_index(index, prefetch=False, force=True)
                return
            if low:
                # 重解多次仍达不到目标：若缓存里已有清晰原图，保留它不覆盖。
                with self._cache_lock:
                    existing = self._cache.get(media_id)
                    existing_ok = (existing is not None
                                   and self._entry_original_ready(existing, desired))
                if existing_ok:
                    if media_id == self._get_current_media_id():
                        self._set_loading(False)
                    return
        with self._cache_lock:
            # 缩略图阶段可能已经推进过版本号（thumbReady），这里在当前版本
            # 基础上再 +1，保证 QML 的 Image URL 一定变化并重载成高清。
            new_version = int(self._versions.get(media_id, 0)) + 1
            self._versions[media_id] = new_version
            self._cache[media_id] = {
                "version": new_version,
                "image": image,
                "scale": float(scale),
                "edge": int(max(image.width(), image.height())),
                # 高速连翻时的低清预览等同缩略图：停手后要补全尺寸
                "thumb": bool(is_preview),
            }
            self._cache.move_to_end(media_id)
            self._evict_cache()
        # 关键：让 imageUrl() 的版本号发生变化，QML 的 Image 才会重新向提供器
        # 取图。否则图解码完成后 URL 没变，Image 会一直停在占位图上。
        self.imageChanged.emit(media_id, new_version)
        if media_id == self._get_current_media_id():
            self._set_loading(False)
            self._set_error("")
            self._note_current_ready(media_id)
        index = self._index_of_media_id(media_id)
        if index >= 0:
            # 只在「刚解完的是当前项」时才调度预取。
            # 否则每张预取图解码完成后都会以自己为锚点再预取一圈，
            # 层层扩散下去会把整个文件夹逐张解码一遍，CPU 长期打满、
            # 翻页时反而更卡。用户真正翻到某张时，openIndex 会重新调度。
            if media_id == self._get_current_media_id():
                self._schedule_prefetch(index)
            if is_preview and not original_nav:
                # 高速连翻时的低清预览：不立刻重解，停手后由定时器补全尺寸
                if not self._prefetch_timer.isActive():
                    self._prefetch_timer.start()
                return
            # 只有「确实需要更高清」时才重解，且最多重解 2 次。
            # 元数据是异步到达的（列表刚 listed 时 width/height 都是 0），
            # 此时 desired 只是视口边长、图片本身可能更小，旧逻辑会无限
            # force 重解；加上 original 判定与次数上限后就不会再打转。
            #
            # 注意：不再因为「解出来的图比目标偏大」而重解。
            # quality_scale 会随系统压力波动，desired 跟着变；一旦画质
            # 下调，已解好的图就被判成「偏大」→ 强制重解 → CPU 更忙 →
            # 压力更大 → 画质再降，形成正反馈，播放时持续卡顿。
            # 偏大的代价只是多占缓存内存，而缓存有 LRU 上限兜底。
            desired = self._target_edge(index)
            actual = int(max(image.width(), image.height()))
            original = self._original_edge(index)
            need_more = actual < desired and original > 0 and desired <= original
            # 在途期间收到的强制解码请求：本次结果落地后补解一次
            retry_edge = self._retry_edge.pop(media_id, None)
            retry_stale = (
                retry_edge is not None
                and abs(int(retry_edge) - actual)
                > max(4, int(int(retry_edge) * 0.04))
            )
            if need_more or retry_stale:
                count = int(self._redecode_count.get(media_id, 0))
                if count < 2:
                    self._redecode_count[media_id] = count + 1
                    self._decode_index(index, prefetch=False, force=True)

    @Slot(int, str, int)
    def _on_decode_failed(self, media_id: int, path: str,
                          generation: int = 0) -> None:
        media_id = int(media_id)
        self._inflight.discard(media_id)
        self._current_inflight.discard(media_id)
        self._preview_ids.discard(media_id)
        if int(generation) != int(self._generation):
            return
        if media_id != self._get_current_media_id():
            return
        self._set_loading(False)
        # 坏图不再算「还在等首帧」，避免每次翻过坏图都把限速越拉越慢
        self._nav_awaiting_ready = False
        item = self._item(self._index)
        name = str(item.get("name", "")) if item else ""
        self._set_error("无法解码：%s" % (name or os.path.basename(str(path))))
        self.feedback.emit(self._error_text)

    @Slot(int, int)
    def _on_decode_skipped(self, media_id: int, generation: int = 0) -> None:
        """任务主动放弃：归还 _inflight，必要时补一次解码，绝不让 loading 卡死。"""
        media_id = int(media_id)
        self._inflight.discard(media_id)
        self._current_inflight.discard(media_id)
        self._preview_ids.discard(media_id)
        if int(generation) != int(self._generation):
            return
        if media_id != self._get_current_media_id():
            return
        with self._cache_lock:
            cached = media_id in self._cache
        if cached:
            self._set_loading(False)
            return
        index = self._index_of_media_id(media_id)
        if index >= 0:
            # 不是因为缓存而跳过（例如列表刚刷新、邻域判定暂不成立）：补解一次
            self._decode_index(index, prefetch=False)
        else:
            self._set_loading(False)

    def _evict_cache(self) -> None:
        """按总字节预算 LRU 淘汰（始终保留当前正在看的图）。"""
        current = self._get_current_media_id()

        def nbytes(entry: Any) -> int:
            img = entry.get("image") if isinstance(entry, dict) else None
            try:
                return int(img.sizeInBytes()) if isinstance(img, QImage) else 0
            except Exception:
                return 0

        with self._cache_lock:
            total = 0
            for entry in self._cache.values():
                total += nbytes(entry)
            while self._cache and (total > CACHE_BYTE_BUDGET
                                   or len(self._cache) > CACHE_ITEM_HARD_LIMIT):
                victim = None
                for key in self._cache.keys():
                    if key != current:
                        victim = key
                        break
                if victim is None:
                    break  # 只剩当前图：预算再紧也不淘汰正在看的
                entry = self._cache.pop(victim, None)
                total -= nbytes(entry)

    def _prefetch_previews(self):
        if not self._is_rapid_nav() or self._index < 0:
            return
        # 高速时只补顺向预览，限制在途请求，反向时旧任务出队即失效。
        target = self._index
        for _ in range(8 if self._burst >= 3 else 6):
            if len(self._inflight) >= 5:
                break
            target = self.neighbor(target, self._direction, 1)
            if target < 0:
                break
            mid = self._item(target).get("mediaId")
            with self._cache_lock:
                if mid in self._cache or mid in self._inflight:
                    continue
            self._decode_index(target, prefetch=True)

    def _schedule_prefetch(self, index: int) -> None:
        """推测式预取：后 3 张 + 前 2 张。

        连续翻页 / 连删期间先不启动：此时解出来的预取图马上就会过期，
        只会和当前图抢 CPU。等操作停下来一小会儿后由定时器补上。
        """
        if time.monotonic() - self._last_nav_time < PREFETCH_QUIET_SECONDS:
            if not self._prefetch_timer.isActive():
                self._prefetch_timer.start()
            return
        count = self._get_count()
        offsets = list(range(1, PREFETCH_AHEAD + 1)) + list(
            range(-1, -PREFETCH_BEHIND - 1, -1))
        for offset in offsets:
            target = self.neighbor(index, 1 if offset > 0 else -1, abs(offset))
            if target < 0 or target >= count:
                continue
            item = self._item(target)
            if not item:
                continue
            media_id = int(item.get("mediaId", 0))
            with self._cache_lock:
                entry = self._cache.get(media_id)
            # 只有已经缓存「高清」才跳过；若缓存里只是连翻时的低清缩略图，
            # 停手后仍要排进预取池升级，否则旁边的图会一直糊着。
            if self._original_nav():
                in_cache = (entry is not None and self._entry_original_ready(
                    entry, self._target_edge(target)))
            else:
                in_cache = entry is not None and not bool(entry.get("thumb"))
            if in_cache or media_id in self._inflight:
                continue
            self._decode_index(target, prefetch=True)

    @Slot()
    def _on_prefetch_timer(self) -> None:
        """连续翻页停下来后：先把当前图补到全尺寸，再补一次预取。"""
        if self._index < 0 or self._index != self._nav_center:
            return
        if time.monotonic() - self._last_nav_time < PREFETCH_QUIET_SECONDS:
            # 还在快速连翻：再等等，别在翻页途中抢 CPU 解全尺寸
            self._prefetch_timer.start()
            return
        self._upgrade_current_if_needed()
        self._schedule_prefetch(self._index)

    def _upgrade_current_if_needed(self) -> None:
        """停手后把当前图的缩略图 / 低清预览补成全尺寸。"""
        index = self._index
        if index < 0:
            return
        item = self._item(index)
        if not item:
            return
        media_id = int(item.get("mediaId", 0))
        if media_id <= 0:
            return
        with self._cache_lock:
            entry = self._cache.get(media_id)
        if entry is None:
            self._decode_index(index, prefetch=False)
            return
        if media_id in self._inflight:
            # 在途任务完成后会自动补解（_retry_edge 机制）
            self._decode_index(index, prefetch=False, force=True)
            return
        image = entry.get("image")
        cached_edge = 0
        if isinstance(image, QImage) and not image.isNull():
            cached_edge = int(max(image.width(), image.height()))
        target = self._target_edge(index)
        original = self._original_edge(index)
        original_nav = self._original_nav()
        # 原图模式：只要缓存是缩略图 / 旧降档图（边长低于目标）就补解原图。
        force_original = original_nav and (
            bool(entry.get("thumb"))
            or (cached_edge > 0
                and cached_edge < int(target * ORIGINAL_EDGE_MIN_RATIO)))
        need = (force_original or bool(entry.get("thumb"))
                or media_id in self._preview_ids)
        if (not need and cached_edge > 0 and original > 0
                and target > cached_edge * EDGE_REDECODE_RATIO
                and target <= original):
            need = True
        if need and (target > cached_edge or force_original):
            self._redecode_count[media_id] = 0
            self._decode_index(index, prefetch=False, force=True)
