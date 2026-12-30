"""核对清单与处理流程桥接层。

职责
----
* 从 MediaModel 读取当前标记，生成「待删除 / 将收藏 / 大文件」三份清单；
* 三步确认 + 大文件单独授权，通过之后才允许真正动磁盘；
* 在后台线程里严格按四个阶段推进：
      复制 -> 全量校验 -> 再次询问用户 -> 删除
* 任何阶段都可取消；任何异常都转成中文提示，不会让线程崩掉。

设计要点
--------
* **plan 阶段绝不碰文件**：只读 MediaModel 的元数据（必要时 stat 一下大小）。
* **主线程零文件 IO**：所有复制 / 校验 / 删除都在 ``threading.Thread`` 里跑，
  只通过信号回主线程更新进度与状态。
* **校验失败不删源**：只有 ``run_verify_stage`` 全部通过，才允许进入删除阶段；
  ``build_delete_list`` 额外传入 ``verify_report``，把校验未通过的文件从
  删除清单里剔除，避免「目标文件不可信 + 源文件被删」造成数据丢失。
* **删除前再问一次**：进入 ``await_delete_confirm`` 阶段时把真实数字
  （总数 / 回收站 / 永久删除 / 字节数）算好放进 ``deletePreview``。
"""

from __future__ import annotations

import os
from pathlib import Path
import threading
from typing import Any

from PySide6.QtCore import Property, QObject, QTimer, Signal, Slot

from app.core.marks import is_fav, parse_fav
from app.core.pipeline import (
    DeleteGuard,
    Job,
    StageReport,
    build_delete_list,
    run_copy_stage,
    run_delete_stage,
    run_verify_stage,
)

#: 收藏目标文件夹名：0 -> 「收藏」，1..9 -> 「收藏 N」
def favorite_dir_name(n: int) -> str:
    try:
        value = int(n)
    except Exception:
        value = 0
    if value <= 0:
        return "收藏"
    return "收藏 %d" % value


#: 阶段 -> 中文文案
STAGE_TEXT = {
    "idle": "待命",
    "planning": "正在生成清单…",
    "copying": "正在复制到收藏文件夹…",
    "verifying": "正在逐个校验…",
    "await_delete_confirm": "等待你确认删除…",
    "deleting": "正在删除…",
    "done": "处理完成",
    "cancelled": "已取消",
    "failed": "已停止处理",
}


def _human_size(num: int) -> str:
    """人类可读的字节数（供 Python 侧日志使用）。"""
    value = float(max(0, int(num)))
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024 or unit == "TB":
            return "%.1f %s" % (value, unit) if unit != "B" else "%d B" % int(value)
        value /= 1024.0
    return "%.1f TB" % value


