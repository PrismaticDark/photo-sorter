"""AI 智能审片桥接层。

职责
----
* 管理多套 AI 模型配置（厂商 / Base URL / Key / 模型名 / 系统提示词），
  持久化在 ``~/.photo_viewer/ai_configs.json``；API Key 只存本地、不打日志。
* 批量审片：并发队列 + 暂停 / 继续 / 取消 + 实时进度。
* 结果按 ``路径 + mtime + 大小`` 做 key 持久化，切文件夹 / 重启后可复用。
* 给 QML 暴露 ``results``（路径 -> 等级），用于缩略图边框与查看器建议。
* 支持按绿 / 蓝 / 红筛选，并把某档结果批量确认到收藏分类（只打标记，
  实际移动 / 复制仍走既有核对清单流水线，绝不直接删原文件）。
"""

from __future__ import annotations

import hashlib
import json
import os
from app.core.pipeline import move_unique
import threading
import time
from pathlib import Path
from typing import Any
from urllib.parse import quote, unquote

from PySide6.QtCore import (
    Property,
    QObject,
    QRunnable,
    Qt,
    QThreadPool,
    QTimer,
    Signal,
    Slot,
)
from PySide6.QtGui import QImage
from PySide6.QtQuick import QQuickImageProvider

from app.core.ai_client import (
    DEFAULT_SYSTEM_PROMPT,
    LEVEL_LABELS,
    LEVELS,
    AiConfig,
    _ensure_safe_url,
    analyze_image,
    fetch_models,
    friendly_error_hint,
    is_fatal_config_error,
)
from app.core.media import RAW_EXTS
from app.core.photo_analysis import (
    cluster_bursts,
    detect_closed_eyes,
    detect_faces,
    dhash,
    exif_shot_time,
    face_analysis,
    grid_signature,
    hist_signature,
    load_preview,
    objective_score,
    pair_raw_jpg,
    pick_topk,
    raw_twin_of,
)

DATA_DIR = Path.home() / ".photo_viewer"
CONFIGS_FILE = DATA_DIR / "ai_configs.json"
RESULTS_FILE = DATA_DIR / "ai_review.json"
REJECT_LOG_FILE = DATA_DIR / "ai_reject_log.json"

#: 被判定为建议删除的配对文件统一移入该子目录
REJECT_DIR_NAME = "_Rejected"
#: 相近照片归档根目录名（在当前文件夹下创建，每组再建一个子文件夹）
SIMILAR_DIR_NAME = "相似照片"
#: 相近照片归档分组：同一场景的合并窗口（秒）与单组最大张数。
#: 窗口取 180 秒是因为「同一场比赛隔两分钟再拍一张」仍然属于同一组；
#: 能不能真的并进去还要场景相似度点头，不会无脑合并。
SIMILAR_MAX_GAP = 180.0
SIMILAR_MAX_GROUP = 16
#: 只有连拍 / 相近照片达到这个张数才归为一类；2~4 张的相似照片保持独立，不归类
SIMILAR_MIN_GROUP = 5
#: 送 VLM 前的连拍压缩：只压缩真正连续的抢拍，避免漏掉不同场景的好片
BURST_MAX_GAP = 6.0
BURST_MAX_GROUP = 8
BURST_MIN_GROUP = SIMILAR_MIN_GROUP
BURST_TIERS = ((2.0, 0.30), (6.0, 0.48))
#: 云端关闭时的本地定级阈值（低于此分只提示，不判红）
LOCAL_LOW_SCORE = 45.0
#: 每组连拍最多送 VLM 的张数
BURST_TOP_K = 3

#: 并发审片数（控制内存与 API 压力）。默认 4：云端是网络等待，
#: 2 路时一条请求卡住整轮就白等一半时间；4 路基本能打满家用带宽。
MAX_CONCURRENT = 4
#: 云端 VLM 并发上限。云端是网络 IO 等待，不是本地 CPU，抬高主要是为了
#: 打满带宽（每张图几秒的往返，串行跑 100 张要等很久）。
VLM_MAX_CONCURRENCY = 12
#: 新配置默认填的视觉模型（OpenAI 兼容接口通用，用户可改）
DEFAULT_MODEL = "gpt-4o-mini"
#: 排序：优（蓝）-> 中（绿）-> 差（红）
_LEVEL_ORDER = {"blue": 0, "green": 1, "red": 2}


def _stamp(path):
    try:
        st = os.stat(path)
        return [st.st_size, st.st_mtime_ns, st.st_dev, st.st_ino]
    except (OSError, ValueError, TypeError):
        return None


def _current(item):
    if not item:
        return False
    stamp = _stamp(item.get("path", ""))
    return bool(stamp and stamp == item.get("stamp") and
                stamp[:2] == [item.get("size"), item.get("mtime")])


def _key_for(path: str) -> str:
    """结果缓存 key：路径 + mtime + 大小。"""
    try:
        st = os.stat(path)
        mtime = int(st.st_mtime_ns)
        size = int(st.st_size)
    except OSError:
        mtime, size = 0, 0
    raw = "%s|%d|%d" % (os.path.normcase(os.path.abspath(str(path))), mtime, size)
    return hashlib.sha1(raw.encode("utf-8", "replace")).hexdigest()[:24]


def _load_json(path: Path, default: Any) -> Any:
    """读取 JSON；文件不存在返回 default，**内容损坏时先备份再返回 default**。

    以前「文件损坏」和「文件不存在」都当空，下一次保存会用默认配置覆盖原文件，
    用户的配置和 API Key 全丢。这里把损坏的文件改名成 ``.broken-<时间>.bak``
    保留现场。
    """
    try:
        return json.loads(path.read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        return default
    except Exception:
        try:
            if path.exists():
                backup = path.with_name(
                    "%s.broken-%d.bak" % (path.name, int(time.time())))
                path.replace(backup)
        except Exception:
            pass
        return default


# ---------------------------------------------------------------- Key 本地加密
#: 配置文件里 Key 的字段名（DPAPI 加密后的 base64）
_KEY_FIELD = "api_key_dpapi"


def _dpapi(data: bytes, protect: bool) -> bytes:
    """调用 Windows DPAPI 加解密（当前用户绑定）；非 Windows 抛异常。"""
    import ctypes
    from ctypes import wintypes

    class _Blob(ctypes.Structure):
        _fields_ = [("cbData", wintypes.DWORD),
                    ("pbData", ctypes.POINTER(ctypes.c_char))]

    def _blob(payload: bytes) -> tuple[_Blob, Any]:
        buf = ctypes.create_string_buffer(payload, len(payload))
        return _Blob(len(payload), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char))), buf

    src, _keep = _blob(data)
    out = _Blob()
    fn = (ctypes.windll.crypt32.CryptProtectData if protect
          else ctypes.windll.crypt32.CryptUnprotectData)
    if protect:
        ok = fn(ctypes.byref(src), None, None, None, None, 0, ctypes.byref(out))
    else:
        ok = fn(ctypes.byref(src), None, None, None, None, 0, ctypes.byref(out))
    if not ok:
        raise OSError("DPAPI 调用失败")
    try:
        return ctypes.string_at(out.pbData, out.cbData)
    finally:
        ctypes.windll.kernel32.LocalFree(out.pbData)


def _protect_key(key: str) -> str:
    """把明文 Key 变成 ``dpapi:<base64>``；不可用时抛异常由调用方兜底。"""
    import base64 as _b64

    raw = str(key or "")
    if not raw:
        return ""
    return "dpapi:" + _b64.b64encode(_dpapi(raw.encode("utf-8"), True)).decode("ascii")


def _unprotect_key(token: str) -> str:
    import base64 as _b64

    text = str(token or "")
    if not text.startswith("dpapi:"):
        return ""
    return _dpapi(_b64.b64decode(text[len("dpapi:"):]), False).decode("utf-8")


class _ReviewTask(QRunnable):
    """审片工作线程：不断从桥接队列取路径，直到取完、取消或换了一轮任务。"""

    def __init__(self, bridge: "AiBridge", token: int) -> None:
        super().__init__()
        self._bridge = bridge
        self._token = int(token)

    def run(self) -> None:  # pragma: no cover - 线程内执行
        bridge = self._bridge
        token = self._token
        try:
            while bridge.token_active(token):
                # 暂停：等待恢复信号（可被取消 / 新一轮任务唤醒）
                while bridge.is_paused(token):
                    if bridge.cancelled(token):
                        return
                    bridge.wait_resume(token, 0.2)
                path = bridge.next_path(token)
                if path is None:
                    return
                fatal = False
                try:
                    cfg = bridge.run_config_obj()
                    level, reason = analyze_image(
                        cfg, path, cancel=bridge.cancel_event())
                except Exception as exc:  # noqa: BLE001
                    msg = str(exc)
                    # 取消导致的异常不是「失败」，不能计入失败数
                    if not bridge.token_active(token) or "已取消" in msg:
                        return
                    level, reason = "", ("分析失败：" + msg)
                    if is_fatal_config_error(msg):
                        fatal = True
                if fatal:
                    # 致命配置错误：先把这张的失败结果发回主线程（记录错误原因），
                    # 再置取消标志中止其余队列。顺序反了的话 token_active 立刻变 False，
                    # 这次失败会被直接丢掉，界面只会显示「配置错误（）」。
                    bridge._result.emit(token, path, level, reason)
                    bridge._fatal_abort = True
                    bridge._cancel.set()
                    bridge._resume.set()
                    return
                if not bridge.token_active(token):
                    return
                bridge._result.emit(token, path, level, reason)
        finally:
            # 无论正常取完、暂停退出还是取消，都要归还并发计数，
            # 否则 _inflight 不归零，界面会一直显示“运行中”。
            bridge.worker_done(token)


class _PrepareTask(QRunnable):
    """审片前预处理：RAW 内嵌预览 + 硬伤初筛 + 连拍聚类。

    只抽低清预览、不做全量解码；硬伤直接定级，连拍每组只留 Top K 送 VLM。
    """

    def __init__(self, bridge: "AiBridge", paths: list[str], token: int) -> None:
        super().__init__()
        self._bridge = bridge
        self._paths = list(paths)
        self._token = int(token)

    def run(self) -> None:  # pragma: no cover - 线程内执行
        bridge = self._bridge
        token = self._token
        candidates: list[dict] = []
        verdicts: list[dict] = []
        similar: list[dict] = []
        info = ""
        try:
            candidates, verdicts, info, similar = bridge.prepare_candidates(
                self._paths, token)
        except Exception as exc:  # noqa: BLE001
            # 工作线程里不碰任何 QObject 状态，错误文本随信号回主线程再展示
            info = "预处理失败：%s" % exc
            candidates, verdicts, similar = [], [], []
        if not bridge.token_active(token):
            bridge._prepareCancelled.emit(token)
        else:
            bridge._prepareDone.emit(token, candidates, verdicts, info, similar)


class AiImageProvider(QQuickImageProvider):
    """``image://ai/<urlencoded path>?s=<edge>`` 的审片缩略图提供器。

    审片结果可能来自任意文件夹（不在当前相册里），媒体模型的缩略图接口
    根本认不出来，结果卡片就全是灰框。这里自己按路径出图：

    * 先查磁盘缩略图缓存（variant="ai"），命中直接返回，不重复解码；
    * 未命中才解码原图（最长边 ``edge``），并写回缓存；
    * 内存里再留一层 LRU，避免同一张图在网格滚动时被反复解码。

    Qt 会在独立线程调用 requestImage（QML 侧 Image 用 asynchronous: true），
    解码大 RAW 不会卡住界面。
    """

    #: 网格里一张卡的缩略图边长（像素）
    DEFAULT_EDGE = 420
    #: 内存缓存条目上限
    MEM_LIMIT = 240

    def __init__(self, thumb_cache: Any = None) -> None:
        try:
            super().__init__(QQuickImageProvider.ImageType.Image)
        except Exception:  # pragma: no cover - 兼容旧枚举写法
            super().__init__(QQuickImageProvider.PixelType)
        self._cache = thumb_cache
        self._lock = threading.RLock()
        self._mem: dict[tuple[str, int], QImage] = {}
        self._order: list[tuple[str, int]] = []

    # -- 对外 ------------------------------------------------------------
    def requestImage(self, ident, size, requestedSize):  # noqa: N802, ANN001
        head, _, query = str(ident or "").partition("?")
        path = unquote(head)
        edge = self.DEFAULT_EDGE
        for part in query.split("&"):
            if part.startswith("s="):
                try:
                    edge = max(96, min(1024, int(part[2:])))
                except Exception:
                    edge = self.DEFAULT_EDGE
        if not path:
            return _blank_image()

        key = (path, edge)
        with self._lock:
            hit = self._mem.get(key)
        if hit is not None:
            return hit

        img: QImage | None = None
        if self._cache is not None:
            try:
                img = self._cache.get(path, edge, variant="ai")
            except Exception:
                img = None
        if img is None:
            try:
                from app.core.decoder import decode_image

                img = decode_image(path, max_edge=edge)
            except Exception:
                img = None
            if img is not None and self._cache is not None:
                try:
                    self._cache.put(path, edge, img, variant="ai")
                except Exception:
                    pass
        if img is None or img.isNull():
            return _blank_image()

        with self._lock:
            self._mem[key] = img
            self._order.append(key)
            while len(self._order) > self.MEM_LIMIT:
                old = self._order.pop(0)
                self._mem.pop(old, None)
        return img

    def clear(self) -> None:
        with self._lock:
            self._mem.clear()
            self._order.clear()


