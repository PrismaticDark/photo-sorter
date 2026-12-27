"""本地选片进度。只保存标记和位置，绝不恢复处理任务或授权。"""
from __future__ import annotations

import json
import os
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PySide6.QtCore import QObject, QTimer, Signal

from app.core.marks import is_fav


def _key(path: str) -> str:
    return os.path.normcase(os.path.abspath(path))


def _save(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf8",
                                     delete=False, suffix=".tmp") as f:
        tmp = Path(f.name)
        json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
        f.flush()
        os.fsync(f.fileno())
    try:
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


class Session(QObject):
    failed = Signal(str)

    def __init__(self, path: Path, parent=None):
        super().__init__(parent)
        self.path = path
        self._writer = ThreadPoolExecutor(1, thread_name_prefix="progress")
        self._timer = QTimer(self)
        self._timer.setSingleShot(True)
        self._timer.timeout.connect(self.flush)
        self._closed = False
        try:
            data = json.loads(path.read_text(encoding="utf8"))
        except (OSError, ValueError):
            data = {}
        if not isinstance(data, dict):
            data = {}
        self.marks = data.get("marks", {})
        self.positions = data.get("positions", {})
        if not isinstance(self.marks, dict):
            self.marks = {}
        if not isinstance(self.positions, dict):
            self.positions = {}
        self.last = str(data.get("last") or "")

    def dirty(self):
        # 连续操作期间也定期提交，不等最后一次按键。
        if not self._closed and not self._timer.isActive():
            self._timer.start(350)

    def remember(self, path):
        if path and path != self.last:
            self.last = path
            self.positions[_key(os.path.dirname(path))] = path
            self.dirty()

    def position(self, folder):
        return str(self.positions.get(_key(folder), "")) if folder else ""

    def record(self, path, state, stamp=None):
        key = _key(path)
        if state:
            try:
                if stamp is None:
                    st = os.stat(path)
                    stamp = [st.st_size, st.st_mtime_ns, st.st_dev, st.st_ino]
                self.marks[key] = [state, *stamp]
            except OSError:
                self.marks.pop(key, None)
        else:
            self.marks.pop(key, None)
        self.dirty()

    def restore(self, path, stamp=None):
        key = _key(path)
        record = self.marks.get(key)
        if not isinstance(record, list) or len(record) != 5:
            return ""
        if stamp is None:
            try:
                st = os.stat(path)
                stamp = [st.st_size, st.st_mtime_ns, st.st_dev, st.st_ino]
            except OSError:
                return ""
        state = record[0]
        if (record[1:] == stamp
                and (state in ("delete", "pending") or is_fav(state))):
            return state
        self.marks.pop(key, None)
        self.dirty()
        return ""

    def flush(self):
        if self._closed:
            return
        self._timer.stop()
        data = dict(last=self.last, positions=self.positions.copy(),
                    marks=self.marks.copy())
        future = self._writer.submit(_save, self.path, data)
        future.add_done_callback(self._done)

    def _done(self, result):
        if result.exception():
            self.failed.emit("无法保存选片进度：" + str(result.exception()))

    def close(self):
        if not self._closed:
            if self._timer.isActive():
                self.flush()
            self._closed = True
            self._writer.shutdown(wait=True)