class ProcessBridge(QObject):
    """QML 里的 ``ProcessBridge``（核对清单页的上下文对象）。"""

    # ------------------------------------------------------------------ 信号
    planChanged = Signal()
    confirmChanged = Signal()
    canStartChanged = Signal()
    stageChanged = Signal(str)
    progressChanged = Signal()
    verifyFailedChanged = Signal()
    deleteConfirmRequired = Signal()
    finished = Signal(bool, str)
    messageChanged = Signal()
    busyChanged = Signal(bool)
    #: 内部：流水线跑完（工作线程发出，切回主线程清标记）
    _pipelineDone = Signal()

    def __init__(self, media_model: Any, config: Any, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self.deletion_only = False
        self.categories_only = False
        self._media_model = media_model
        self._config = config

        self._plan: dict[str, Any] = self._empty_plan()
        self._large_approved = False
        self._confirm_step = 0
        self._stage = "idle"
        self._progress = 0.0
        self._progress_done = 0
        self._progress_total = 0
        self._stage_text = STAGE_TEXT["idle"]
        self._current_file = ""
        self._verify_failed: list[dict[str, Any]] = []
        self._delete_preview: dict[str, Any] = self._empty_preview()
        self._report: dict[str, Any] = {}
        self._message = ""

        # 行号索引：路径 -> MediaModel 行号（用于 setMark / unmark）
        self._rows: dict[str, int] = {}

        # 运行期状态
        self._cancel_event = threading.Event()
        self._decision = threading.Event()
        self._decision_value = ""
        self._delete_confirm = threading.Event()
        self._thread: threading.Thread | None = None
        self._running = False
        self._review_visible = False
        self._processed_ok: set[str] = set()
        # 「后台线程是否还活着」最后一次推给界面的值（心跳维护，见 _on_thread_tick）
        self._processing_state = False
        # 工作线程 -> 主线程：流水线结束后在主线程清掉已成功处理的标记
        self._pipelineDone.connect(self.clearProcessedMarks)

        # 线程存活心跳：线程一退出就立刻把 processing 刷成 False。
        # 之前只在 _set_stage 里推一次，而那次是在工作线程里算的（线程还活着），
        # 主线程刚好先收到通知的话，界面上会永远停在「处理中」——
        # 核对清单的「完成」按钮与右上角关闭都会因为 processing=true 而失灵，
        # 整个弹窗再也关不掉。
        self._thread_timer = QTimer(self)
        self._thread_timer.setInterval(100)
        self._thread_timer.timeout.connect(self._on_thread_tick)

        # 元信息逐个到达时重建清单：防抖，避免大文件夹下 O(n²) 抖动
        self._meta_timer = QTimer(self)
        self._meta_timer.setSingleShot(True)
        self._meta_timer.setInterval(200)
        # 元信息到达只做「已有条目字段更新」，不整表重扫（见 _update_meta）
        self._meta_timer.timeout.connect(self._update_meta)

        # 标记变化防抖：高速连删时每个标记都重建清单会逐项扫全表（很贵）；
        # 合并成一次，连续操作停下来后再重建。打开核对清单前会 refresh()。
        self._marks_timer = QTimer(self)
        self._marks_timer.setSingleShot(True)
        self._marks_timer.setInterval(120)
        self._marks_timer.timeout.connect(self._flush_marks_changed)

        # 缩略图到达后刷新清单里的 thumbUrl
        try:
            model = media_model
            if model is not None and hasattr(model, "thumbReady"):
                model.thumbReady.connect(self._on_thumb_ready)
        except Exception:
            pass

        # 元信息（类型 / 大小）到达后重新生成清单，避免清单里是旧数据。
        # 注意：只重建 plan，不重置确认步数，也不会触发 metaChanged（无死循环）。
        try:
            model = media_model
            if model is not None and hasattr(model, "metaChanged"):
                model.metaChanged.connect(self._on_meta_changed)
        except Exception:
            pass

        # 换文件夹：清单必须整体作废，确认进度全部归零（否则会在新文件夹的
        # 上下文里删除旧文件夹的文件，或把标记清到别的文件上）。
        try:
            model = media_model
            if model is not None and hasattr(model, "folderPathChanged"):
                model.folderPathChanged.connect(self._on_folder_changed)
        except Exception:
            pass

        # 标记变化：清单条目可能增删，需要重建（未运行且非元信息防抖路径）。
        try:
            model = media_model
            if model is not None and hasattr(model, "marksChanged"):
                model.marksChanged.connect(self._on_marks_changed)
        except Exception:
            pass

    # ------------------------------------------------------------------ 工具

    @staticmethod
    def _empty_plan() -> dict[str, Any]:
        return {
            "delete": [],
            "favorite": [],
            "large": [],
            "deleteCount": 0,
            "favoriteCount": 0,
            "largeCount": 0,
            "deleteBytes": 0,
            "favoriteBytes": 0,
        }

    def _threshold(self) -> int:
        try:
            mb = int(getattr(self._config, "large_file_mb", 1280) or 1280)
        except Exception:
            mb = 1280
        return max(1, mb) * 1024 * 1024

    def _limit_text(self, limit: int) -> str:
        """阈值文案：与设置页保持一致，统一用 MB（避免「1280 MB」和「1.2 GB」混用）。"""
        return "%d MB" % max(1, int(limit) // (1024 * 1024))

    def _empty_preview(self) -> dict[str, Any]:
        """删除前预览的初始形态。

        必须带上 ``limitText``：第 2 步的大文件开关和统计块在开始处理之前
        就要显示阈值，缺这个键会退化成字面量「阈值」。
        """
        return {
            "total": 0, "recycle": 0, "permanent": 0, "bytes": 0,
            "bytesText": _human_size(0),
            "limitText": self._limit_text(self._threshold()),
        }

    def _favorite_root(self) -> str:
        return str(getattr(self._config, "favorite_root", "") or "")

    def _categories(self) -> dict[str, dict]:
        """分类 id -> 分类定义（含 name / mode）。"""
        out: dict[str, dict] = {}
        try:
            cats = getattr(self._config, "favorite_categories", None)
        except Exception:
            cats = None
        if isinstance(cats, list):
            for item in cats:
                if isinstance(item, dict):
                    cid = str(item.get("id", ""))
                    if cid:
                        out[cid] = dict(item)
        return out

    def _category_of_state(self, state: str) -> dict:
        """标记状态 -> 分类定义；不是收藏标记时返回空字典。"""
        cid = parse_fav(state)
        if cid == "studio":
            return {"id": cid, "name": "入选", "mode": "copy"}
        if cid is None:
            return {}
        return self._categories().get(cid, {})

    @staticmethod
    def _fallback_category_name(cid: str) -> str:
        """分类定义缺失时的兜底文件夹名（旧版 legacy0..legacy9 -> 收藏 / 收藏 N）。"""
        text = str(cid or "").strip()
        if text.startswith("legacy"):
            suffix = text[len("legacy"):]
            if suffix.isdigit():
                return favorite_dir_name(int(suffix))
        return "收藏"

    def _size_of(self, path: str, fallback: int = 0) -> int:
        if fallback > 0:
            return int(fallback)
        try:
            return int(os.path.getsize(path))
        except OSError:
            return 0

    def _resolve_index(self, target: str) -> int | None:
        """按路径解析 MediaModel 当前有效行号；索引失效时重建一次。

        行号会因列表刷新而失效，直接用旧行号可能把标记清到别的文件上，
        因此用 ``model.get(index)["path"]`` 再核对一次路径。
        """
        model = self._media_model
        if model is None:
            return None
        index = self._rows.get(target)
        if index is not None:
            try:
                if str(model.get(int(index)).get("path")) == target:
                    return int(index)
            except Exception:
                pass
        # 旧行号已失效：重建路径 -> 行号索引后重查
        try:
            self._rows = self._build_plan()[1]
        except Exception:
            return None
        return self._rows.get(target)

    # ------------------------------------------------------------------ 属性

    def _get_plan(self) -> dict:
        return self._plan

    def _get_large_approved(self) -> bool:
        return bool(self._large_approved)

    def _get_confirm_step(self) -> int:
        return int(self._confirm_step)

    def _get_can_start(self) -> bool:
        if self._stage != "idle" or self._running or getattr(self._media_model, "loading", False):
            return False
        plan = self._plan
        if not plan:
            return False
        if self._confirm_step < 3:
            return False
        if int(plan.get("deleteCount", 0)) + int(plan.get("favoriteCount", 0)) <= 0:
            return False
        # 有大文件参与处理时，必须用户单独授权
        if self._large_in_plan() and not self._large_approved:
            return False
        return True

    def _get_stage(self) -> str:
        return self._stage

    def _get_progress(self) -> float:
        return float(self._progress)

    def _get_progress_done(self) -> int:
        return int(self._progress_done)

    def _get_progress_total(self) -> int:
        return int(self._progress_total)

    def _get_stage_text(self) -> str:
        return self._stage_text

    def _get_current_file(self) -> str:
        return self._current_file

    def _get_verify_failed(self) -> list:
        return self._verify_failed

    def _get_delete_preview(self) -> dict:
        return self._delete_preview

    def _get_report(self) -> dict:
        return self._report

    def _get_message(self) -> str:
        return self._message

    def _get_busy(self) -> bool:
        """是否处于「正在动磁盘 / 等待删除确认 / 校验失败待处理」阶段。"""
        return self._stage in (
            "copying", "verifying", "deleting", "await_delete_confirm", "failed",
        )

    def _get_processing(self) -> bool:
        """后台线程是否还活着（用于判断「现在能不能关弹窗」）。

        注意 ``stage == "failed"`` 有两种来源：校验失败时线程仍在等用户决定，
        异常兜底时线程已经退出。只有线程还活着才不允许直接关弹窗。
        """
        thread = self._thread
        return bool(thread is not None and thread.is_alive())

    def _get_waiting_decision(self) -> bool:
        """是否正卡在「必须由界面做选择」的等待上（删除前确认 / 校验失败三选一）。"""
        if self._stage == "await_delete_confirm":
            return True
        if self._stage == "failed":
            return self._get_processing()
        return False

    def _get_has_deletes(self) -> bool:
        """当前清单是否包含需要删除的源文件（待删除项或移动语义收藏项）。"""
        if len(self._plan.get("delete", [])) > 0:
            return True
        for entry in self._plan.get("favorite", []) or []:
            if entry.get("mode") == "move":
                return True
        return False

    def _set_message(self, text: str) -> None:
        # 同时作为 message 属性的 setter（QML 可直接赋值）与内部更新入口
        self._message = str(text or "")
        self.messageChanged.emit()

    plan = Property("QVariantMap", _get_plan, notify=planChanged)
    hasDeletes = Property(bool, _get_has_deletes, notify=planChanged)
    largeApproved = Property(bool, _get_large_approved, notify=confirmChanged)
    confirmStep = Property(int, _get_confirm_step, notify=confirmChanged)
    canStart = Property(bool, _get_can_start, notify=canStartChanged)
    stage = Property(str, _get_stage, notify=stageChanged)
    progress = Property(float, _get_progress, notify=progressChanged)
    progressDone = Property(int, _get_progress_done, notify=progressChanged)
    progressTotal = Property(int, _get_progress_total, notify=progressChanged)
    stageText = Property(str, _get_stage_text, notify=progressChanged)
    currentFile = Property(str, _get_current_file, notify=progressChanged)
    verifyFailed = Property("QVariantList", _get_verify_failed,
                            notify=verifyFailedChanged)
    deletePreview = Property("QVariantMap", _get_delete_preview,
                             notify=progressChanged)
    report = Property("QVariantMap", _get_report, notify=progressChanged)
    message = Property(str, _get_message, _set_message, notify=messageChanged)
    busy = Property(bool, _get_busy, notify=busyChanged)
    #: 线程是否存活 / 是否正在等用户决策（供 QML 决定按钮行为与面板显隐）
    processing = Property(bool, _get_processing, notify=busyChanged)
    waitingDecision = Property(bool, _get_waiting_decision, notify=busyChanged)

    # ------------------------------------------------------------------ 内部状态更新

    def _set_stage(self, stage: str) -> None:
        old_busy = self._get_busy()
        self._stage = str(stage or "idle")
        self._stage_text = STAGE_TEXT.get(self._stage, self._stage)
        self.stageChanged.emit(self._stage)
        self.canStartChanged.emit()
        self.progressChanged.emit()
        if self._get_busy() != old_busy:
            self.busyChanged.emit(self._get_busy())
        # processing / waitingDecision 也挂在 busyChanged 上，这里无条件再发一次，
        # 否则「线程已退出但 stage 仍是 failed」时界面收不到通知。
        self.busyChanged.emit(self._get_processing())

    def _on_thread_tick(self) -> None:
        """后台线程存活心跳（主线程定时器）。

        ``processing`` 的含义是「后台线程还活着，不允许直接关弹窗」。
        流水线结束时它是在工作线程里算出来的 —— 那时线程还没退出，
        算出来是 True。如果主线程先收到那次通知，界面上就会永远停在
        True：核对清单的「完成」「关闭」按钮全部失灵，整个弹窗再也关不掉，
        底下的工作区又是 disabled，看起来就是「删完文件软件卡死」。

        这里每 100ms 校正一次：线程一退出就立刻把 False 推给界面。
        """
        alive = self._get_processing()
        if alive == self._processing_state:
            if not alive:
                self._thread_timer.stop()
            return
        self._processing_state = alive
        self.busyChanged.emit(alive)
        if not alive:
            self._thread_timer.stop()

    def _set_progress(self, value: float) -> None:
        v = max(0.0, min(1.0, float(value)))
        if abs(v - self._progress) < 0.0005:
            return
        self._progress = v
        self.progressChanged.emit()

    def _set_current_file(self, path: str) -> None:
        name = str(path or "")
        if name:
            name = os.path.basename(name)
        if name != self._current_file:
            self._current_file = name
            self.progressChanged.emit()

    def _large_in_plan(self) -> bool:
        plan = self._plan
        for key in ("delete", "favorite"):
            for entry in plan.get(key, []) or []:
                if entry.get("isLarge"):
                    return True
        return False

    # ------------------------------------------------------------------ 清单生成

    @Slot(int, object)
    def _on_thumb_ready(self, media_id: int, image: object) -> None:
        """缩略图解码完成：更新清单里的缩略图地址。"""
        if not self._review_visible or self._running:
            return
        try:
            changed = False
            for key in ("delete", "favorite", "large"):
                for entry in self._plan.get(key, []) or []:
                    if entry.get("mediaId") == int(media_id):
                        url = ""
                        try:
                            url = str(self._media_model.thumbUrl(int(media_id)) or "")
                        except Exception:
                            url = ""
                        if url and entry.get("thumbUrl") != url:
                            entry["thumbUrl"] = url
                            changed = True
            if changed:
                self.planChanged.emit()
        except Exception:
            pass

    def _build_plan(self) -> tuple[dict, dict[str, int]]:
        plan = self._empty_plan()
        rows: dict[str, int] = {}
        model = self._media_model
        # 未命中缓存时，MediaModel 会暂时保留上个目录的行供界面过渡。
        if model is None or getattr(model, "loading", False):
            return plan, rows

        threshold = self._threshold()
        root = self._favorite_root()

        try:
            total = int(model.count)
        except Exception:
            total = 0

        seen_paths: set[str] = set()
        for index in (model.markedRows() if hasattr(model, "markedRows") else range(total)):
            try:
                data = model.get(index)
            except Exception:
                data = {}
            if not data:
                continue
            path = str(data.get("path") or "")
            if not path:
                continue
            norm_p = os.path.normcase(os.path.abspath(path))
            if norm_p in seen_paths:
                continue
            seen_paths.add(norm_p)
            mark = str(data.get("markState") or "")
            if self.categories_only and mark == "delete":
                continue
            if mark != "delete" and (self.deletion_only or mark == "fav:studio" or not is_fav(mark)):
                continue
            name = str(data.get("name") or os.path.basename(path))
            kind = str(data.get("kind") or "image")
            # 元信息未到达时 size 为 0，直接沿用，不在主线程 stat 磁盘
            #（为 0 时由 QML 显示「—」，等 metaChanged 到达再补）。
            size = int(data.get("size") or 0)
            media_id = int(data.get("mediaId") or 0)
            thumb = ""
            try:
                if media_id:
                    thumb = str(model.thumbUrl(media_id) or "")
            except Exception:
                thumb = ""
            rows[path] = index
            is_large = size > threshold
            marked = (mark == "delete") or is_fav(mark)

            # 只对已标记条目请求缩略图，避免大文件夹下无谓的解码/入队
            try:
                if media_id and marked:
                    model.requestThumb(index, 96)
            except Exception:
                pass

            if mark == "delete":
                plan["delete"].append({
                    "path": path,
                    "name": name,
                    "kind": kind,
                    "size": size,
                    "mtime": float(data.get("mtime") or 0),
                    "isLarge": is_large,
                    "thumbUrl": thumb,
                    "markState": mark,
                    "mediaId": media_id,
                })
            elif is_fav(mark):
                cat = self._category_of_state(mark)
                cid = parse_fav(mark) or ""
                if cat:
                    cat_name = str(cat.get("name", "")).strip() or "收藏"
                    mode = str(cat.get("mode", "move")).strip().lower()
                    if mode not in ("move", "copy"):
                        mode = "move"
                else:
                    # 找不到对应分类（例如旧版 fav0..fav9 分类已被删）时，
                    # 保守按「复制保留原图」处理，绝不默认成 move 误删原图。
                    cat_name = self._fallback_category_name(cid)
                    mode = "copy"
                if cid=="studio" and hasattr(self,"archive_subfolder"):
                    subfolder=self.archive_subfolder(media_id)
                    if subfolder:
                        cat_name=os.path.join(cat_name,subfolder)
                dest_dir = os.path.join(root, cat_name) if root else ""
                plan["favorite"].append({
                    "path": path,
                    "name": name,
                    "kind": kind,
                    "size": size,
                    "mtime": float(data.get("mtime") or 0),
                    "isLarge": is_large,
                    "thumbUrl": thumb,
                    "destDir": dest_dir,
                    "archiveRoot": root,
                    "destName": name,
                    "destFolder": cat_name,
                    "mode": mode,
                    "markState": mark,
                    "mediaId": media_id,
                })

            # 只列「已标记要处理」的大文件：未标记的文件不会被动，
            # 混进来会让「大文件」分区对着不会被删的文件说「将永久删除」。
            if is_large and marked:
                plan["large"].append({
                    "path": path,
                    "name": name,
                    "kind": kind,
                    "size": size,
                    "markState": mark,
                    "thumbUrl": thumb,
                    "mediaId": media_id,
                })

        if getattr(model,"physical",False):
            for entry in plan["delete"] + plan["favorite"]:
                entry["sourceStamp"] = str(model._items[rows[entry["path"]]].get("_stamp"))
        plan["deleteCount"] = len(plan["delete"])
        plan["favoriteCount"] = len(plan["favorite"])
        plan["largeCount"] = len(plan["large"])
        plan["deleteBytes"] = sum(int(e["size"]) for e in plan["delete"])
        plan["favoriteBytes"] = sum(int(e["size"]) for e in plan["favorite"])
        plan["thresholdBytes"] = threshold
        return plan, rows

    # ------------------------------------------------------------------ 槽：清单与确认

    @Slot()
    def _on_meta_changed(self) -> None:
        """MediaModel 元信息更新：防抖后只更新已有条目字段（保留确认进度）。"""
        if self._running:
            return
        if self._review_visible:
            self._meta_timer.start()

    def _rebuild_plan(self) -> None:
        """整表重建清单（标记变化 / 换文件夹时用）。

        清单内容一旦变化（多一张、少一张），之前走过的三步确认就作废：
        否则用户在第 3 步把清单撤空，界面会停在「第 3 步」却没有任何可点的
        执行按钮，只能靠「上一步」退回，看起来像卡死。
        """
        if self._running:
            return
        try:
            before = self._plan_membership(self._plan)
            self._plan, self._rows = self._build_plan()
            after = self._plan_membership(self._plan)
            if before != after:
                self._confirm_step = 0
                self._large_approved = False
                self.confirmChanged.emit()
            self.planChanged.emit()
            self.canStartChanged.emit()
        except Exception:
            pass

    @staticmethod
    def _plan_membership(plan: dict) -> tuple:
        """清单的「成员指纹」：路径 + 标记类型，用来判断确认进度是否还有效。"""
        if not plan:
            return ()
        items = []
        for key in ("delete", "favorite"):
            for entry in plan.get(key, []) or []:
                items.append((entry["path"], key, entry.get("markState"), entry.get("mode"),
                              entry.get("destDir"), entry.get("isLarge")))
        return tuple(sorted(items))

    def _update_meta(self) -> None:
        """元信息到达：只更新已有条目的 size/kind/thumbUrl，不整表重扫。

        只读 MediaModel 的内存数据，不 stat 磁盘、不请求缩略图，避免主线程 IO。
        """
        if self._running:
            return
        model = self._media_model
        if model is None:
            return
        threshold = self._threshold()
        changed = False
        approval_changed = False
        for key in ("delete", "favorite", "large"):
            for entry in self._plan.get(key, []) or []:
                # 只定位清单里已有的条目，不扫全表
                index = self._rows.get(str(entry.get("path") or ""))
                if index is None:
                    continue
                try:
                    data = model.get(int(index))
                except Exception:
                    continue
                if not data or str(data.get("path")) != str(entry.get("path")):
                    continue
                size = int(data.get("size") or 0)
                if key != "large":
                    entry["mtime"] = float(data.get("mtime") or 0)
                if size and size != int(entry.get("size") or 0):
                    entry["size"] = size
                    changed = True
                kind = str(data.get("kind") or "")
                if kind and kind != str(entry.get("kind") or ""):
                    entry["kind"] = kind
                    changed = True
                mid = int(entry.get("mediaId") or 0)
                if mid:
                    try:
                        url = str(model.thumbUrl(mid) or "")
                    except Exception:
                        url = ""
                    if url and url != str(entry.get("thumbUrl") or ""):
                        entry["thumbUrl"] = url
                        changed = True
                if key in ("delete", "favorite"):
                    is_large = size > threshold
                    if bool(entry.get("isLarge")) != is_large:
                        entry["isLarge"] = is_large
                        approval_changed = True
                        changed = True

        if not changed:
            return
        plan = self._plan
        # 大文件分区按「当前已标记且确认是大文件」的条目重建：
        # 元信息晚到时新发现的大文件必须补进分区，否则分区与计数会缺项。
        plan["large"] = [
            {
                "path": entry.get("path", ""),
                "name": entry.get("name", ""),
                "kind": entry.get("kind", ""),
                "size": int(entry.get("size") or 0),
                "markState": entry.get("markState", ""),
                "thumbUrl": entry.get("thumbUrl", ""),
                "mediaId": int(entry.get("mediaId") or 0),
            }
            for key in ("delete", "favorite")
            for entry in (plan.get(key, []) or [])
            if entry.get("isLarge")
        ]
        plan["deleteCount"] = len(plan["delete"])
        plan["favoriteCount"] = len(plan["favorite"])
        plan["largeCount"] = len(plan["large"])
        plan["deleteBytes"] = sum(int(e["size"]) for e in plan["delete"])
        plan["favoriteBytes"] = sum(int(e["size"]) for e in plan["favorite"])
        plan["thresholdBytes"] = threshold
        if approval_changed:
            self._large_approved = False
            self._confirm_step = 0
            self.confirmChanged.emit()
        self.planChanged.emit()
        self.canStartChanged.emit()

    @Slot()
    def _on_folder_changed(self) -> None:
        """换了文件夹：清单整体作废，确认进度与大文件授权全部归零。

        若当前正停留在处理结果页（done / cancelled），不主动冲掉结果弹窗，
        由用户在结果弹窗点击「完成」后再调用 refresh() 复位。
        """
        if self._running:
            return
        if self._stage in ("done", "cancelled"):
            return
        self._large_approved = False
        if self._review_visible:
            self.refresh()
        else:
            self._plan, self._rows = self._empty_plan(), {}
            self.resetConfirm()

    @Slot()
    def _on_marks_changed(self) -> None:
        """标记变化：清单条目可能增删，需要整表重建（运行中不处理）。

        连续标记时合并成一次重建（防抖），避免每删一张都全表扫描。
        """
        if self._running:
            return
        if self._review_visible:
            self._marks_timer.start()

    @Slot(bool)
    def setReviewVisible(self, visible):
        self._review_visible = bool(visible)
        if not visible:
            self._marks_timer.stop()
            self._meta_timer.stop()
            if not self._running:
                self.resetConfirm()
                self._plan, self._rows = self._empty_plan(), {}
                self.planChanged.emit()

    @Slot()
    def _flush_marks_changed(self) -> None:
        """防抖结束：真正重建清单。"""
        if self._running:
            return
        self._rebuild_plan()

    @Slot()
    def refresh(self) -> None:
        """重新读取标记并生成清单，确认步数与大文件授权归零。

        运行中禁止调用：工作线程还在按旧清单动磁盘，此时重建清单会把
        ``stage`` 打回 idle、确认步骤归零，界面与后台完全脱节。
        """
        if self._running:
            return
        try:
            self._marks_timer.stop()
        except Exception:
            pass
        self._plan, self._rows = self._build_plan()
        self._confirm_step = 0
        # 清单变了，之前的大文件授权必须重新勾选
        self._large_approved = False
        self._verify_failed = []
        self._delete_preview = self._empty_preview()
        self._set_stage("idle")
        self._set_progress(0.0)
        self._set_current_file("")
        self.planChanged.emit()
        self.verifyFailedChanged.emit()
        self.confirmChanged.emit()
        self.canStartChanged.emit()

    @Slot()
    def advanceConfirm(self) -> None:
        if self._confirm_step >= 3:
            return
        self._confirm_step += 1
        self.confirmChanged.emit()
        self.canStartChanged.emit()

    @Slot(int)
    def confirmAt(self, step: int) -> None:  # noqa: N802
        """严格按步骤顺序确认（1 -> 2 -> 3），防止重复点击 ① 直接完成全部步骤。"""
        target = int(step)
        if target != self._confirm_step + 1 or target < 1 or target > 3:
            return
        self._confirm_step = target
        self.confirmChanged.emit()
        self.canStartChanged.emit()

    def wait(self, timeout: float = 5.0) -> None:
        """等待后台处理线程安全退出（应用关闭时调用）。"""
        thread = self._thread
        if thread is not None and thread.is_alive():
            try:
                thread.join(timeout=max(0.1, float(timeout)))
            except Exception:
                pass

    @Slot(int)
    def confirmTo(self, step: int) -> None:  # noqa: N802
        """回退 / 跳转到指定确认步骤（只影响 UI 步骤，不触发任何文件操作）。"""
        try:
            s = int(step)
        except Exception:
            return
        self._confirm_step = max(0, min(3, s))
        self.confirmChanged.emit()
        self.canStartChanged.emit()

    @Slot()
    def resetConfirm(self) -> None:
        if self._confirm_step == 0:
            return
        self._confirm_step = 0
        self.confirmChanged.emit()
        self.canStartChanged.emit()

    @Slot(bool)
    def setLargeApproved(self, v: bool) -> None:
        value = bool(v)
        if value == self._large_approved:
            return
        self._large_approved = value
        self.confirmChanged.emit()
        self.canStartChanged.emit()

    @Slot(str)
    def unmark(self, path: str) -> None:
        """用户在清单里手动取消某一项的标记。"""
        if self._running:
            return
        target = str(path or "")
        if not target:
            return
        model = self._media_model
        if model is None:
            return
        # 先按路径核对行号，避免旧索引把标记清到别的文件上
        index = self._resolve_index(target)
        if index is None:
            return
        try:
            model.setMark(int(index), "")
        except Exception:
            return
        self.refresh()

    # ------------------------------------------------------------------ 槽：处理流程

    @Slot()
    def startProcessing(self) -> None:
        if self._running:
            self._set_message("已经在处理中，请等待当前批次完成")
            return
        if self._stage != "idle":
            return
        # 尚未触发的防抖更新也要纳入这次核对，不能用旧标记启动。
        if self._marks_timer.isActive():
            self._marks_timer.stop()
            self._rebuild_plan()
        if self._meta_timer.isActive():
            self._meta_timer.stop()
            self._update_meta()
        if not self._get_can_start():
            self._set_message("还不能开始处理，请先完成清单核对")
            return
        # 有收藏项但收藏根目录为空时，目标文件夹会缺失，直接前置拒绝
        if not self._favorite_root() and (self._plan.get("favorite") or []):
            self._set_message("请先指定归档目录（设置 → 存储与同步）" if hasattr(self, "archive_subfolder") else "请先在设置 → 收藏 里指定收藏根目录")
            return

        self._cancel_event = threading.Event()
        self._decision = threading.Event()
        self._decision_value = ""
        self._delete_confirm = threading.Event()
        self._processed_ok = set()
        self._verify_failed = []
        self._report = {}
        self._running = True
        self._set_message("")
        self._set_progress(0.0)
        self._set_current_file("")
        self._set_stage("copying")

        # 非守护线程：关闭窗口时若流水线还在跑，进程会等它结束（或取消后
        # 收尾），避免删到一半被强杀留下 .part 临时文件。
        thread = threading.Thread(target=self._run_pipeline, daemon=False,
                                  name="process-bridge")
        self._thread = thread
        # 启动存活心跳：线程退出后立刻把 processing 刷成 False
        self._processing_state = True
        self._thread_timer.start()
        thread.start()

    @Slot()
    def confirmDelete(self) -> None:
        if self._stage != "await_delete_confirm":
            return
        self._delete_confirm.set()

    @Slot()
    def skipFailedAndContinue(self) -> None:
        if self._stage != "failed":
            return
        self._decision_value = "skip"
        self._decision.set()

    @Slot()
    def retryVerify(self) -> None:
        if self._stage != "failed":
            return
        self._decision_value = "retry"
        self._decision.set()

    @Slot()
    def cancel(self) -> None:
        self._cancel_event.set()
        # 若正卡在等待用户决定 / 确认删除，直接唤醒等待
        self._decision_value = "cancel"
        self._decision.set()
        self._delete_confirm.set()

    @Slot()
    def clearProcessedMarks(self) -> None:
        """清掉已成功处理文件的标记。"""
        model = self._media_model
        if model is None:
            return
        indices = []
        for path in list(self._processed_ok):
            # 处理完成后列表可能已刷新：按路径核对行号，防止误清其他文件
            index = self._resolve_index(path)
            if index is None:
                continue
            indices.append(int(index))
        if hasattr(model, "setMarks"):
            model.setMarks(indices, "")
        else:
            for index in indices:
                model.setMark(index, "")
        self._processed_ok = set()

    # ------------------------------------------------------------------ 后台流水线

    def _on_progress(self, stage: str, done: int, total: int, path: str,
                     bytes_done: int, bytes_total: int) -> None:
        """来自工作线程的进度回调（直接写属性并发信号）。"""
        try:
            if bytes_total > 0:
                value = float(bytes_done) / float(bytes_total)
            elif total > 0:
                value = float(done) / float(total)
            else:
                value = 0.0
            self._set_progress(value)
            self._progress_done = int(done)
            self._progress_total = int(total)
            self.progressChanged.emit()
            self._set_current_file(str(path or ""))
        except Exception:
            pass

    def _report_to_dict(self, report: StageReport | None) -> dict:
        if report is None:
            return {"total": 0, "done": 0, "failed": 0, "bytesTotal": 0,
                    "bytesDone": 0, "results": []}
        results = []
        for item in report.results:
            results.append({
                "src": item.src,
                "action": item.action,
                "ok": bool(item.ok),
                "stage": item.stage,
                "dest": item.dest or "",
                "error": item.error,
                "note": item.note,
                "bytes": int(item.bytes),
            })
        return {
            "total": int(report.total),
            "done": int(report.done),
            "failed": int(report.failed),
            "cancelled": bool(report.cancelled),
            "bytesTotal": int(report.bytes_total),
            "bytesDone": int(report.bytes_done),
            "results": results,
        }

    def _run_pipeline(self) -> None:  # pragma: no cover - 线程内执行
        try:
            self._pipeline_body()
        except Exception as exc:
            self._running = False
            self._set_stage("failed")
            self._set_message("处理过程中出错：%s" % exc)
            # 异常收尾只清除已确认成功的项。
            try:
                self._pipelineDone.emit()
            except Exception:
                pass
            self.finished.emit(False, "处理过程中出错：%s" % exc)

    def _pipeline_body(self) -> None:  # pragma: no cover - 线程内执行
        plan = self._plan
        cancel = self._cancel_event
        limit = plan["thresholdBytes"]

        # 三步核对之后、任何复制之前冻结本批次源文件。元信息未到时不能
        # 将未知大小的文件直接升级为永久删除，即使其他大文件已经获批。
        sources = {}
        for entry in plan["delete"] + plan["favorite"]:
            if cancel.is_set():
                self._finish_cancelled()
                return
            path = entry["path"]
            st = os.stat(path)
            if entry.get("markState")=="fav:studio":
                base=Path(entry["archiveRoot"]).resolve()
                if not Path(entry["destDir"]).resolve().is_relative_to(base):
                    raise ValueError("归档目标不在指定目录中")
            if entry.get("sourceStamp") and entry["sourceStamp"] != str([st.st_size,st.st_mtime_ns,st.st_dev,st.st_ino]):
                raise ValueError(f"文件已替换，请刷新后重新核对：{path}")
            if entry.get("mode") == "copy":
                continue
            if ((entry["size"] and st.st_size != entry["size"])
                    or (not entry.get("sourceStamp") and entry.get("mtime")
                        and st.st_mtime != entry["mtime"])
                    or (st.st_size > limit and not entry["isLarge"])):
                raise ValueError(f"文件信息已变化，请重新核对：{path}")
            sources[path] = st

        fav_jobs = []
        delete_jobs = []
        for entry in plan.get("favorite", []) or []:
            fav_jobs.append(Job(
                src=str(entry["path"]),
                action=str(entry.get("mode", "move")),
                dest_dir=str(entry.get("destDir") or "") or None,
                size=int(entry.get("size") or 0),
            ))
        for entry in plan.get("delete", []) or []:
            delete_jobs.append(Job(
                src=str(entry["path"]),
                action="delete",
                dest_dir=None,
                size=int(entry.get("size") or 0),
            ))

        # ---------------- 阶段一：复制 ----------------
        if cancel.is_set():
            self._finish_cancelled()
            return
        self._set_stage("copying")
        self._set_progress(0.0)
        copy_report = run_copy_stage(
            fav_jobs, on_progress=self._on_progress, cancel=cancel)
        if copy_report.cancelled or cancel.is_set():
            self._finish_cancelled(copied=sum(1 for r in copy_report.results if r.ok))
            return

        # ---------------- 阶段二：全量校验 ----------------
        verify_report: StageReport | None = None
        verify_failed_srcs: set[str] = set()
        while True:
            if cancel.is_set():
                self._finish_cancelled(copied=sum(1 for r in copy_report.results if r.ok))
                return
            self._set_stage("verifying")
            self._set_progress(0.0)
            verify_report = run_verify_stage(
                copy_report.results,
                on_progress=self._on_progress, cancel=cancel)
            # 拷贝成功并不代表校验成功。取消时只清除已有可信副本的标记。
            self._processed_ok = {r.src for r in verify_report.results if r.ok}
            if verify_report.cancelled or cancel.is_set():
                self._finish_cancelled(copied=sum(1 for r in copy_report.results if r.ok))
                return
            verify_failed_srcs = {
                r.src for r in verify_report.results if not r.ok
            }
            if not verify_failed_srcs:
                self._verify_failed = []
                self.verifyFailedChanged.emit()
                break

            # 有失败：停下来交给用户决定
            # 注意：先 clear 再对外广播，避免用户点击太快被 clear 掉
            self._decision.clear()
            self._decision_value = ""
            if cancel.is_set():
                self._finish_cancelled(copied=len(self._processed_ok))
                return
            failures = []
            for item in verify_report.results:
                if item.ok:
                    continue
                failures.append({
                    "path": item.src,
                    "name": os.path.basename(item.src),
                    "error": item.error or "校验未通过",
                })
            self._verify_failed = failures
            self.verifyFailedChanged.emit()
            self._set_stage("failed")
            self._set_message("有 %d 个文件校验未通过，已停止处理" % len(failures))

            self._decision.wait()
            choice = "cancel" if cancel.is_set() else self._decision_value
            self._decision_value = ""
            if choice == "retry":
                # 保留旧副本，失败项重新复制到未占用的路径后再校验。
                retry_jobs = [j for j in fav_jobs if j.src in verify_failed_srcs]
                if not retry_jobs:
                    # 失败项已不在本次清单里，重试没有意义，按「跳过」收尾
                    break
                retry_report = run_copy_stage(
                    retry_jobs, on_progress=self._on_progress, cancel=cancel)
                if retry_report.cancelled or cancel.is_set():
                    self._finish_cancelled(
                        copied=sum(1 for r in copy_report.results if r.ok))
                    return
                # 用重试结果替换这批源文件的旧结果
                kept = [r for r in copy_report.results
                        if r.src not in verify_failed_srcs]
                copy_report.results = kept + list(retry_report.results)
                copy_report.total = len(copy_report.results)
                copy_report.done = copy_report.total
                copy_report.failed = sum(1 for r in copy_report.results if not r.ok)
                copy_report.snapshots.update(retry_report.snapshots)
                continue
            if choice == "skip":
                break
            # 其它一律视为取消
            self._finish_cancelled(copied=sum(1 for r in copy_report.results if r.ok))
            return

        # ---------------- 阶段三 & 四：删除前询问与删除 ----------------
        if cancel.is_set():
            self._finish_cancelled(copied=sum(1 for r in copy_report.results if r.ok))
            return
        excluded: list[str] = []
        delete_items = build_delete_list(
            copy_report.results, delete_jobs,
            verify_report=verify_report, out_excluded=excluded)
        if delete_items:
            moves = {r.src: r for r in verify_report.results if r.ok and r.action == "move"}
            direct = {job.src for job in delete_jobs}
            guards = {
                path: DeleteGuard(sources[path], None if path in direct else moves[path])
                for path, _ in delete_items
            }
            preview = self._compute_preview(guards, limit)
            if cancel.is_set():
                self._finish_cancelled(copied=len(self._processed_ok))
                return
            self._delete_preview = preview
            self.progressChanged.emit()
            # 每批都有独立的 Event。这里清空它会丢失预览期间发出的取消信号。
            self._set_stage("await_delete_confirm")
            self.deleteConfirmRequired.emit()

            self._delete_confirm.wait()
            if cancel.is_set():
                self._finish_cancelled(copied=sum(1 for r in copy_report.results if r.ok))
                return
            if self._stage != "await_delete_confirm":
                # 用户在弹窗里点了取消
                self._finish_cancelled(copied=sum(1 for r in copy_report.results if r.ok))
                return

            self._set_stage("deleting")
            self._set_progress(0.0)
            # 始终使用本批核对时的阈值，不能因设置更新改成永久删除。
            delete_report = run_delete_stage(
                delete_items, on_progress=self._on_progress, cancel=cancel,
                recycle_bin_max_bytes=limit,
                snapshots=copy_report.snapshots, guards=guards)
            self._processed_ok.update(r.src for r in delete_report.results if r.ok)
            self._processed_ok.difference_update(r.src for r in delete_report.results if not r.ok)
            if delete_report.cancelled or cancel.is_set():
                # 删除阶段取消：已删的删掉了（不可撤销），据实告知
                self._finish_cancelled(
                    deleted=sum(1 for r in delete_report.results if r.ok),
                    copied=sum(1 for r in copy_report.results if r.ok))
                return
        else:
            # 仅包含「复制保留原文件」(fav0) 等无需删除的项：直接跳过删除确认与删除阶段。
            # 注意 StageReport 的 total 是必填参数：漏掉会在收尾时抛 TypeError，
            # 让一趟本来成功的收藏流程最后报「处理过程中出错」。
            delete_report = StageReport(stage="delete", total=0)

        # ---------------- 汇总 ----------------
        copy_bad = [r for r in copy_report.results if not r.ok]
        delete_ok = [r for r in delete_report.results if r.ok]
        delete_bad = [r for r in delete_report.results if not r.ok]
        verify_bad = [r for r in (verify_report.results if verify_report else [])
                      if not r.ok]

        delete_bad_srcs = {r.src for r in delete_bad}
        # 只有「复制成功且校验通过、删除也成功」才算彻底成功：
        # 移动类收藏是一次逻辑操作，不能再把复制和删除各算一次成功。
        copy_ok = [
            r for r in copy_report.results
            if r.ok and r.src not in verify_failed_srcs
            and r.src not in delete_bad_srcs
        ]
        copy_srcs = {r.src for r in copy_report.results}
        # 纯标记删除项（不参与复制）的删除成功单独计数
        marked_delete_ok = [r for r in delete_ok if r.src not in copy_srcs]

        self._processed_ok = set(r.src for r in copy_ok)
        self._processed_ok.update(r.src for r in marked_delete_ok)

        succeeded = len(copy_ok) + len(marked_delete_ok)
        failed = len(copy_bad) + len(verify_failed_srcs) + len(delete_bad)
        skipped = len(excluded)

        self._report = {
            "copy": self._report_to_dict(copy_report),
            "verify": self._report_to_dict(verify_report),
            "delete": self._report_to_dict(delete_report),
            "excluded": list(excluded),
            "succeeded": succeeded,
            "failed": failed,
            "skipped": skipped,
        }
        self.progressChanged.emit()
        self._running = False
        self._set_stage("done")
        self._set_progress(1.0)
        summary = "处理完成：成功 %d 个，失败 %d 个" % (succeeded, failed)
        failures = delete_bad or verify_bad or copy_bad
        if failures:
            first = failures[0]
            summary += f"\n{os.path.basename(first.src)}：{first.error}"
        self._set_message(summary)
        self._pipelineDone.emit()
        self.finished.emit(failed == 0, summary)

    def _compute_preview(self, guards: dict[str, DeleteGuard], limit: int) -> dict:
        total = len(guards)
        recycle = 0
        permanent = 0
        total_bytes = 0
        for guard in guards.values():
            size = guard.source.st_size
            total_bytes += size
            if size > limit:
                permanent += 1
            else:
                recycle += 1
        return {
            "total": total,
            "recycle": recycle,
            "permanent": permanent,
            "bytes": total_bytes,
            "bytesText": _human_size(total_bytes),
            "limitText": self._limit_text(limit),
        }

    def _finish_cancelled(self, deleted: int = 0, copied: int = 0) -> None:
        """取消收尾：按实际已删除 / 已复制数量显示文案，不谎报「均未删除」。"""
        self._running = False
        self._set_stage("cancelled")
        if deleted > 0:
            msg = ("已取消处理；本次已删除 %d 个文件（不可撤销），其余文件未动；"
                   "已复制到归档目录的 %d 个文件被保留" % (deleted, copied))
        else:
            msg = "已取消处理；源文件均未删除，已复制到归档目录的文件被保留"
        self._set_message(msg)
        # 与成功收尾一致：把已经处理掉的文件的标记清掉，避免用户重新核对时
        # 再跑一遍、在收藏目录里生成「xxx (1).jpg」这类重复副本。
        self._pipelineDone.emit()
        self.finished.emit(False, "已取消处理")