def _blank_image() -> QImage:
    img = QImage(1, 1, QImage.Format_RGB32)
    img.fill(Qt.transparent)
    return img


def _norm_lookup_key(path: str) -> str:
    """跨平台一致的小写正斜杠绝对路径键（供 QML/Python 共享查表）。"""
    raw = str(path or "").strip()
    if not raw:
        return ""
    return os.path.abspath(raw).replace("\\", "/").lower()


def _prompt_sig(prompt: object) -> str:
    """系统提示词的短签名：提示词一改，旧的云端结论就不再算缓存。"""
    import hashlib

    text = str(prompt or DEFAULT_SYSTEM_PROMPT)
    return hashlib.sha1(text.encode("utf-8")).hexdigest()[:12]


class AiBridge(QObject):
    """QML 上下文属性 ``aiBridge``。"""

    configsChanged = Signal()
    currentConfigChanged = Signal()
    progressChanged = Signal()
    runningChanged = Signal()
    resultsChanged = Signal()
    filterChanged = Signal()
    messageChanged = Signal()
    resultReady = Signal(str, str, str)   # path, level, reason
    finished = Signal(str)
    rejectLogChanged = Signal()
    statsChanged = Signal()
    testingChanged = Signal()
    testFinished = Signal(bool, str)
    filesChanged = Signal()
    concurrencyChanged = Signal()
    availableModelsChanged = Signal()
    fetchingModelsChanged = Signal()
    #: 云端 AI 开关（默认关闭：只做本地判查）
    cloudEnabledChanged = Signal()
    #: 相近照片分组变化（本地筛查 / 云端预处理后都会更新）
    similarGroupsChanged = Signal()
    #: 内部：worker 线程 -> 主线程（避免从工作线程直接改 QObject 状态）
    #: 第一个参数是 run token：只处理属于当前这次运行的消息，旧任务的迟到消息一律丢弃
    _prepareDone = Signal(int, object, object, str, object)
    #: 预处理逐张进度：token, 已完成, 总数, 当前文件（工作线程 -> 主线程）
    _prepareProgress = Signal(int, int, int, str)
    _result = Signal(int, str, str, str)
    _prepareCancelled = Signal(int)
    _workersDone = Signal(int)
    _testDone = Signal(bool, str)
    _modelsDone = Signal(int, bool, object, str)

    def __init__(self, media_model: Any = None, config: Any = None,
                 thumb_cache: Any = None,
                 parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._media_model = media_model
        self._config = config
        self._thumb_cache = thumb_cache
        self._image_provider = AiImageProvider(thumb_cache)

        self._configs: list[AiConfig] = []
        self._current_id: str = ""
        self._configs_file = CONFIGS_FILE
        self._results_file = RESULTS_FILE

        self._results: dict[str, dict] = {}
        #: results / reasons 的归一化 map 缓存（结果变了才重建）
        self._results_map_cache: dict[str, str] | None = None
        self._reasons_map_cache: dict[str, str] | None = None
        self._filter = "all"
        self._message = ""

        self._queue: list[str] = []
        self._queue_index = 0
        self._total = 0
        self._done = 0
        self._inflight = 0
        self._current_path = ""
        self._running = False
        self._paused = False
        self._preparing = False
        self._testing = False
        self._batch_paths: set[str] = set()
        self._batch_stamps = {}
        #: 本轮里 VLM 调用失败的路径（汇总时不能把它们的旧结论算成「成功」）
        self._failed_paths: set[str] = set()
        #: 本轮云端复审开始时拍下的配置快照（审片过程中改设置不影响本批）
        self._run_cfg: AiConfig | None = None
        self._concurrency: int = max(1, int(MAX_CONCURRENT))
        self._failed_count: int = 0
        self._last_error: str = ""
        self._fatal_abort: bool = False
        self._available_models: list[str] = []
        self._fetching_models: bool = False
        #: 云端 AI 默认关闭：点「开始审片」只做本地判查 + 相近照片分组
        self._cloud_enabled: bool = False
        #: 相近照片归档时是否摊平到同一个文件夹（False = 每组一个子文件夹）
        self._similar_flatten: bool = False
        #: 上一次预处理得到的相近照片组（给 QML 展示 / 归档用）
        self._similar_groups: list[dict] = []
        self._archive_stamps = None
        #: 分批落地的本地结论（避免一次事件循环里全部蹦出来）
        self._pending_verdicts: list[dict] = []
        self._pending_candidates: list[dict] = []
        self._cached_count: int = 0
        #: 进度阶段："prepare" = 逐张分析（前半段），其余 = 定级 / 云端复审
        self._phase: str = ""
        self._prepare_done: int = 0
        self._prepare_total: int = 0

        self._lock = threading.Lock()
        self._cancel = threading.Event()
        self._resume = threading.Event()
        self._resume.set()
        #: 每次 startReview 递增；worker 携带自己那一轮的 token，
        #: 旧一轮的迟到消息 / 旧 worker 都拿不到新一轮的队列，互不踩踏。
        self._run_token: int = 0
        #: 候选路径 -> 配对 RAW，VLM 判红时也要带上配对文件
        self._pair_raw: dict[str, str] = {}
        #: 拉取模型 / 连接测试的临时线程（退出时要等，且不能被误清状态）
        self._side_threads: list[threading.Thread] = []
        self._models_token: int = 0

        self._pool = QThreadPool(self)
        self._pool.setMaxThreadCount(max(1, int(MAX_CONCURRENT)))
        # worker 线程的结果通过信号切回主线程落地（AutoConnection 自动排队）
        self._prepareDone.connect(self.on_prepared)
        self._prepareProgress.connect(self.on_prepare_progress)
        self._result.connect(self.on_result)
        self._prepareCancelled.connect(self.on_prepare_cancelled)
        self._workersDone.connect(self._finishup)
        self._testDone.connect(self._on_test_done)
        self._modelsDone.connect(self._on_models_done)

        self._save_timer = QTimer(self)
        self._save_timer.setSingleShot(True)
        self._save_timer.setInterval(400)
        self._save_timer.timeout.connect(self._save_results_checked)

        # 配置写盘去抖：输入框是"边打边存"的，每敲一下就写文件太浪费
        self._cfg_save_timer = QTimer(self)
        self._cfg_save_timer.setSingleShot(True)
        self._cfg_save_timer.setInterval(500)
        self._cfg_save_timer.timeout.connect(self._save_configs_checked)

        # 本地结论分批落地：每 28ms 放 4 张，边框一个个变色，
        # 而不是等全部算完再「啪」地一下全出来。
        self._flush_timer = QTimer(self)
        self._flush_timer.setSingleShot(True)
        self._flush_timer.setInterval(28)
        self._flush_timer.timeout.connect(self._flush_verdicts)

        self._load_configs()
        self._load_results()
        if hasattr(self._media_model, "modelReset"):
            self._media_model.modelReset.connect(self._invalidate_result_maps)

    # ---------------------------------------------------------------- 工具
    def cancel_event(self) -> threading.Event:
        return self._cancel

    def token_active(self, token: int) -> bool:
        """该 token 对应的那一轮任务是否仍然有效（未取消、未被新一轮顶替）。"""
        return int(token) == int(self._run_token) and not self._cancel.is_set()

    def cancelled(self, token: int | None = None) -> bool:
        if token is not None and int(token) != int(self._run_token):
            return True
        return self._cancel.is_set()

    def is_paused(self, token: int | None = None) -> bool:
        if token is not None and int(token) != int(self._run_token):
            return False
        return self._paused

    def wait_resume(self, timeout: float, token: int | None = None) -> bool:
        if token is not None and int(token) != int(self._run_token):
            return True
        return self._resume.wait(timeout)

    def next_path(self, token: int | None = None) -> str | None:
        with self._lock:
            if token is not None and int(token) != int(self._run_token):
                return None
            if self._queue_index < len(self._queue):
                path = self._queue[self._queue_index]
                self._queue_index += 1
                self._current_path = path
                return path
            return None

    def worker_done(self, token: int | None = None) -> None:
        with self._lock:
            self._inflight = max(0, self._inflight - 1)
            inflight = self._inflight
            drained = self._queue_index >= len(self._queue)
        if token is not None and int(token) != int(self._run_token):
            # 旧一轮 worker 退出：只归还计数，不触发新一轮的收尾
            return
        # 取消时队列不会被排空，也必须能收尾，否则 _running 永远卡在 True
        if inflight <= 0 and (drained or self._cancel.is_set()):
            self._workersDone.emit(int(self._run_token))

    # ---------------------------------------------------------------- 配置
    def _load_configs(self) -> None:
        data = _load_json(self._configs_file, {})
        raw = data.get("configs") if isinstance(data, dict) else None
        # 云端 AI 开关：老配置文件里没有这个字段时按「关闭」处理
        try:
            self._cloud_enabled = bool(data.get("cloud_enabled", False))
            self._similar_flatten = bool(data.get("similar_flatten", False))
        except Exception:
            self._cloud_enabled = False
            self._similar_flatten = False
        configs: list[AiConfig] = []
        migrate = False   # 需要把明文 Key 迁移成加密存储
        if isinstance(raw, list):
            for item in raw:
                if not isinstance(item, dict):
                    continue
                cfg = AiConfig.from_dict(item)
                protected = str(item.get(_KEY_FIELD, "") or "")
                if protected:
                    try:
                        cfg.api_key = _unprotect_key(protected)
                    except Exception:
                        cfg.api_key = ""
                elif cfg.api_key:
                    # 旧版本明文存储：读进来后立刻标记迁移
                    migrate = True
                configs.append(cfg)
        # 去重 id：重复 id 会让 removeConfig 一次删掉两套配置、
        # 随后 IndexError 把 _configs 清空。
        seen_ids: set[str] = set()
        for cfg in configs:
            base = str(cfg.id or "cfg").strip() or "cfg"
            cid = base
            n = 2
            while cid in seen_ids:
                cid = "%s-%d" % (base, n)
                n += 1
            if cid != cfg.id:
                cfg.id = cid
                migrate = True
            seen_ids.add(cid)
        if not configs:
            configs = [AiConfig(
                id="default", name="默认配置",
                provider="OpenAI 兼容",
                base_url="https://api.openai.com/v1",
                model=DEFAULT_MODEL,
            )]
        self._configs = configs
        current = str(data.get("current", "") or "") if isinstance(data, dict) else ""
        if not any(c.id == current for c in configs):
            current = configs[0].id
        self._current_id = current
        if isinstance(data, dict) and "concurrency" in data:
            try:
                self._concurrency = max(1, min(VLM_MAX_CONCURRENCY,
                                               int(data.get("concurrency", MAX_CONCURRENT))))
            except Exception:
                self._concurrency = max(1, int(MAX_CONCURRENT))
            self._pool.setMaxThreadCount(self._concurrency)
        # 内置默认配置补上默认可用模型名（自定义配置不动，免得猜错用户的服务）
        for cfg in self._configs:
            if (cfg.id == "default" and not str(cfg.model or "").strip()
                    and (not str(cfg.base_url or "").strip()
                         or "api.openai.com" in str(cfg.base_url))):
                cfg.model = DEFAULT_MODEL
                migrate = True
        if migrate:
            self._save_configs()

    def _save_configs(self) -> bool:
        """保存配置；Key 用 DPAPI 加密后落盘（不再明文存 API Key）。"""
        try:
            self._configs_file.parent.mkdir(parents=True, exist_ok=True)
            payload = []
            for cfg in self._configs:
                item = cfg.to_dict()
                key = str(item.pop("api_key", "") or "")
                protected = ""
                if key:
                    try:
                        protected = _protect_key(key)
                    except Exception:
                        protected = ""
                if protected:
                    item[_KEY_FIELD] = protected
                elif key:
                    # DPAPI 不可用（非 Windows 等）：退化为明文，至少不丢配置
                    item["api_key"] = key
                payload.append(item)
            tmp = self._configs_file.with_name(self._configs_file.name + ".tmp")
            with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
                json.dump({
                    "current": self._current_id,
                    "concurrency": int(self._concurrency),
                    "cloud_enabled": bool(self._cloud_enabled),
                    "similar_flatten": bool(self._similar_flatten),
                    "configs": payload,
                }, fh, ensure_ascii=False, indent=2)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp, self._configs_file)
            return True
        except Exception:
            return False

    def _missing_config_fields(self) -> list[str]:
        """当前配置缺哪些必填项（给界面提示用）。"""
        cfg = self._current_config()
        if cfg is None:
            return ["模型配置"]
        missing: list[str] = []
        if not str(cfg.api_key or "").strip():
            missing.append("API Key")
        if not str(cfg.base_url or "").strip():
            missing.append("API Base URL")
        if not str(cfg.model or "").strip():
            missing.append("模型名称")
        return missing

    def _schedule_config_save(self) -> None:
        """延迟写盘（去抖）；退出时 shutdown() 会强制落盘。"""
        try:
            self._cfg_save_timer.start()
        except Exception:
            self._save_configs()

    def _current_config(self) -> AiConfig | None:
        for cfg in self._configs:
            if cfg.id == self._current_id:
                return cfg
        return self._configs[0] if self._configs else None

    def current_config_obj(self) -> AiConfig:
        cfg = self._current_config()
        if cfg is None:
            return AiConfig()
        return cfg

    def run_config_obj(self) -> AiConfig:
        """本轮审片使用的配置快照：没有快照时退回当前配置。"""
        snap = getattr(self, "_run_cfg", None)
        if snap is not None:
            return snap
        return self.current_config_obj()

    def _get_configs(self) -> list:
        # 只暴露界面需要的元信息：配置档列表不需要（也不应该）把各档明文 Key
        # 全量送到 QML 层。
        return [
            {
                "id": c.id,
                "name": c.name,
                "provider": c.provider,
                "baseUrl": c.base_url,
                "model": c.model,
            }
            for c in self._configs
        ]

    def _get_current_config_id(self) -> str:
        return self._current_id

    def _get_config_name(self) -> str:
        cfg = self._current_config()
        return cfg.name if cfg else ""

    def _get_current_config_dict(self) -> dict:
        cfg = self._current_config()
        if cfg is None:
            return {}
        return {
            "id": cfg.id,
            "name": cfg.name,
            "provider": cfg.provider,
            "baseUrl": cfg.base_url,
            "apiKey": cfg.api_key,
            "model": cfg.model,
            "systemPrompt": cfg.system_prompt or DEFAULT_SYSTEM_PROMPT,
        }

    def _get_provider(self) -> str:
        cfg = self._current_config()
        return cfg.provider if cfg else ""

    def _get_base_url(self) -> str:
        cfg = self._current_config()
        return cfg.base_url if cfg else ""

    def _get_api_key(self) -> str:
        cfg = self._current_config()
        return cfg.api_key if cfg else ""

    def _get_model(self) -> str:
        cfg = self._current_config()
        return cfg.model if cfg else ""

    def _get_system_prompt(self) -> str:
        cfg = self._current_config()
        return cfg.system_prompt if cfg else DEFAULT_SYSTEM_PROMPT

    configs = Property("QVariantList", _get_configs, notify=configsChanged)
    currentConfigId = Property(str, _get_current_config_id,
                               notify=currentConfigChanged)
    configName = Property(str, _get_config_name,
                          notify=currentConfigChanged)
    currentConfig = Property("QVariantMap", _get_current_config_dict,
                             notify=currentConfigChanged)
    provider = Property(str, _get_provider, notify=currentConfigChanged)
    baseUrl = Property(str, _get_base_url, notify=currentConfigChanged)
    apiKey = Property(str, _get_api_key, notify=currentConfigChanged)
    model = Property(str, _get_model, notify=currentConfigChanged)
    systemPrompt = Property(str, _get_system_prompt, notify=currentConfigChanged)

    # ---------------------------------------------------------------- 云端开关
    def _get_cloud_enabled(self) -> bool:
        return bool(self._cloud_enabled)

    @Slot(bool)
    def setCloudEnabled(self, value: bool) -> None:  # noqa: N802
        """开关云端 AI：关闭后点「开始审片」只在本地判查、不联网。"""
        value = bool(value)
        if value == self._cloud_enabled:
            return
        if self._running or self._preparing:
            # 审片中不允许切换：否则界面结束语会与实际执行模式对不上
            return
        self._cloud_enabled = value
        self._save_configs()
        self.cloudEnabledChanged.emit()
        self._set_message(
            "已开启云端 AI 复审：审片会把缩略图发给模型服务"
            if value else "已关闭云端 AI：只在本地判查，不联网、不产生费用"
        )

    cloudEnabled = Property(bool, _get_cloud_enabled,
                           notify=cloudEnabledChanged)

    def _get_similar_flatten(self) -> bool:
        return bool(self._similar_flatten)

    @Slot(bool)
    def setSimilarFlatten(self, value: bool) -> None:  # noqa: N802
        """归档相近照片时是否全部摊平放进「相似照片」一个文件夹。"""
        value = bool(value)
        if value == self._similar_flatten:
            return
        self._similar_flatten = value
        self._save_configs()
        self.similarGroupsChanged.emit()

    # ---------------------------------------------------------------- 相近照片
    def _get_similar_groups(self) -> list:
        return list(self._similar_groups)

    similarGroups = Property("QVariantList", _get_similar_groups,
                             notify=similarGroupsChanged)
    #: True = 所有相近组摊平进同一个「相似照片」文件夹
    similarFlatten = Property(bool, _get_similar_flatten,
                              notify=similarGroupsChanged)

    @Slot(str)
    def selectConfig(self, cid: str) -> None:  # noqa: N802
        cid = str(cid or "").strip()
        if cid and any(c.id == cid for c in self._configs):
            self._current_id = cid
            self._save_configs()
            self.currentConfigChanged.emit()
            self.configsChanged.emit()

    @Slot(str)
    def setProvider(self, value: str) -> None:  # noqa: N802
        cfg = self._current_config()
        if cfg is None:
            return
        # 原样保存，不做 strip：输入框是"边打边存"的，裁掉尾随空格会让
        # 正在输入的内容被回写覆盖（光标跳、字符消失）。
        cfg.provider = str(value or "")
        self._schedule_config_save()
        self.currentConfigChanged.emit()

    @Slot(str)
    def setConfigName(self, value: str) -> None:  # noqa: N802
        cfg = self._current_config()
        if cfg is None:
            return
        text = str(value or "").strip()
        if not text or text == cfg.name:
            return
        cfg.name = text
        self._schedule_config_save()
        self.configsChanged.emit()
        self.currentConfigChanged.emit()

    @Slot(str)
    def setBaseUrl(self, value: str) -> None:  # noqa: N802
        cfg = self._current_config()
        if cfg is None:
            return
        cfg.base_url = str(value or "")
        self._schedule_config_save()
        self.currentConfigChanged.emit()

    @Slot(str)
    def setApiKey(self, value: str) -> None:  # noqa: N802
        cfg = self._current_config()
        if cfg is None:
            return
        cfg.api_key = str(value or "")
        self._schedule_config_save()
        self.currentConfigChanged.emit()

    @Slot(str)
    def setModel(self, value: str) -> None:  # noqa: N802
        cfg = self._current_config()
        if cfg is None:
            return
        cfg.model = str(value or "")
        self._schedule_config_save()
        self.currentConfigChanged.emit()

    @Slot(str)
    def setSystemPrompt(self, value: str) -> None:  # noqa: N802
        cfg = self._current_config()
        if cfg is None:
            return
        cfg.system_prompt = str(value or "")
        self._schedule_config_save()
        self.currentConfigChanged.emit()

    @Slot()
    def resetSystemPrompt(self) -> None:  # noqa: N802
        """把系统提示词恢复成默认。"""
        cfg = self._current_config()
        if cfg is None:
            return
        cfg.system_prompt = DEFAULT_SYSTEM_PROMPT
        self._schedule_config_save()
        self.currentConfigChanged.emit()
        self._set_message("提示词已恢复默认")

    @Slot(str, str, str, str, str, result=str)
    def addConfig(self, name: str, provider: str, base_url: str,
                  model: str, api_key: str, system_prompt: str = "") -> str:  # noqa: N802
        """新增一套配置，返回新配置 id；失败返回空串。"""
        try:
            base = str(name or "").strip() or "新建配置"
            ids = {c.id for c in self._configs}
            n = 1
            while ("cfg%d" % n) in ids:
                n += 1
            cfg = AiConfig(
                id="cfg%d" % n,
                name=base,
                provider=str(provider or ""),
                base_url=str(base_url or ""),
                api_key=str(api_key or ""),
                model=str(model or ""),
                system_prompt=str(system_prompt or "") or DEFAULT_SYSTEM_PROMPT,
            )
            self._configs.append(cfg)
            self._current_id = cfg.id
            self._save_configs()
            self.configsChanged.emit()
            self.currentConfigChanged.emit()
            self._set_message(f"已添加配置「{base}」")
            return cfg.id
        except Exception as exc:  # pragma: no cover
            self._set_message(f"添加配置失败：{exc}")
            return ""

    @Slot(str)
    def removeConfig(self, cid: str) -> None:  # noqa: N802
        cid = str(cid or "").strip()
        if not cid:
            return
        if len(self._configs) <= 1:
            self._set_message("至少保留一套配置")
            return
        remain = [c for c in self._configs if c.id != cid]
        if not remain:
            # 理论上已被长度判断挡住，这里再兜一次，绝不允许 _configs 变空
            self._set_message("至少保留一套配置")
            return
        self._configs = remain
        if self._current_id == cid:
            self._current_id = self._configs[0].id
        self._save_configs()
        self.configsChanged.emit()
        self.currentConfigChanged.emit()

    # ---------------------------------------------------------------- 结果
    def _load_results(self) -> None:
        data = _load_json(self._results_file, {})
        raw = data.get("results") if isinstance(data, dict) else None
        if not isinstance(raw, dict):
            return
        now: dict[str, dict] = {}
        for key, item in raw.items():
            if not isinstance(item, dict):
                continue
            path = str(item.get("path", ""))
            stamp = _stamp(path)
            if not stamp or not isinstance(item.get("level"), str):
                continue
            if stamp[:2] != [item.get("size"), item.get("mtime")]:
                continue
            if stamp != item.get("stamp", stamp):
                continue
            if item.get("level") not in LEVELS and item.get("level") != "":
                continue
            entry = {
                "path": path,
                "level": str(item.get("level", "")),
                "reason": str(item.get("reason", "")),
                "stamp": stamp, "mtime": stamp[1], "size": stamp[0],
            }
            if item.get("score") is not None:
                try:
                    entry["score"] = float(item.get("score"))
                except Exception:
                    pass
            if item.get("stage"):
                entry["stage"] = str(item.get("stage"))
            for field in ("model", "prompt_sig"):
                if isinstance(item.get(field), str):
                    entry[field] = item[field]
            if item.get("pair_raw"):
                entry["pair_raw"] = str(item.get("pair_raw"))
                entry["pair_stamp"] = item.get("pair_stamp")
            now[_key_for(path)] = entry
        self._results = now
        self._invalidate_result_maps()

    def _save_results(self) -> bool:
        try:
            self._results_file.parent.mkdir(parents=True, exist_ok=True)
            tmp = self._results_file.with_name(self._results_file.name + ".tmp")
            with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
                json.dump({"results": self._results}, fh, ensure_ascii=False,
                          indent=2)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp, self._results_file)
            return True
        except Exception:
            return False

    def _schedule_save(self) -> None:
        if self._save_timer.isActive():
            self._save_timer.stop()
        self._save_timer.start()

    def _save_results_checked(self) -> None:
        """写盘失败要告知用户，不能静默丢结论。"""
        if not self._save_results():
            self._set_message("AI 结论缓存写入失败（磁盘满或目录只读？）")

    def _save_configs_checked(self) -> None:
        if not self._save_configs():
            self._set_message("AI 配置保存失败（磁盘满或目录只读？修改可能未生效）")

    def _get_results_map(self) -> dict:
        """路径 -> 等级（供 QML 边框 / 查看器建议使用，统一小写正斜杠键）。

        这个属性在 QML 里是「每格每次绑定求值都会读一次」的热属性。
        以前每次读都要遍历全部结果（几百条，每条还要 abspath + 字符串处理），
        照片墙一屏几十格、每来一条结果又全表重算一遍，滚动时非常吃 CPU。
        现在结果只在 resultsChanged 时构建一次，读属性直接返回缓存。
        """
        cached = self._results_map_cache
        if cached is not None:
            return cached
        out: dict[str, str] = {}
        for k, item in self._results.items():
            if not _current(item):
                continue
            level = str(item.get("level", ""))
            if level in LEVELS:
                p = str(item.get("path") or k)
                out[_norm_lookup_key(p)] = level
        self._results_map_cache = out
        return out

    def _get_reasons_map(self) -> dict:
        """路径 -> 判断理由（供查看器与列表展示，统一小写正斜杠键）。"""
        cached = self._reasons_map_cache
        if cached is not None:
            return cached
        out: dict[str, str] = {}
        for k, item in self._results.items():
            if not _current(item):
                continue
            if str(item.get("level", "")) in LEVELS:
                p = str(item.get("path") or k)
                out[_norm_lookup_key(p)] = str(item.get("reason", ""))
        self._reasons_map_cache = out
        return out

    def _invalidate_result_maps(self) -> None:
        self._results_map_cache = None
        self._reasons_map_cache = None

    @Slot(str, result=str)
    def aiLevelOf(self, path: str) -> str:  # noqa: N802
        """单张查询 AI 等级（QML 逐格调用；比取整张 results 表快两个数量级）。"""
        try:
            return self.resultForPath(path).get("level", "")
        except Exception:
            return ""

    @Slot(str, result=str)
    def aiReasonOf(self, path: str) -> str:  # noqa: N802
        """单张查询 AI 判断理由。"""
        try:
            return self.resultForPath(path).get("reason", "")
        except Exception:
            return ""

    def _get_filter(self) -> str:
        return self._filter

    def _set_filter(self, value: str) -> None:
        value = str(value or "all").strip().lower()
        if value not in ("all",) + LEVELS:
            value = "all"
        if value == self._filter:
            return
        self._filter = value
        self.filterChanged.emit()

    def _get_filtered(self) -> list:
        rows: list[dict] = []
        for item in self._results.values():
            if not _current(item):
                continue
            level = str(item.get("level", ""))
            if self._filter != "all" and level != self._filter:
                continue
            if level not in LEVELS:
                continue
            path = str(item.get("path", ""))
            rows.append({
                "path": path,
                "name": os.path.basename(path),
                "level": level,
                "levelLabel": LEVEL_LABELS.get(level, level),
                "reason": str(item.get("reason", "")),
                "size": int(item.get("size", 0) or 0),
                "stage": str(item.get("stage", "vlm") or "vlm"),
                "score": float(item.get("score", 0.0) or 0.0),
            })
        rows.sort(key=lambda r: (_LEVEL_ORDER.get(r["level"], 9), r["name"]))
        return rows

    def _get_message(self) -> str:
        return self._message

    results = Property("QVariantMap", _get_results_map, notify=resultsChanged)
    reasons = Property("QVariantMap", _get_reasons_map, notify=resultsChanged)
    filter = Property(str, _get_filter, _set_filter, notify=filterChanged)
    filteredResults = Property("QVariantList", _get_filtered,
                               notify=filterChanged)
    message = Property(str, _get_message, notify=messageChanged)

    def _set_message(self, text: str) -> None:
        value = str(text or "")
        if value == getattr(self, "_message", ""):
            return
        self._message = value
        self.messageChanged.emit()

    def _get_progress(self) -> float:
        """进度条：分析阶段占前 50%，定级 / 云端复审占后 50%，全程单调。"""
        if self._phase == "prepare":
            total = self._prepare_total
            done = self._prepare_done
            frac = (done / float(total)) if total > 0 else 0.0
            return max(0.0, min(0.5, frac * 0.5))
        if self._total <= 0:
            return 0.0 if self._running else 1.0
        frac = max(0.0, min(1.0, self._done / float(self._total)))
        return min(1.0, 0.5 + frac * 0.5)

    def _get_progress_done(self) -> int:
        return int(self._prepare_done if self._phase == "prepare" else self._done)

    def _get_progress_total(self) -> int:
        return int(self._prepare_total if self._phase == "prepare" else self._total)

    def _get_phase(self) -> str:
        return str(self._phase or "")

    def _get_current_path(self) -> str:
        return os.path.basename(str(self._current_path or ""))

    def _get_running(self) -> bool:
        return bool(self._running)

    def _get_paused(self) -> bool:
        return bool(self._paused)

    def _get_testing(self) -> bool:
        return bool(self._testing)

    progress = Property(float, _get_progress, notify=progressChanged)
    progressDone = Property(int, _get_progress_done, notify=progressChanged)
    progressTotal = Property(int, _get_progress_total, notify=progressChanged)
    #: "prepare" = 逐张分析中；"result" = 定级 / 云端复审中
    phase = Property(str, _get_phase, notify=progressChanged)
    currentPath = Property(str, _get_current_path, notify=progressChanged)
    def _get_available_models(self) -> list:
        return list(self._available_models)

    def _get_fetching_models(self) -> bool:
        return bool(self._fetching_models)

    running = Property(bool, _get_running, notify=runningChanged)
    paused = Property(bool, _get_paused, notify=runningChanged)
    testing = Property(bool, _get_testing, notify=testingChanged)
    availableModels = Property("QVariantList", _get_available_models,
                               notify=availableModelsChanged)
    fetchingModels = Property(bool, _get_fetching_models,
                              notify=fetchingModelsChanged)

    @Slot(str, result="QVariantMap")
    def resultForPath(self, path: str) -> dict:  # noqa: N802
        item = self._results.get(_key_for(str(path)))
        if not _current(item):
            return {}
        return {
            "level": str(item.get("level", "")),
            "reason": str(item.get("reason", "")),
            "score": float(item.get("score", 0.0) or 0.0),
            "stage": str(item.get("stage", "vlm") or "vlm"),
        }

    @Slot(str, result="QVariantMap")
    def statsForFolder(self, folder: str) -> dict:  # noqa: N802
        """返回指定文件夹内已审结果的分类计数（与当前工作区对齐）。"""
        counts = {"blue": 0, "green": 0, "red": 0, "total": 0,
                  "local": 0, "burst": 0, "vlm": 0}
        prefix = _norm_lookup_key(folder)
        if prefix and not prefix.endswith("/"):
            prefix += "/"
        with self._lock:
            items = list(self._results.values())
        for item in items:
            if prefix:
                p = _norm_lookup_key(str(item.get("path", "")))
                if not p.startswith(prefix) or "/" in p[len(prefix):]:
                    continue
            if not _current(item):
                continue
            level = str(item.get("level", ""))
            if level in ("blue", "green", "red"):
                counts[level] += 1
                counts["total"] += 1
            stage = str(item.get("stage", "vlm"))
            if stage in counts:
                counts[stage] += 1
        return counts

    @Slot(str)
    def setFilter(self, value: str) -> None:  # noqa: N802
        self._set_filter(value)

    def _get_concurrency(self) -> int:
        return int(self._concurrency)

    concurrency = Property(int, _get_concurrency, notify=concurrencyChanged)

    @Slot(int)
    def setConcurrency(self, value: int) -> None:  # noqa: N802
        """设置并发审片数：1 = 逐张顺序（看完一张发下一张），2~12 = 并发审片。"""
        val = max(1, min(VLM_MAX_CONCURRENCY, int(value)))
        if val == self._concurrency:
            return
        self._concurrency = val
        self._pool.setMaxThreadCount(val)
        self._schedule_config_save()
        self.concurrencyChanged.emit()

    @Slot()
    def clearResults(self) -> None:  # noqa: N802
        self._results.clear()
        self._invalidate_result_maps()
        self._similar_groups = []
        self.similarGroupsChanged.emit()
        self._schedule_save()
        self.resultsChanged.emit()
        self.filterChanged.emit()
        self.statsChanged.emit()

    # ---------------------------------------------------------------- 审片
    def _set_running(self, value: bool) -> None:
        value = bool(value)
        if value == self._running:
            return
        self._running = value
        self.runningChanged.emit()

    def _set_paused(self, value: bool) -> None:
        value = bool(value)
        if value == self._paused:
            return
        self._paused = value
        if value:
            self._resume.clear()
        else:
            self._resume.set()
        self.runningChanged.emit()

    @Slot("QVariantList")
    def startReview(self, paths: list) -> None:  # noqa: N802
        """开始批量审片：先本地预处理（抽预览/硬伤/聚类），再送 VLM。"""
        clean: list[str] = []
        seen: set[str] = set()
        for item in paths or []:
            path = self._normalize_path(item)
            if not path:
                continue
            key = os.path.normcase(os.path.abspath(path))
            if key in seen:
                continue
            if not os.path.isfile(path):
                continue
            ext = os.path.splitext(path)[1].lower()
            if ext in {".mp4", ".mov", ".mkv", ".avi", ".webm", ".m4v", ".wmv", ".flv"}:
                continue
            seen.add(key)
            clean.append(path)
        if not clean:
            self._set_message("没有可审片的图片")
            return
        if self._running or self._preparing:
            self._set_message("已有审片任务在进行，请先取消或等它结束")
            return
        # 云端 AI 开着才校验模型配置；本地模式按设计完全离线，
        # 没有 API Key 也必须能正常开始。
        run_cfg: AiConfig | None = None
        if self._cloud_enabled:
            missing = self._missing_config_fields()
            if missing:
                self._set_message("请先在「设置 → AI 审片」填写：" + "、".join(missing))
                return
            live = self.current_config_obj()
            # 非 HTTPS 地址一开始就拦下，别等每张图都解码压缩完再报错
            try:
                _ensure_safe_url(live.endpoint())
            except Exception as exc:  # noqa: BLE001
                self._set_message("无法开始云端审片：%s" % exc)
                return
            # 拍配置快照：审片过程中改设置 / 切配置档不影响这一批
            run_cfg = AiConfig(
                id=live.id, name=live.name, provider=live.provider,
                base_url=live.base_url, api_key=live.api_key,
                model=live.model, system_prompt=live.system_prompt,
            )
        self._preparing = True
        # 新一轮任务：递增 token，旧 worker 的迟到消息会被全部丢弃
        self._run_token += 1
        token = self._run_token
        self._cancel = threading.Event()
        self._resume.set()
        self._paused = False
        self._prepare_info = ""
        self._failed_count = 0
        self._last_error = ""
        self._fatal_abort = False
        self._pair_raw = {}
        self._run_cfg = run_cfg
        # 整批所有路径：包括命中缓存没重算的，汇总统计只认这一批
        self._batch_paths = {os.path.normcase(os.path.abspath(p)) for p in clean}
        self._batch_stamps = {os.path.normcase(os.path.abspath(p)): _stamp(p) for p in clean}
        self._failed_paths = set()
        with self._lock:
            self._queue = []
            self._queue_index = 0
            # 预处理阶段就有总数，进度条从 0 开始真实增长，
            # 不再出现「一直空着，最后突然跳到 100%」。
            self._total = len(clean)
            self._done = 0
            self._current_path = ""
            self._inflight = 0
        self._pending_verdicts = []
        self._pending_candidates = []
        self._flush_timer.stop()
        self._phase = "prepare"
        self._prepare_done = 0
        self._prepare_total = len(clean)
        self._set_running(True)
        self.progressChanged.emit()
        self.runningChanged.emit()
        self._similar_groups = []
        self.similarGroupsChanged.emit()
        if self._cloud_enabled:
            self._set_message("正在预处理（抽预览 / 硬伤初筛 / 连拍聚类）…")
        else:
            self._set_message("正在本地筛查（直方图 / 清晰度 / 相近分组）…")
        self._pool.start(_PrepareTask(self, clean, token))

    def _local_workers(self) -> int:
        """本地预处理（解码 / 人脸 / 直方图 / 清晰度）的并发线程数。

        这些步骤都是 CPU 密集型但底层是 numpy / OpenCV / libjpeg，
        都会释放 GIL，所以线程池就能真正并行。实测同一批 1800 万像素
        JPEG：单线程 ~100ms/张，4 线程 ~35ms/张，8 线程 ~26ms/张。
        默认放到 min(8, 逻辑核数)，可用环境变量 PHOTO_VIEWER_AI_WORKERS 覆盖。
        """
        env = os.environ.get("PHOTO_VIEWER_AI_WORKERS", "").strip()
        if env:
            try:
                return max(1, min(16, int(env)))
            except Exception:
                pass
        return max(2, min(8, os.cpu_count() or 4))

    def _analyze_one(self, path: str, pair_raw: str) -> dict:
        """分析单张图的客观指标（纯函数，可多线程并发调用）。"""
        arr = load_preview(path, 800)
        if arr is None:
            return {
                "path": path,
                "score": 0.5,
                "sharpness": 0.0,
                "hard_defect": False,
                "reasons": [],
                "dhash": 0,
                "hist": [],
                "grid": [],
                "shot_time": exif_shot_time(path),
                "pair_raw": pair_raw,
                "faces": 0,
            }
        # 一次推断同时拿到人脸框与闭眼判定（原来是跑两遍 FaceMesh）
        faces, closed = face_analysis(arr)
        obj = objective_score(arr, faces, closed)
        return {
            "path": path,
            "score": obj["score"],
            "sharpness": obj["sharpness"],
            "hard_defect": obj["hard_defect"],
            "reasons": list(obj["reasons"]),
            "dhash": dhash(arr),
            "hist": hist_signature(arr),
            "grid": grid_signature(arr),
            "shot_time": exif_shot_time(path),
            "pair_raw": pair_raw,
            "faces": obj["faces"],
        }

    def prepare_candidates(self, paths: list[str], token: int = 0
                           ) -> tuple[list[dict], list[dict], str, list[dict]]:
        """本地预处理（后台线程执行），返回 (待 VLM 候选, 本地结果, 摘要, 相近组)。

        云端关闭时「待 VLM 候选」恒为空，返回的本地结果覆盖全部图片。
        已有缓存结果的文件会跳过，避免重复扣费。预处理同样响应暂停与取消：
        以前只在前两张之间检查，暂停在预处理阶段完全无效。

        并发：这一步原来是 `for path in paths: 解码 + 人脸 + 打分 …`，纯串行，
        一张图 ~300ms，100 张就要半分钟。现在用线程池并发跑（默认 8 线程），
        在途数量做上限，暂停 / 取消依旧逐张生效，结果顺序与输入顺序一致。
        """
        # 照片墙把 RAW 行隐藏了，列表里只剩 JPG；probe_disk=True 去磁盘把同名
        # RAW 找回来，清理时才能连同 RAW 一起搬走。
        pairs, _singles = pair_raw_jpg(list(paths), probe_disk=True)
        pair_of: dict[str, str] = {}
        for raw, jpg in pairs:
            pair_of[os.path.normcase(raw)] = jpg
            pair_of[os.path.normcase(jpg)] = raw

        items: list[dict] = []
        total = len(paths)
        if total <= 0:
            workers = 1
        else:
            workers = self._local_workers()
        results: list[dict | None] = [None] * total
        finished = 0

        def _pair_of(path: str) -> str:
            return pair_of.get(os.path.normcase(path), "")

        if total > 1 and workers > 1:
            from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait

            with ThreadPoolExecutor(max_workers=workers,
                                    thread_name_prefix="local-review") as pool:
                pending: dict[object, int] = {}
                next_idx = 0
                inflight_cap = max(2, workers * 2)
                while next_idx < total or pending:
                    # 取消：不再补新任务，等在途任务自己收尾
                    if not self.token_active(token):
                        break
                    while self.is_paused(token) and not self.cancelled(token):
                        self.wait_resume(0.15, token)
                    if not self.token_active(token):
                        break
                    while (next_idx < total and len(pending) < inflight_cap
                           and self.token_active(token)):
                        idx = next_idx
                        next_idx += 1
                        fut = pool.submit(self._analyze_one, paths[idx], _pair_of(paths[idx]))
                        pending[fut] = idx
                    if not pending:
                        continue
                    done, _ = wait(list(pending.keys()), timeout=0.2,
                                   return_when=FIRST_COMPLETED)
                    for fut in done:
                        idx = pending.pop(fut, -1)
                        if idx < 0:
                            continue
                        try:
                            item = fut.result()
                        except Exception:
                            item = None
                        if item is not None:
                            results[idx] = item
                        finished += 1
                        self._prepareProgress.emit(token, min(finished, total),
                                                   total, paths[idx])
                for fut in list(pending.keys()):
                    fut.cancel()
        else:
            for idx, path in enumerate(paths):
                while self.is_paused(token):
                    if self.cancelled(token):
                        break
                    self.wait_resume(0.2, token)
                if not self.token_active(token):
                    break
                self._prepareProgress.emit(token, idx, total, path)
                try:
                    results[idx] = self._analyze_one(path, _pair_of(path))
                except Exception:
                    results[idx] = None
                finished = idx + 1
                self._prepareProgress.emit(token, finished, total, path)

        # 顺序还原：并发完成顺序是乱的，聚类 / 定级依赖稳定的输入顺序
        items = [it for it in results if it is not None]

        # 已有结果且文件未变 -> 跳过（防重复扣费）
        # 注意：云端复审开着时，只有「上次也是云端判出来的（stage=vlm）」才算
        # 最终结论。纯本地的初筛结果（stage=local/burst）不能拦住云端复审——
        # 以前不看 stage，先本地筛一遍、再打开云端开关重跑时会 100% 命中缓存，
        # 于是一张都不送云端，界面却显示「审片完成」，看起来就是开关没生效。
        fresh: list[dict] = []
        cached = 0
        cloud = bool(self._cloud_enabled)
        # 云端结论与「模型 + 提示词」绑定：换了模型或改了提示词，旧结论不再算缓存，
        # 否则用户切换模型后重新审片会 100% 命中旧缓存，看起来新模型毫无作用。
        want_cfg = self.run_config_obj()
        want_model = str(want_cfg.model or "").strip() if cloud else ""
        want_sig = _prompt_sig(want_cfg.system_prompt or DEFAULT_SYSTEM_PROMPT) if cloud else ""
        with self._lock:
            for it in items:
                old = self._results.get(_key_for(it["path"]))
                if _current(old) and old.get("level") in LEVELS:
                    hit = True
                    if cloud:
                        hit = (str(old.get("stage", "")) == "vlm"
                               and str(old.get("model", "") or "").strip() == want_model
                               and str(old.get("prompt_sig", "") or "") == want_sig)
                    if hit:
                        cached += 1
                        continue
                fresh.append(it)

        # 相近照片分组基于**本次全部图片**（含已有缓存结论的），
        # 这样归档建议不会因为「上次审过」而漏掉半组。
        groups_all = cluster_bursts(items, max_gap=SIMILAR_MAX_GAP,
                                    max_group=SIMILAR_MAX_GROUP,
                                    min_group=SIMILAR_MIN_GROUP)
        similar = self.build_similar_groups(groups_all)

        verdicts: list[dict] = []
        candidates: list[dict] = []
        if self._cloud_enabled:
            vlm_items: list[dict] = []
            for it in fresh:
                if it["hard_defect"]:
                    verdicts.append({
                        "path": it["path"],
                        "level": "red",
                        "reason": "；".join(it["reasons"]) or "本地硬伤初筛判定",
                        "score": it["score"],
                        "stage": "local",
                        "pair_raw": it.get("pair_raw", ""),
                    })
                else:
                    vlm_items.append(it)

            groups = cluster_bursts(vlm_items, max_gap=BURST_MAX_GAP,
                                    max_group=BURST_MAX_GROUP,
                                    tiers=BURST_TIERS,
                                    min_group=BURST_MIN_GROUP)
            candidates, dropped = pick_topk(groups, k=BURST_TOP_K)
            # 连拍分组里非最优的：本地归为「值得保留」备选，不占用 VLM 额度。
            # 不能标成蓝色（值得收藏）：那是最高等级，比 VLM 终审的绿色还高，
            # 会被批量确认带进收藏文件夹；本地模式里同类照片给的是绿色。
            for it in dropped:
                verdicts.append({
                    "path": it["path"],
                    "level": "green",
                    "reason": "连拍分组中非最优，保留作为备选",
                    "score": it["score"],
                    "stage": "burst",
                    "pair_raw": it.get("pair_raw", ""),
                })
            info = (
                "预处理完成：待 VLM %d 张，本地定级 %d 张（缓存跳过 %d，相近 %d 组）"
                % (len(candidates), len(verdicts), cached, len(similar))
            )
        else:
            verdicts = self.local_verdicts(fresh, groups_all)
            info = (
                "本地筛查完成：定级 %d 张，相近 %d 组（缓存跳过 %d，未联网）"
                % (len(verdicts), len(similar), cached)
            )
        # 不在工作线程里改 QObject 状态：摘要随信号回主线程再写
        return candidates, verdicts, info, similar

    def local_verdicts(self, items: list[dict],
                       groups: list[list[dict]]) -> list[dict]:
        """云端关闭时的本地定级（纯函数，可在工作线程调用）。

        规则（刻意保守，本地判断不出「好不好看」，只判断「有没有硬伤」）：
        * 硬伤（死黑 / 死白 / 没层次 / 严重失焦）→ 红；
        * 相近组 / 连拍：最优的一张 → 蓝（这是本地唯一能给「值得收藏」的
          可信依据），其余 → 绿；
        * 其余单张 → 绿；评分特别低的只写进理由提示复查，不判红。
        """
        rank_of: dict[str, tuple[int, int]] = {}
        for group in groups:
            ranked = sorted(group, key=lambda it: float(it.get("score", 0.0) or 0.0),
                            reverse=True)
            for idx, it in enumerate(ranked):
                rank_of[str(it.get("path", ""))] = (idx, len(group))

        out: list[dict] = []
        for it in items:
            path = str(it.get("path", ""))
            score = float(it.get("score", 0.0) or 0.0)
            pair = str(it.get("pair_raw", "") or "")
            if it.get("hard_defect"):
                out.append({
                    "path": path, "level": "red",
                    "reason": "；".join(it.get("reasons", [])) or "本地硬伤初筛判定",
                    "score": score, "stage": "local", "pair_raw": pair,
                })
                continue
            rank, size = rank_of.get(path, (0, 1))
            if size >= 2:
                if rank == 0:
                    level = "blue"
                    reason = "相近组 %d 张中最优，建议收藏" % size
                else:
                    level = "green"
                    reason = "相近组第 %d 张，建议保留（可整组归档）" % (rank + 1)
            elif score < LOCAL_LOW_SCORE:
                level = "green"
                reason = "本地评分 %.0f 偏低，建议人工复查" % score
            else:
                level = "green"
                reason = "本地初筛通过（评分 %.0f），无硬伤" % score
            out.append({
                "path": path, "level": level, "reason": reason,
                "score": score, "stage": "local", "pair_raw": pair,
            })
        return out

    def build_similar_groups(self, groups: list[list[dict]]) -> list[dict]:
        """把聚类结果整理成 QML 能直接展示 / 归档的分组列表。"""
        result: list[dict] = []
        seq = 0
        for group in groups:
            if len(group) < 2:
                continue
            seq += 1
            ranked = sorted(group, key=lambda it: float(it.get("score", 0.0) or 0.0),
                            reverse=True)
            best = ranked[0]
            times = [float(it.get("shot_time", 0.0) or 0.0) for it in group]
            times = [t for t in times if t > 0]
            first = min(times) if times else 0.0
            if first > 0:
                stamp = time.strftime("%Y%m%d_%H%M%S", time.localtime(first))
                folder = "连拍_%s" % stamp
                text = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(first))
            else:
                folder = "相似组_%02d" % seq
                text = "无拍摄时间"
            result.append({
                "id": seq,
                "count": len(group),
                "paths": [str(it.get("path", "")) for it in group],
                "bestPath": str(best.get("path", "")),
                "thumb": str(best.get("path", "")),
                "folderName": folder,
                "timeText": text,
                "bestScore": round(float(best.get("score", 0.0) or 0.0), 1),
            })
        return result

    @Slot(int, int, int, str)
    def on_prepare_progress(self, token: int, done: int, total: int,
                            path: str) -> None:
        """预处理逐张进度（主线程）：进度条实时往前走。"""
        if int(token) != int(self._run_token) or not self._running:
            return
        with self._lock:
            self._prepare_total = max(1, int(total))
            self._prepare_done = int(done)
            self._current_path = str(path)
        self.progressChanged.emit()

    def on_prepared(self, token: int, candidates: list[dict],
                    verdicts: list[dict], info: str = "",
                    similar: object = None) -> None:
        """预处理完成（主线程）：本地结论分批落地，再把候选交给 VLM。"""
        if int(token) != int(self._run_token) or not self._running:
            return
        self._preparing = False
        self._similar_groups = list(similar or [])
        self._archive_stamps = dict(self._batch_stamps)
        for group in self._similar_groups:
            for path in group["paths"]:
                twin = raw_twin_of(path)
                if twin:
                    self._archive_stamps.setdefault(os.path.normcase(os.path.abspath(twin)), _stamp(twin))
        self.similarGroupsChanged.emit()
        # 注意：不要清空 _batch_paths —— startReview 已经放进了整批所有路径
        # （含命中原缓存跳过的），汇总统计必须只看这一批，也不能漏掉缓存项。
        if not self._batch_paths:
            self._batch_paths = set()
        for v in verdicts:
            path = str(v.get("path", ""))
            self._batch_paths.add(os.path.normcase(os.path.abspath(path)))
            if v.get("pair_raw"):
                self._pair_raw[os.path.normcase(os.path.abspath(path))] = str(v["pair_raw"])
        for c in candidates:
            path = str(c.get("path", ""))
            self._batch_paths.add(os.path.normcase(os.path.abspath(path)))
            # 候选也要记住配对 RAW：AI 判红时才能一起清理
            if c.get("pair_raw"):
                self._pair_raw[os.path.normcase(os.path.abspath(path))] = str(c["pair_raw"])

        # 总数沿用预处理时的图片数；已缓存结论直接算已完成，
        # 这样进度条不会在「预处理 100%」之后突然倒退。
        total_images = int(self._total)
        if total_images <= 0:
            total_images = len(verdicts) + len(candidates)
        cached = max(0, total_images - len(verdicts) - len(candidates))
        self._cached_count = cached
        self._pending_verdicts = list(verdicts)
        self._pending_candidates = list(candidates)
        self._phase = "result"
        with self._lock:
            self._total = max(1, total_images)
            self._done = cached
            self._prepare_done = self._prepare_total
            self._current_path = ""
            self._queue = []
            self._queue_index = 0
            self._inflight = 0
        self.resultsChanged.emit()
        self.filterChanged.emit()
        self.progressChanged.emit()
        self.statsChanged.emit()
        if info:
            self._set_message(info)
        if self._pending_verdicts:
            # 每 28ms 放 4 张：边框、计数、进度都一格格动起来
            self._flush_timer.start()
        else:
            self._start_review_workers()

    def _flush_verdicts(self) -> None:
        """把本地结论分批写入（主线程定时器驱动）。"""
        if not self._running or self._cancel.is_set():
            self._flush_timer.stop()
            self._pending_verdicts = []
            self._pending_candidates = []
            if self._running:
                self._finishup(self._run_token)
            return
        chunk = self._pending_verdicts[:4]
        del self._pending_verdicts[:4]
        for v in chunk:
            self._store_result(
                str(v.get("path", "")), str(v.get("level", "green")),
                str(v.get("reason", "")), score=v.get("score"),
                stage=str(v.get("stage", "local")),
                pair_raw=str(v.get("pair_raw", "")))
            with self._lock:
                self._done = self._done + 1
                self._current_path = str(v.get("path", ""))
        self.progressChanged.emit()
        if self._pending_verdicts:
            self._flush_timer.start()
        else:
            self._flush_timer.stop()
            with self._lock:
                self._current_path = ""
            self._start_review_workers()

    def _start_review_workers(self) -> None:
        candidates = list(self._pending_candidates)
        self._pending_candidates = []
        token = int(self._run_token)
        if not candidates:
            self._finishup(token)
            return
        workers = max(1, min(int(self._concurrency), max(1, len(candidates))))
        with self._lock:
            self._queue = [str(c.get("path", "")) for c in candidates]
            self._queue_index = 0
            self._current_path = ""
            self._inflight = workers
        self.progressChanged.emit()
        self._pool.setMaxThreadCount(workers)
        self._set_running(True)
        for _ in range(workers):
            self._pool.start(_ReviewTask(self, token))

    def on_prepare_cancelled(self, token: int = 0) -> None:
        if int(token) != int(self._run_token):
            return
        self._preparing = False
        self._flush_timer.stop()
        self._pending_verdicts = []
        self._pending_candidates = []
        self._set_paused(False)
        self._finishup(token)

    def _store_result(self, path: str, level: str, reason: str,
                      score: float | None = None, stage: str = "vlm",
                      pair_raw: str = "", model: str = "",
                      prompt_sig: str = "") -> None:
        key = _key_for(path)
        stamp = _stamp(path)
        if not stamp:
            return
        if self._running:
            norm = os.path.normcase(os.path.abspath(path))
            if self._batch_stamps.get(norm) != stamp:
                self._failed_paths.add(norm)
                self._failed_count += 1
                self._last_error = "审片期间文件已变化，请重新审片"
                return
        size, mtime = stamp[:2]
        item = {
            "stamp": stamp,
            "path": path, "level": level, "reason": reason,
            "mtime": mtime, "size": size,
        }
        if score is not None:
            item["score"] = float(score)
        if stage:
            item["stage"] = str(stage)
        if model:
            item["model"] = str(model)
        if prompt_sig:
            item["prompt_sig"] = str(prompt_sig)
        if pair_raw:
            item["pair_raw"] = str(pair_raw)
        elif self._running:
            # 配对 RAW 在预处理阶段已记录；VLM 终审时补上，保持与本地定级一致
            known = self._pair_raw.get(os.path.normcase(os.path.abspath(str(path))), "")
            if known:
                item["pair_raw"] = str(known)
        if item.get("pair_raw"):
            item["pair_stamp"] = _stamp(item["pair_raw"])
        with self._lock:
            # 同一路径之前审过（文件被改过后 key 会变）的旧结论必须清掉，
            # 否则新旧结论并存，清理时可能按旧红标删掉最新判为蓝标的文件。
            norm = os.path.normcase(os.path.abspath(str(path)))
            stale = [k for k, v in self._results.items()
                     if k != key
                     and os.path.normcase(os.path.abspath(str(v.get("path", "")))) == norm]
            for k in stale:
                self._results.pop(k, None)
            self._results[key] = item
            self._invalidate_result_maps()
        self._schedule_save()
        self.resultReady.emit(path, level, reason)
        self.resultsChanged.emit()
        self.filterChanged.emit()
        self.statsChanged.emit()

    def _normalize_path(self, path: object) -> str:
        """把 QML 传来的 file:// URL 归一化成本地路径。"""
        text = str(path or "").strip()
        if text.lower().startswith("file://"):
            try:
                from urllib.parse import unquote, urlparse

                parsed = urlparse(text)
                local = unquote(parsed.path or "")
                if len(local) >= 3 and local[0] == "/" and local[2] == ":":
                    local = local[1:]
                if local:
                    return local
            except Exception:
                pass
            try:
                from PySide6.QtCore import QUrl

                local = QUrl(text).toLocalFile()
                if local:
                    return local
            except Exception:
                pass
        return text

    @Slot(str)
    def startReviewFolder(self, folder: str) -> None:  # noqa: N802
        """扫描文件夹内媒体并开始审片。"""
        from app.core.scanner import list_media

        target = self._normalize_path(folder)
        if not target or not os.path.isdir(target):
            self._set_message("文件夹不存在")
            return
        try:
            paths = list_media(target)
        except Exception as exc:  # noqa: BLE001
            self._set_message("扫描文件夹失败：%s" % exc)
            return
        self.startReview(paths)

    @Slot()
    def pauseReview(self) -> None:  # noqa: N802
        if self._running:
            self._set_paused(True)
            self._set_message("已暂停")

    @Slot()
    def resumeReview(self) -> None:  # noqa: N802
        if self._running:
            self._set_paused(False)
            self._set_message("已继续")

    @Slot()
    def cancelReview(self) -> None:  # noqa: N802
        self._cancel.set()
        self._resume.set()
        self._set_paused(False)
        self._set_message("正在取消…")

    def on_result(self, token: int, path: str, level: str, reason: str) -> None:
        # 旧一轮任务的迟到结果直接丢弃，不能写进新一轮的计数与结论
        if int(token) != int(self._run_token):
            return
        name = os.path.basename(str(path or ""))
        if level in LEVELS:
            try:
                cfg_used = self.run_config_obj()
                used_model = str(cfg_used.model or "").strip()
                used_sig = _prompt_sig(cfg_used.system_prompt or DEFAULT_SYSTEM_PROMPT)
            except Exception:
                used_model, used_sig = "", ""
            self._store_result(path, level, reason, stage="vlm",
                               model=used_model, prompt_sig=used_sig)
        else:
            self._failed_count += 1
            # 记下失败路径：之前轮次的旧结论不能假装是这次审出来的「成功」
            try:
                self._failed_paths.add(
                    os.path.normcase(os.path.abspath(str(path or ""))))
            except Exception:
                pass
            self._last_error = friendly_error_hint(str(reason or "未知错误"))
            # 遇到模型不存在 / 密钥无效等全局配置错误时立即终止后续队列，避免白刷几十次 400/401
            if is_fatal_config_error(self._last_error):
                self._fatal_abort = True
                self._cancel.set()
                self._resume.set()
        with self._lock:
            self._done += 1
            done, total = self._done, self._total
        self.progressChanged.emit()
        # 暂停 / 取消状态不能被「已完成 X/Y」覆盖掉
        if self._paused:
            pass
        elif self._cancel.is_set():
            self._set_message("正在取消…（已完成的结论会保留）")
        elif level in LEVELS:
            lbl = LEVEL_LABELS.get(level, level)
            self._set_message(f"已完成 {done}/{total}：{name} → {lbl}")
        else:
            self._set_message(f"第 {done}/{total} 张失败（{name}）：{self._last_error}")
        # 注意：致命错误时不在这里立刻收尾——还在途的 worker 必须等它结束，
        # 否则 finished 会提前发出、结果写盘之后又有迟到结果丢失。
        if done >= total:
            self._finishup(token)

    def _finishup(self, token: int = 0) -> None:
        if int(token) != int(self._run_token):
            return
        if not self._running:
            return
        # 收尾时必须停掉分批落地定时器，否则 finished 之后还会往结果里塞数据
        self._flush_timer.stop()
        self._pending_verdicts = []
        self._pending_candidates = []
        self._phase = ""
        self._set_running(False)
        self._set_paused(False)
        counts = {"green": 0, "blue": 0, "red": 0}
        failed_paths = set(getattr(self, "_failed_paths", set()) or ())
        for item in self._results.values():
            path = os.path.normcase(os.path.abspath(str(item.get("path", ""))))
            if self._batch_paths and path not in self._batch_paths:
                continue
            # 本轮调用失败的图片即使留着上一轮的旧结论，也不能算进成功数
            if path in failed_paths:
                continue
            level = str(item.get("level", ""))
            if level in counts:
                counts[level] += 1
        if self._fatal_abort:
            text = ("审片中止：配置错误导致无法继续（%s），已完成的结论已保留"
                    % self._last_error)
        elif self._cancel.is_set():
            text = "已取消审片（已完成的结论已保留）"
        elif self._failed_count > 0:
            ok_cnt = counts["blue"] + counts["green"] + counts["red"]
            text = (f"审片结束：成功 {ok_cnt} 张（蓝 {counts['blue']} · 绿 {counts['green']} · 红 {counts['red']}），"
                    f"失败 {self._failed_count} 张（{self._last_error}）")
        else:
            head = "审片完成" if self._cloud_enabled else "本地筛查完成"
            text = (f"{head}：共 {self._total} 张，"
                    f"蓝 {counts['blue']} · 绿 {counts['green']} · 红 {counts['red']}")
            if not self._cloud_enabled:
                text += f"；相近照片 {len(self._similar_groups)} 组（全程未联网）"
        self.resultsChanged.emit()
        self.statsChanged.emit()
        self.progressChanged.emit()
        self._set_message(text)
        if not self._save_results():
            self._set_message(text + "（结论缓存写入失败，本次结果未持久化）")
        self.finished.emit(text)

    # ---------------------------------------------------------------- 模型拉取与连接测试
    def _on_models_done(self, seq: int, ok: bool, models: object, msg: str) -> None:
        # seq == 0 表示「附带刷新模型列表」（连接测试里的调用），
        # 不能篡改「正在拉取模型」状态，避免两个流程互相清掉对方的状态。
        if int(seq):
            if int(seq) != int(self._models_token):
                return
            self._fetching_models = False
            self.fetchingModelsChanged.emit()
        if isinstance(models, list) and models:
            self._available_models = [str(m) for m in models if str(m).strip()]
            self.availableModelsChanged.emit()
        if msg and not (self._running or self._preparing):
            self._set_message(msg)

    def _start_side_thread(self, target: Any, name: str) -> None:
        """启动一个后台小任务线程，并登记以便 shutdown 时等待。"""
        self._side_threads = [t for t in self._side_threads if t.is_alive()]
        thread = threading.Thread(target=target, daemon=True, name=name)
        self._side_threads.append(thread)
        thread.start()

    @Slot(result=bool)
    def fetchModels(self) -> bool:  # noqa: N802
        """异步调用 GET /models 拉取当前接口支持的模型列表。"""
        if self._fetching_models:
            self._set_message("正在拉取模型列表，请稍候…")
            return True
        cfg = self._current_config()
        if cfg is None:
            self._set_message("没有可用配置")
            return False
        if not str(cfg.api_key or "").strip():
            self._set_message("请先填写 API Key")
            return False
        if not str(cfg.base_url or "").strip():
            self._set_message("请先填写 API Base URL")
            return False
        snap = AiConfig(
            id=cfg.id, name=cfg.name, provider=cfg.provider,
            base_url=str(cfg.base_url).strip(),
            api_key=str(cfg.api_key).strip(),
            model=str(cfg.model or "").strip(),
            system_prompt=cfg.system_prompt,
        )
        self._fetching_models = True
        self._models_token += 1
        seq = self._models_token
        self.fetchingModelsChanged.emit()
        self._set_message("正在从接口拉取可用模型列表…")

        def _worker() -> None:
            try:
                models = fetch_models(snap, timeout=15.0)
                if models:
                    self._modelsDone.emit(
                        seq, True, models,
                        f"已拉取 {len(models)} 个可用模型，点击下方标签即可填入")
                else:
                    self._modelsDone.emit(
                        seq, False, [],
                        "接口未返回任何模型，请手动填写该服务商文档中的视觉模型名称")
            except Exception as exc:  # noqa: BLE001
                self._modelsDone.emit(seq, False, [], f"拉取模型失败：{exc}")

        self._start_side_thread(_worker, "ai-fetch-models")
        return True

    def _on_test_done(self, ok: bool, msg: str) -> None:
        self._testing = False
        self.testingChanged.emit()
        # 审片进行中不要把「已完成 X/Y」进度提示盖掉（结果仍通过 testFinished 弹窗展示）
        if not (self._running or self._preparing):
            self._set_message(msg)
        self.testFinished.emit(bool(ok), str(msg))

    @Slot(result=bool)
    def testConnection(self) -> bool:  # noqa: N802
        """异步测试当前配置：校验模型是否在接口支持列表，并实测视觉请求。"""
        if self._testing:
            self._set_message("正在测试连接，请稍候…")
            return True
        cfg = self._current_config()
        if cfg is None:
            self._set_message("没有可用配置")
            return False
        if not str(cfg.api_key or "").strip():
            self._set_message("请先填写 API Key")
            return False
        if not str(cfg.base_url or "").strip():
            self._set_message("请先填写 API Base URL")
            return False
        if not str(cfg.model or "").strip():
            self._set_message("请先填写视觉模型名称（或点「拉取模型」选择）")
            return False
        snap = AiConfig(
            id=cfg.id, name=cfg.name, provider=cfg.provider,
            base_url=str(cfg.base_url).strip(),
            api_key=str(cfg.api_key).strip(),
            model=str(cfg.model or "").strip(),
            system_prompt=cfg.system_prompt,
        )
        self._testing = True
        self.testingChanged.emit()
        if not (self._running or self._preparing):
            self._set_message("正在测试视觉模型「%s」…" % snap.model)

        def _worker() -> None:
            # 1) 先顺带拉取 /models 刷新可选列表。
            #    列表里没有当前模型只做提示，不提前判死：部分兼容接口的
            #    /models 列表不全或使用别名，实际能调用的模型被误判失败更糟。
            list_note = ""
            try:
                models = fetch_models(snap, timeout=12.0)
                if models:
                    # seq=0：只是顺手刷新可用列表，不动「正在拉取」状态
                    self._modelsDone.emit(0, True, models, "")
                    if snap.model not in models:
                        list_note = "（提示：/models 列表中未列出该模型，已按实际调用结果为准）"
            except Exception:
                pass

            # 2) 发送最小 32x32 JPEG 实测视觉通道。
            #    这里复用 analyze_image：HTTPS 校验、跨域重定向拦截、
            #    Key 打码、取消与总时限都由同一套代码保证，不会再出现
            #    「错误响应体里的明文 Key 直接进提示」。
            tmp = None
            try:
                import io
                import tempfile

                from PIL import Image

                buf = io.BytesIO()
                Image.new("RGB", (32, 32), (120, 160, 200)).save(buf, "JPEG")
                with tempfile.NamedTemporaryFile(suffix=".jpg", delete=False) as handle:
                    tmp = Path(handle.name)
                    handle.write(buf.getvalue())
                analyze_image(snap, tmp, max_edge=64, timeout=25.0, retries=0)
                self._testDone.emit(True, f"连接测试通过（视觉通道可用）：{snap.model}" + list_note)
            except Exception as exc2:  # noqa: BLE001
                self._testDone.emit(False, "连接失败：" + friendly_error_hint(str(exc2)))
            finally:
                if tmp is not None:
                    try:
                        tmp.unlink()
                    except OSError:
                        pass

        self._start_side_thread(_worker, "ai-conn-test")
        return True

    # ---------------------------------------------------------------- 批量确认
    @Slot("QVariantList", str, result=int)
    def confirmLevels(self, levels: list, catId: str) -> int:  # noqa: N802
        """把指定等级（如 ["red"]）的已审图片批量标记到某收藏分类。

        只打标记，实际移动 / 复制仍由核对清单流水线完成，绝不删原文件。
        返回成功标记的数量。
        """
        wanted = {str(x).strip().lower() for x in (levels or [])}
        # 非法的 level 值直接过滤掉，避免写出没有对应语义的标记
        wanted &= set(LEVELS)
        if not wanted:
            self._set_message("请先选择要确认的等级")
            return 0
        cid = str(catId or "").strip()
        if not cid:
            self._set_message("请先选择一个收藏分类")
            return 0
        # 分类 id 必须真实存在：界面兜底写死的 cat1 之类的 id 不能直接用
        valid_ids: set[str] = set()
        try:
            for c in (getattr(self._config, "favorite_categories", []) or []):
                if isinstance(c, dict) and str(c.get("id", "")).strip():
                    valid_ids.add(str(c.get("id", "")).strip())
        except Exception:
            valid_ids = set()
        if not valid_ids:
            self._set_message("还没有配置收藏分类，请先到设置里添加")
            return 0
        if cid not in valid_ids:
            self._set_message("所选收藏分类不存在，请重新选择")
            return 0
        state = "fav:" + cid
        count = 0
        model = self._media_model
        if model is None:
            self._set_message("当前没有可标记的媒体列表")
            return 0
        try:
            total = int(model.count)
        except Exception:
            total = 0
        for index in range(total):
            try:
                data = model.get(index)
            except Exception:
                continue
            if not data:
                continue
            path = str(data.get("path", ""))
            item = self._results.get(_key_for(path))
            if not _current(item):
                continue
            if str(item.get("level", "")) not in wanted:
                continue
            try:
                model.setMark(index, state)
                count += 1
            except Exception:
                pass
        if count:
            try:
                model.marksChanged.emit()
            except Exception:
                pass
            cat_label = cid
            try:
                for c in (getattr(self._config, "favorite_categories", []) or []):
                    if isinstance(c, dict) and str(c.get("id", "")) == cid:
                        cat_label = str(c.get("name", "")).strip() or cid
                        break
            except Exception:
                pass
            self._set_message(f"已把 {count} 张标记到分类「{cat_label}」")
        else:
            self._set_message("没有匹配的已审图片可标记")
        return count

    @Slot(result="QVariantList")
    def reviewedPaths(self) -> list:  # noqa: N802
        """返回已审图片路径列表（供审片界面选择范围）。"""
        return [str(item.get("path", "")) for item in self._results.values()]

    # ---------------------------------------------------------------- 安全执行

    def _reject_root(self) -> str:
        """被清理文件的目标根目录：当前工作目录下的 _Rejected。"""
        folder = ""
        try:
            folder = str(self._media_model.folderPath or "")
        except Exception:
            folder = ""
        if not folder:
            try:
                folder = str(getattr(self._config, "last_root", "") or "")
            except Exception:
                folder = ""
        if not folder or not os.path.isdir(folder):
            folder = str(Path.home())
        return os.path.join(folder, REJECT_DIR_NAME)

    def _load_reject_log(self) -> dict:
        data = _load_json(REJECT_LOG_FILE, {})
        if not isinstance(data, dict):
            return {"operations": []}
        ops = data.get("operations")
        if not isinstance(ops, list):
            return {"operations": []}
        return {"history": data["history"] if isinstance(data.get("history"), list) else [],
                "operations": [op for op in ops if isinstance(op, dict)
                and isinstance(op.get("moves"), list)
                and all(isinstance(m, dict) for m in op["moves"])]}

    def _save_reject_log(self, data: dict) -> bool:
        try:
            REJECT_LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
            tmp = REJECT_LOG_FILE.with_name(REJECT_LOG_FILE.name + ".tmp")
            with open(tmp, "w", encoding="utf-8", newline="\n") as fh:
                json.dump(data, fh, ensure_ascii=False, indent=2)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp, REJECT_LOG_FILE)
            return True
        except Exception:
            return False

    def _current_scope_paths(self) -> set[str] | None:
        """当前媒体列表（当前文件夹）内的全部路径；没有模型时返回 None。

        清理只能作用于「用户眼前这一屏」，不能拿全局结果去动别的目录。
        """
        model = self._media_model
        if model is None:
            return None
        out: set[str] = set()
        try:
            total = int(model.count)
        except Exception:
            total = 0
        for index in range(total):
            try:
                data = model.get(index)
            except Exception:
                continue
            path = str((data or {}).get("path") or "")
            if path:
                out.add(os.path.normcase(os.path.abspath(path)))
        return out

    def _prune_missing_results(self) -> None:
        with self._lock:
            keys = [k for k, v in self._results.items()
                    if not os.path.exists(str(v.get("path", "")))]
            for k in keys:
                self._results.pop(k, None)
            if keys:
                self._invalidate_result_maps()
        if keys:
            self._schedule_save()
            self.resultsChanged.emit()
            self.filterChanged.emit()
            self.statsChanged.emit()

    @Slot("QVariantList", bool, result="QVariantMap")
    def rejectLevels(self, levels: list, prefer_recycle_bin: bool = False) -> dict:  # noqa: N802
        """把指定等级的已审图（含配对 RAW）移入 _Rejected 或回收站，并记日志。

        **只处理当前列表（当前文件夹）里的文件**：以前会遍历全局 AI 结果，
        在 A 目录点清理会把 B 目录的红标文件也搬进 A 目录的 _Rejected。
        """
        wanted = {str(x).strip().lower() for x in (levels or [])}
        wanted &= set(LEVELS)
        if not wanted:
            return {"ok": 0, "recycled": 0, "message": "请先选择要清理的等级"}
        root = self._reject_root()
        scope = self._current_scope_paths()
        with self._lock:
            items = list(self._results.values())
        targets = {}
        seen: set[str] = set()
        for item in items:
            if not _current(item) or str(item.get("level", "")) not in wanted:
                continue
            main_path = str(item.get("path", ""))
            if not scope or os.path.normcase(os.path.abspath(main_path)) not in scope:
                continue
            paths = [(main_path, item["stamp"])]
            pair = str(item.get("pair_raw") or "")
            if (pair and Path(pair).suffix.lower() in RAW_EXTS
                    and os.path.normcase(os.path.splitext(pair)[0]) ==
                        os.path.normcase(os.path.splitext(main_path)[0])):
                paths.append((pair, item.get("pair_stamp")))
            for path, stamp in paths:
                key = os.path.normcase(os.path.abspath(path))
                if key not in scope or key in seen:
                    continue
                if not stamp or not os.path.isfile(path) or _stamp(path) != stamp:
                    continue
                seen.add(key)
                targets[path] = stamp

        moves: list[dict] = []
        recycled = 0
        ok = 0
        failures = []
        for src, stamp in targets.items():
            try:
                snapshot = ""
                try:
                    for entry in items:
                        if os.path.normcase(os.path.abspath(str(entry.get("path", "")))) == \
                                os.path.normcase(os.path.abspath(src)):
                            snapshot = dict(entry) if _current(entry) else ""
                            break
                except Exception:
                    snapshot = ""
                if _stamp(src) != stamp:
                    raise OSError("文件已变化，已跳过")
                if prefer_recycle_bin:
                    try:
                        from send2trash import send2trash

                        send2trash(src)
                        recycled += 1
                        ok += 1
                        moves.append({"src": src, "dst": "", "recycle": True,
                                      "result": snapshot})
                        continue
                    except Exception:
                        pass
                os.makedirs(root, exist_ok=True)
                name = os.path.basename(src)
                dst = os.path.join(root, name)
                n = 1
                while os.path.exists(dst):
                    stem, ext = os.path.splitext(name)
                    dst = os.path.join(root, "%s (%d)%s" % (stem, n, ext))
                    n += 1
                if _stamp(src) != stamp:
                    raise OSError("文件已变化，已跳过")
                dst = move_unique(src, dst, stamp)
                ok += 1
                moves.append({"src": src, "dst": dst, "recycle": False,
                              "stamp": _stamp(dst), "result": snapshot})
            except Exception as exc:  # noqa: BLE001
                failures.append("%s（%s）" % (os.path.basename(src), exc))
        if ok:
            log = self._load_reject_log()
            log.setdefault("operations", []).append({
                "id": "op%d" % int(time.time() * 1000),
                "ts": time.time(),
                "moves": moves,
                "recycled": recycled,
            })
            saved = self._save_reject_log(log)
            if recycled:
                msg = "已移动 %d 个文件（其中 %d 个移入回收站）" % (ok, recycled)
            else:
                msg = "已移动 %d 个文件到 %s" % (ok, root)
            if not saved:
                # 文件已经动了，但撤销信息没落盘：必须如实告知，不能报“成功”
                msg += "；但撤销日志写入失败，本次操作无法撤回"
            self._prune_missing_results()
            self.rejectLogChanged.emit()
            self.filesChanged.emit()
        else:
            msg = "没有可移动的已审文件" if not failures else "未移动文件"
        if failures:
            msg += "；移动失败 %d 个：%s" % (len(failures), failures[0])
        self._set_message(msg)
        return {"ok": ok, "failed": len(failures), "recycled": recycled, "message": self._message}

    @Slot(result="QVariantMap")
    def undoReject(self) -> dict:  # noqa: N802
        """撤回最近一次清理：把文件从 _Rejected 移回原处。"""
        log = self._load_reject_log()
        ops = log.get("operations") or []
        if not ops:
            self._set_message("没有可撤回的清理记录")
            return {"ok": 0, "message": "没有可撤回的清理记录"}
        # 注意：先不 pop。凡是没撤回来的条目都要留在日志里，
        # 否则一次部分失败就把撤回信息永久丢掉。
        op = ops[-1]
        moves = list(op.get("moves", []) or [])
        restored = 0
        failed = 0
        unrestored: list[dict] = []
        unverified = 0
        recovered = {}
        verdicts = []
        for move in moves:
            if move.get("recycle"):
                # 回收站里的文件无法程序化撤回，但也没有必要当成失败
                continue
            src = str(move.get("src", ""))
            dst = str(move.get("dst", ""))
            if not dst or not move.get("stamp") or _stamp(dst) != move["stamp"]:
                unverified += 1
                failed += 1
                unrestored.append(move)
                continue
            try:
                os.makedirs(os.path.dirname(src), exist_ok=True)
                target = src
                n = 1
                while os.path.exists(target):
                    stem, ext = os.path.splitext(src)
                    target = "%s (%d)%s" % (stem, n, ext)
                    n += 1
                target = move_unique(dst, target, move["stamp"])
                restored += 1
                recovered[os.path.normcase(src)] = (target, _stamp(target))
                verdicts.append((target, move.get("result")))
            except Exception:
                failed += 1
                unrestored.append(move)

        # Rebuild pairs after both moves, using the actual conflict-free destinations.
        for target, snapshot in verdicts:
            if not isinstance(snapshot, dict) or str(snapshot.get("level")) not in LEVELS:
                continue
            pair = str(snapshot.get("pair_raw") or "")
            if pair:
                pair, expected = recovered.get(os.path.normcase(pair), (pair, snapshot.get("pair_stamp")))
                if not expected or _stamp(pair) != expected:
                    pair = ""
            score = snapshot.get("score")
            self._store_result(target, snapshot["level"], str(snapshot.get("reason", "")),
                               score=score if isinstance(score, (int, float)) else None,
                               stage=str(snapshot.get("stage") or "vlm"), pair_raw=pair,
                               model=str(snapshot.get("model") or ""),
                               prompt_sig=str(snapshot.get("prompt_sig") or ""))

        if unrestored:
            # 还有没撤回来的：保留这条记录（只留未完成的条目），不能标 undone
            op["moves"] = unrestored
            saved = self._save_reject_log(log)
            msg = "已撤回 %d 个文件，另有 %d 个未能撤回（记录已保留，可重试）" % (
                restored, len(unrestored))
            if unverified:
                msg += "；其中 %d 个文件已变化、缺失或旧日志没有身份信息，请手动核对" % unverified
            if not saved:
                msg += "；撤销日志写入失败"
            self._set_message(msg)
        else:
            ops.pop()
            op["restored"] = restored
            op["undone"] = True
            log.setdefault("history", []).append(op)
            saved = self._save_reject_log(log)
            msg = "已撤回 %d 个文件" % restored if restored else "没有可撤回的文件"
            if not saved:
                msg += "；但撤回日志写入失败，下次可能重复撤回"
            self._set_message(msg)
        self.rejectLogChanged.emit()
        if restored:
            self.filesChanged.emit()
        return {"ok": restored, "failed": failed, "message": self._message}

    @Slot("QVariantList", result="QVariantMap")
    def prepareLocalArchive(self, groups):
        """Build a local move preview from live model IDs, never paths from QML."""
        self._local_archive = None
        model = self._media_model
        if model.loading:
            return {}
        clusters, files = [], {}
        from app.core.photo_groups import identify
        for group in groups:
            members = []
            for mid in group["ids"]:
                idx = model.indexOfMediaId(mid)
                if idx is None or idx < 0:
                    return {}
                row = model.get(idx)
                if not row or row["kind"] == "video":
                    return {}
                path = row["path"]
                for src in (path, raw_twin_of(path)):
                    if src:
                        files[src] = identify(src)
                        if not files[src]:
                            return {}
                members.append(row)
            if len(members) < 2:
                return {}
            clusters.append(members)
        if not clusters:
            return {}
        limit = self._config.large_file_mb << 20
        self._local_archive = (model.folderPath, self.build_similar_groups(clusters), files)
        return dict(groups=len(clusters), count=len(files),
                    large=sum(record[3] > limit for record in files.values()))

    @Slot(bool, result=str)
    def confirmLocalArchive(self, approveLarge):
        from app.core.photo_groups import identify
        plan = getattr(self, "_local_archive", None)
        self._local_archive = None
        if not plan:
            return "请重新识别"
        folder, groups, files = plan
        model = self._media_model
        if (model.loading or model.folderPath != folder or
                any(identify(path) != record for path, record in files.items()) or
                any(raw_twin_of(p) and raw_twin_of(p) not in files
                    for group in groups for p in group["paths"])):
            return "目录或文件已变化，请刷新后重新识别"
        if not approveLarge and any(r[3] > self._config.large_file_mb << 20 for r in files.values()):
            return "大文件尚未授权"
        self._similar_groups = groups
        self._archive_stamps = {
            os.path.normcase(os.path.abspath(path)): [size, mtime, dev, ino]
            for path, (_, dev, ino, size, mtime) in files.items()
        }
        self._similar_flatten = False
        return self.archiveSimilarGroups([])["message"]

    @Slot(result=bool)
    def canUndoArchive(self):
        ops = self._load_reject_log().get("operations") or []
        folder = self._media_model.folderPath
        dest = ops[-1].get("folder") if ops else None
        return bool(folder and isinstance(dest, str) and dest and ops[-1].get("kind") == "archive"
                    and os.path.normcase(os.path.abspath(dest)) ==
                    os.path.normcase(os.path.abspath(os.path.join(folder, SIMILAR_DIR_NAME))))

    @Slot(result=str)
    def undoArchive(self):
        return self.undoReject()["message"] if self.canUndoArchive() else "当前目录没有可撤回的归档"

    @Slot("QVariantList", result="QVariantMap")
    def archiveSimilarGroups(self, ids: list) -> dict:  # noqa: N802
        """把「相近照片」分组整体移动到一个文件夹里。

        目录结构：``<当前文件夹>/相似照片/<连拍_20261215_101500>/``，
        每组一个子文件夹；文件名冲突会自动加序号，不会覆盖任何东西。
        移动记录写进与「清理」同一份日志，可用「撤回上一步」还原。
        """
        groups = list(self._similar_groups)
        if not groups:
            self._set_message("没有可归档的相近照片组")
            return {"ok": 0, "groups": 0, "message": self._message}
        if self._running or self._preparing:
            # 正在审的图被搬走会变成「分析失败」，也让分组数据失真
            self._set_message("审片还在进行，结束后再归档")
            return {"ok": 0, "groups": 0, "message": self._message}
        try:
            wanted = {int(str(x)) for x in ids}
        except (TypeError, ValueError):
            self._set_message("分组编号无效，请重新选择")
            return {"ok": 0, "groups": 0, "message": self._message}
        selected = [g for g in groups
                    if not wanted or int(g.get("id", -1)) in wanted]
        if not selected:
            self._set_message("所选分组已不存在，请重新筛查")
            return {"ok": 0, "groups": 0, "message": self._message}

        moved: list[dict] = []
        failed = 0
        done_ids: set[int] = set()
        last_root = ""
        last_error = ""
        for group in selected:
            paths = [str(p) for p in group.get("paths", [])
                     if p and os.path.isfile(str(p))]
            if not paths:
                continue
            base = os.path.dirname(paths[0])
            root = os.path.join(base, SIMILAR_DIR_NAME)
            if self._similar_flatten:
                # 摊平模式：所有组直接放进「相似照片」一个文件夹
                target = root
            else:
                target = self._unique_dir(root, str(group.get("folderName") or "相近照片"))
            made = False
            # 每个 JPG 还要带上同目录同名 RAW（照片墙隐藏了 RAW 行，但文件得一起走）
            jobs: list[str] = []
            seen_paths = set()
            for src in paths:
                try:
                    twin = raw_twin_of(src)
                except Exception:
                    twin = ""
                for candidate in (src, twin):
                    key = os.path.normcase(candidate or "")
                    if candidate and key not in seen_paths:
                        jobs.append(candidate)
                        seen_paths.add(key)
            stamps = {src: _stamp(src) for src in jobs}
            if self._archive_stamps is not None and any(
                    not stamp or self._archive_stamps.get(os.path.normcase(os.path.abspath(src))) != stamp
                    for src, stamp in stamps.items()):
                failed += len(jobs)
                last_error = "分组文件已变化，请重新识别"
                continue
            previous_count = len(moved)
            for src in jobs:
                try:
                    if not made:
                        os.makedirs(target, exist_ok=True)
                        made = True
                    dst = self._unique_file(target, os.path.basename(src))
                    snapshot: object = ""
                    with self._lock:
                        item = self._results.get(_key_for(src))
                        if _current(item):
                            snapshot = dict(item)
                    dst = move_unique(src, dst, stamps[src])
                    moved.append({"src": src, "dst": dst, "recycle": False,
                                  "stamp": _stamp(dst), "result": snapshot})
                except Exception as exc:  # noqa: BLE001
                    failed += 1
                    last_error = "归档失败：%s（%s）" % (os.path.basename(src), exc)
            if len(moved) > previous_count:
                done_ids.add(int(group.get("id", -1)))
                last_root = root

        if not moved:
            self._set_message(last_error or "没有可归档的文件（可能已被移动或删除）")
            return {"ok": 0, "failed": failed, "groups": 0, "message": self._message}

        log = self._load_reject_log()
        log.setdefault("operations", []).append({
            "id": "arc%d" % int(time.time() * 1000),
            "ts": time.time(),
            "kind": "archive",
            "moves": moved,
            "recycled": 0,
            "folder": last_root,
        })
        saved = self._save_reject_log(log)
        # 已归档的组从建议列表里移除（其余组保留，可继续单独归档）
        self._similar_groups = [g for g in groups
                                if int(g.get("id", -1)) not in done_ids]
        msg = "已归档 %d 个文件（%d 组）到「%s」" % (
            len(moved), len(done_ids), SIMILAR_DIR_NAME)
        if self._similar_flatten:
            msg += "，全部放在同一文件夹"
        if failed:
            msg += "，%d 个失败。%s" % (failed, last_error)
        if not saved:
            msg += "；但撤回日志写入失败，本次无法撤回"
        self._set_message(msg)
        self._prune_missing_results()
        self.rejectLogChanged.emit()
        self.similarGroupsChanged.emit()
        self.filesChanged.emit()
        return {"ok": len(moved), "failed": failed,
                "groups": len(done_ids), "folder": last_root,
                "message": self._message}

    def _unique_dir(self, base: str, name: str) -> str:
        target = os.path.join(base, name)
        n = 2
        while os.path.exists(target):
            target = os.path.join(base, "%s (%d)" % (name, n))
            n += 1
        return target

    def _unique_file(self, folder: str, name: str) -> str:
        target = os.path.join(folder, name)
        stem, ext = os.path.splitext(name)
        n = 1
        while os.path.exists(target):
            target = os.path.join(folder, "%s (%d)%s" % (stem, n, ext))
            n += 1
        return target

    @Slot(result="QVariantList")
    def rejectLogSummary(self) -> list:  # noqa: N802
        log = self._load_reject_log()
        out = []
        for op in log.get("operations", []) or []:
            out.append({
                "id": str(op.get("id", "")),
                "ts": float(op.get("ts", 0.0) or 0.0),
                "count": len(op.get("moves", []) or []),
                "recycled": int(op.get("recycled", 0) or 0),
            })
        return out

    def _get_reject_ops_count(self) -> int:
        try:
            return len(self._load_reject_log().get("operations", []) or [])
        except Exception:
            return 0

    rejectOpsCount = Property(int, _get_reject_ops_count,
                              notify=rejectLogChanged)

    def _get_stats(self) -> dict:
        """本批次结论统计：蓝/绿/红 + 来源（本地/连拍/VLM）。"""
        counts = {"blue": 0, "green": 0, "red": 0,
                  "local": 0, "burst": 0, "vlm": 0}
        with self._lock:
            items = list(self._results.values())
        for item in items:
            if not _current(item):
                continue
            level = str(item.get("level", ""))
            if level in ("blue", "green", "red"):
                counts[level] += 1
            stage = str(item.get("stage", "vlm"))
            if stage in counts:
                counts[stage] += 1
        return counts

    stats = Property("QVariantMap", _get_stats, notify=statsChanged)

    @Slot(result="QQuickImageProvider")
    def imageProvider(self) -> "AiImageProvider":
        """返回审片缩略图的图像提供器（由集成方注册到 engine，名为 "ai"）。"""
        return self._image_provider

    @Slot(str, result=str)
    def thumbForPath(self, path: str) -> str:  # noqa: N802
        """按文件路径取缩略图 URL（``image://ai/...``，由提供器按需解码）。"""
        raw = str(path or "")
        if not raw:
            return ""
        edge = AiImageProvider.DEFAULT_EDGE
        return "image://ai/%s?s=%d" % (quote(raw, safe=""), edge)

    @Slot("QVariantList", str, result=int)
    def exportXmpMarks(self, paths: list, xmp_dir: str) -> int:  # noqa: N802
        """把 AI 结论导出为 Lightroom 可识别的 XMP sidecar。

        必须写进用户指定的导出目录：以前完全忽略 ``xmp_dir``，直接在原图旁
        覆盖同名 ``.xmp``（把 Lightroom 已有的 sidecar 冲掉），而且
        ``IMG.JPG`` / ``IMG.CR2`` 会争抢同一个 ``IMG.xmp``。
        """
        written = 0
        try:
            # 传入空列表 = 什么都不导出（旧行为是「导出全部」，太危险）
            raw_targets = [self._normalize_path(p) for p in (paths or [])]
            raw_targets = [p for p in raw_targets if p]
            if not raw_targets:
                self._set_message("没有选择要导出标记的图片")
                return 0
            directory = str(xmp_dir or "").strip()
            if not directory:
                directory = os.path.join(
                    os.path.dirname(self._reject_root()), "XmpMarks")
            os.makedirs(directory, exist_ok=True)

            with self._lock:
                items = list(self._results.values())
            by_norm = {_norm_lookup_key(str(it.get("path", ""))): it for it in items if _current(it)}
            # 同一 stem 的多个文件（IMG.JPG / IMG.CR2）要各写各的 sidecar
            stem_count: dict[tuple[str, str], int] = {}
            for path in raw_targets:
                key = (os.path.normcase(os.path.dirname(path)),
                       os.path.splitext(os.path.basename(path))[0].lower())
                stem_count[key] = stem_count.get(key, 0) + 1

            used: set[str] = set()
            for path in raw_targets:
                item = by_norm.get(_norm_lookup_key(path))
                if not item:
                    continue
                level = str(item.get("level", ""))
                if level not in LEVELS:
                    continue
                dir_key = (os.path.normcase(os.path.dirname(path)),
                           os.path.splitext(os.path.basename(path))[0].lower())
                stem = os.path.splitext(os.path.basename(path))[0]
                if stem_count.get(dir_key, 0) > 1:
                    name = "%s_%s.xmp" % (stem, os.path.splitext(path)[1].lstrip(".") or "file")
                else:
                    name = stem + ".xmp"
                dst = os.path.join(directory, name)
                n = 1
                while os.path.normcase(dst) in used or os.path.exists(dst):
                    dst = os.path.join(directory, "%s (%d).xmp" % (name[:-4], n))
                    n += 1
                text = (
                    '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>'
                    '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
                    '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
                    '<rdf:Description rdf:about="" '
                    'xmlns:dc="http://purl.org/dc/elements/1.1/">'
                    '<dc:subject><rdf:Bag><rdf:li>AI %s</rdf:li></rdf:Bag>'
                    '</dc:subject></rdf:Description></rdf:RDF></x:xmpmeta>'
                    '<?xpacket end="w"?>' % level
                )
                with open(dst, "x", encoding="utf-8", newline="\n") as fh:
                    fh.write(text)
                used.add(os.path.normcase(dst))
                written += 1
            self._set_message("已导出 %d 个 XMP 标记到 %s" % (written, directory)
                              if written else "没有可导出的 AI 标记")
        except Exception as exc:  # noqa: BLE001
            self._set_message("导出 XMP 失败：%s" % exc)
        return written

    def shutdown(self) -> None:
        self._cancel.set()
        self._resume.set()
        try:
            self._flush_timer.stop()
        except Exception:
            pass
        self._pending_verdicts = []
        self._pending_candidates = []
        try:
            # 等后台审片线程真正退出再落盘：以前只等 3 秒就存盘，迟到结果
            # 要么丢失、要么写进已保存的文件之后。
            self._pool.waitForDone(8000)
        except Exception:
            pass
        for thread in list(self._side_threads):
            try:
                if thread.is_alive():
                    thread.join(1.0)
            except Exception:
                pass
        self._side_threads = []
        self._save_results()
        # 去抖中的配置写盘在这里补上，避免退出时丢掉最后几个字符
        try:
            self._cfg_save_timer.stop()
        except Exception:
            pass
        self._save_configs()
