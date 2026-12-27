"""Local-only burst analysis and atomic, undoable group edits."""
from __future__ import annotations

import copy
import json
import os
from pathlib import Path

from PySide6.QtCore import QObject, Property, Qt, Signal, Slot, QTimer

from app.core.config import CONFIG_DIR_NAME
from app.core.engine import get_engine, Priority
from app.core.photo_groups import GroupBook, identify, log_path


class GroupBridge(QObject):
    changed = Signal(str)
    hasRecordChanged = Signal()
    progressChanged = Signal()
    summaryChanged = Signal()
    message = Signal(str)
    archiveReady = Signal("QVariantList")
    # 流式识别：每分析完一小批照片就发出当前的临时分组（[[mediaId...], ...]），
    # QML 收到后在识别进行中同步播放聚拢动画。
    partialGroups = Signal("QVariantList")
    _returned = Signal(int, str, object)
    _advanced = Signal(int, int)
    _stream = Signal(int, int, object)

    def __init__(self, model, config, parent):
        super().__init__(parent)
        self.model = model
        self.directory = Path(getattr(config, "path", Path.home() / CONFIG_DIR_NAME / "config.json")).parent
        self.folder = ""
        self.book = GroupBook()
        self._history = []
        self._files = {}
        self._generation = 0
        self._progress = -1
        self._ready = False
        self._summary = ""
        self.path = None
        self._returned.connect(self._finish, Qt.QueuedConnection)
        self._advanced.connect(self._advance, Qt.QueuedConnection)
        self._stream.connect(self._apply_stream, Qt.QueuedConnection)
        self._timer = QTimer(self, singleShot=True, interval=0)
        self._timer.timeout.connect(self.restore)
        for signal in ("modelReset", "folderPathChanged", "loadingChanged"):
            if hasattr(model, signal):
                getattr(model, signal).connect(self.invalidate)
        self._timer.start()

    progress = Property(int, lambda self: self._progress, notify=progressChanged)
    ready = Property(bool, lambda self: self._ready, notify=progressChanged)
    summary = Property(str, lambda self: self._summary, notify=summaryChanged)
    canUndo = Property(bool, lambda self: bool(self._history), notify=changed)
    hasEdits = Property(bool, lambda self: bool(self.book.groups or self.book.excluded), notify=changed)
    snapshot = Property(str, lambda self: json.dumps(self.book.groups), notify=changed)
    # 是否已有本地识别/分组记录（以落盘日志是否存在为准：识别过但无相似组也算已有记录）
    hasRecord = Property(bool, lambda self: bool(self._ready and self.path is not None and self.path.exists()),
                         notify=hasRecordChanged)

    def _set_summary(self, text):
        text = str(text or "")
        if text != self._summary:
            self._summary = text
            self.summaryChanged.emit()

    def invalidate(self):
        self._generation += 1
        self._progress = -1
        self._ready = False
        self._history.clear()
        self.book = GroupBook()
        self._files = {}
        self._set_summary("")
        self.progressChanged.emit()
        self.hasRecordChanged.emit()
        self.changed.emit("reset")
        self._timer.start()

    def restore(self):
        self.folder = getattr(self.model, "folderPath", "")
        if not self.folder or self.model.loading:
            return
        self.path = log_path(self.directory, self.folder)
        if not self.path.exists():
            self._ready = True
            self.progressChanged.emit()
            self.hasRecordChanged.emit()
            return
        rows = [(m["mediaId"], m["path"]) for m in json.loads(self.model.snapshotJson())]
        self._submit("restore", GroupBook.load, self.path, self.folder, rows)

    def _submit(self, kind, fn, *args):
        gen = self._generation
        get_engine().submit(fn, *args, lane=Priority.BACKGROUND, name="groups-" + kind,
                            on_done=lambda result: self._returned.emit(gen, kind, result),
                            on_error=lambda exc: self._returned.emit(gen, kind, exc))

    @Slot()
    def cancel(self):
        if self._progress >= 0:
            self._generation += 1
            self._progress = -1
            self._set_summary("已取消本次分析，原有分组保持不变")
            self.progressChanged.emit()

    @Slot(int, int)
    def _advance(self, gen, percent):
        if gen == self._generation and self._progress >= 0:
            self._progress = percent
            self.progressChanged.emit()

    @Slot("QVariantList", bool)
    def recognize(self, ids, physical):
        self._recognize(ids, physical, False)

    @Slot("QVariantList", bool, bool)
    def recognizeStreaming(self, ids, physical, stream):
        self._recognize(ids, physical, bool(stream))

    def _recognize(self, ids, physical, stream):
        if not self._ready or self._progress >= 0 or self.model.loading:
            return
        rows = {m["mediaId"]: m for m in json.loads(self.model.snapshotJson())}
        if set(ids) != rows.keys():
            self.message.emit("请清除筛选后再识别整个目录")
            return
        photos = [rows[mid] for mid in ids if rows[mid]["kind"] != "video"]
        order = [p["mediaId"] for p in photos]
        rank = {mid: i for i, mid in enumerate(order)}
        locked = set(self.book.excluded)
        for group in self.book.groups:
            if group.get("manual"):
                locked.update(group.get("ids", ()))
        self._generation += 1
        self._progress = 0
        self._set_summary("正在分析 %d 张照片…（仅在本机）" % len(photos))
        self.progressChanged.emit()
        self._submit("physical" if physical else "auto", self._analyze,
                     self._generation, photos, locked, rank, order, stream)

    @Slot(int, int, object)
    def _apply_stream(self, gen, percent, groups):
        if gen != self._generation or self._progress < 0:
            return
        if percent > self._progress:
            self._progress = min(99, percent)
            self.progressChanged.emit()
        self.partialGroups.emit(groups)

    def _analyze(self, generation, photos, locked=None, rank=None, order=None, stream=False):
        from app.core.photo_analysis import (load_preview, hist_signature, grid_signature,
                                             cluster_bursts, dhash, exif_shot_time)
        total = len(photos)
        if order is None:
            order = [p["mediaId"] for p in photos]
        if rank is None:
            rank = {mid: i for i, mid in enumerate(order)}
        locked = locked or set()

        # 按当前展示顺序分析：中途得到的临时分组就是已扫描前缀里的分组，封面
        # （组内排位最靠前的照片）一旦出现就不会再变，新成员也总排在封面之后，
        # 正好契合聚拢动画的“向封面聚拢”模型；最终落盘仍按原顺序组装签名，
        # 与旧版结果完全一致。
        marks = set()
        if stream and total > 2:
            for mark in (2, 4, 8):
                if mark < total:
                    marks.add(mark)
            step = max(8, total // 48)
            mark = 8 + step
            while mark < total:
                marks.add(mark)
                mark += step
        sig_by_mid, files = {}, {}
        last_groups = []
        for pos, row in enumerate(photos):
            if generation != self._generation:
                return None
            mid, path = row["mediaId"], row["path"]
            record = identify(path)
            if record:
                files[mid] = record
            try:
                pixels = load_preview(path, max_edge=192)
                if pixels is not None and record and record == identify(path):
                    stamp = row.get("shotTime") or exif_shot_time(path)
                    sig_by_mid[mid] = dict(id=mid, path=path, shot_time=stamp,
                                           hist=hist_signature(pixels), grid=grid_signature(pixels),
                                           dhash=dhash(pixels))
            except Exception:
                pass
            done = pos + 1
            if done % 8 == 0 or done == total:
                self._advanced.emit(generation, min(99, int(100 * done / total)))
            if stream and done in marks:
                current = [sig_by_mid[m] for m in order if m in sig_by_mid]
                clusters = cluster_bursts(current, min_group=2, max_group=total,
                                          tiers=((10, .65), (180, .80)), anchor_min=.58)
                groups = []
                for cluster in clusters:
                    if len(cluster) <= 1:
                        continue
                    ids = sorted((item["id"] for item in cluster if item["id"] not in locked),
                                 key=lambda mid: rank.get(mid, 1 << 60))
                    if len(ids) > 1:
                        groups.append(ids)
                groups.sort(key=lambda ids: rank.get(ids[0], 1 << 60))
                if groups and groups != last_groups:
                    last_groups = groups
                    self._stream.emit(generation, min(100, int(100 * done / total)), groups)
        signatures = [sig_by_mid[m] for m in order if m in sig_by_mid]
        if photos and not signatures:
            raise ValueError("没有可读取的照片，已保留原分类")
        clusters = cluster_bursts(signatures, min_group=2, max_group=total,
                                  tiers=((10, .65), (180, .80)), anchor_min=.58)
        return [[p["id"] for p in c] for c in clusters if len(c) > 1], files, order

    @Slot(int, str, object)
    def _finish(self, gen, kind, result):
        if gen != self._generation or result is None:
            return
        self._progress = -1
        if isinstance(result, Exception):
            self._set_summary("分析失败，原有分组未改动：" + str(result))
            self.message.emit("分类失败，原日志未改动：" + str(result))
        elif kind == "restore":
            self.book, self._files = result
            self._ready = True
            self.changed.emit("restore")
            self.hasRecordChanged.emit()
        else:
            clusters, files, order = result
            if any(files.get(mid) != record for mid, record in self._files.items()):
                self._set_summary("照片已发生变化，本次分析未应用")
                self.message.emit("照片已发生变化，请刷新目录后重新识别")
            else:
                self._files = files
                candidate = copy.deepcopy(self.book)
                candidate.recognize(clusters, order)
                if kind == "physical":
                    self.archiveReady.emit(candidate.groups)
                    groups = len(candidate.groups)
                    members = sum(len(g.get("ids", [])) for g in candidate.groups)
                    self._set_summary("已分析 %d 张 · 找到 %d 组相似照片（共 %d 张）" % (len(order), groups, members)
                                      if groups else "已分析 %d 张 · 未发现相似照片分组" % len(order))
                else:
                    self._commit(candidate, "auto")
                    if self.book is candidate:
                        groups = len(candidate.groups)
                        members = sum(len(g.get("ids", [])) for g in candidate.groups)
                        if groups:
                            self._set_summary("已分析 %d 张 · 发现 %d 组相似照片（共 %d 张）· 可撤销本次分组"
                                              % (len(order), groups, members))
                        else:
                            self._set_summary("已分析 %d 张 · 未发现相似照片分组" % len(order))
                    else:
                        self._set_summary("分析完成，但结果未保存，原分组保持不变")
        self.progressChanged.emit()

    def _commit(self, candidate, action):
        try:
            candidate.save(self.path, self.folder, self._files)
        except (OSError, KeyError, ValueError) as exc:
            self.message.emit("未保存，已保留原分类：" + str(exc))
            return
        if action == "undo":
            self._history.pop()
        else:
            self._history.append(self.book)
            self._history = self._history[-20:]
        self.book = candidate
        if action == "undo":
            self._set_summary("已撤销上一次分组操作")
        elif action != "auto":
            self._set_summary("")
        self.changed.emit(action)
        self.hasRecordChanged.emit()

    @Slot(str, "QVariantList")
    def edit(self, action, ids):
        if not self._ready or self._progress >= 0 or self.model.loading:
            return
        if action == "undo":
            if self._history:
                self._commit(self._history[-1], action)
            return
        if action != "clear" and not ids:
            return
        for mid in ids:
            row = self.model.indexOfMediaId(mid)
            if row < 0 or self.model.get(row)["kind"] == "video":
                self.message.emit("请只选择当前目录中的照片")
                return
            if mid not in self._files:
                record = identify(self.model.pathOfMediaId(mid))
                if not record:
                    self.message.emit("照片已移动，请刷新目录")
                    return
                self._files[mid] = record
        candidate = copy.deepcopy(self.book)
        try:
            candidate.edit(action, ids)
        except ValueError as exc:
            self.message.emit(str(exc))
            return
        self._commit(candidate, action)
