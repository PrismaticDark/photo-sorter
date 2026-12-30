"""运行 python tools/process_check.py。所有文件均来自临时目录，模拟回收站。"""

import os
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from PySide6.QtCore import QCoreApplication

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.bridge import process_bridge
from app.core import pipeline


class Model:
    def __init__(self):
        self.rows = []

    @property
    def count(self):
        return len(self.rows)

    def get(self, index):
        return self.rows[index]

    def setMark(self, index, mark):
        self.rows[index]["markState"] = mark


class ProcessCheck(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QCoreApplication.instance() or QCoreApplication([])

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.trash = Mock()
        self.enterContext(patch.dict(sys.modules, {
            "send2trash": SimpleNamespace(send2trash=self.trash),
        }))
        self.model = Model()
        self.config = SimpleNamespace(
            large_file_mb=1, favorite_root=str(self.root),
            favorite_categories=[dict(id="move", name="saved", mode="move"),
                                 dict(id="copy", name="saved", mode="copy")],
        )
        self.bridge = process_bridge.ProcessBridge(self.model, self.config)
        self.addCleanup(self.stop)

    def stop(self):
        self.bridge.cancel()
        self.bridge.wait(3)
        self.app.processEvents()
        self.assertFalse(self.bridge.processing)

    def add(self, mark="delete", data=b"old"):
        path = self.root / f"{self.model.count}.jpg"
        path.write_bytes(data)
        self.model.rows.append(dict(
            path=str(path), size=len(data), mtime=path.stat().st_mtime, markState=mark,
        ))
        return path

    def start(self, expected="await_delete_confirm", approve=False):
        self.bridge.refresh()
        for step in (1, 2, 3):
            self.bridge.confirmAt(step)
        self.bridge.setLargeApproved(approve)
        self.assertTrue(self.bridge.canStart)
        self.bridge.startProcessing()
        deadline = time.monotonic() + 4
        while self.bridge.stage != expected and self.bridge.processing and time.monotonic() < deadline:
            self.app.processEvents()
            time.sleep(0.005)
        self.assertEqual(self.bridge.stage, expected, self.bridge.message)

    def finish(self, stage="done"):
        self.bridge.wait(3)
        self.app.processEvents()
        self.assertFalse(self.bridge.processing)
        self.assertEqual(self.bridge.stage, stage, self.bridge.message)

    def test_recycle_cannot_become_permanent(self):
        path = self.add()
        self.start()
        self.assertEqual(self.bridge.deletePreview["permanent"], 0)
        path.write_bytes(b"x" * (1024 * 1024 + 1))
        self.bridge.confirmDelete()
        self.finish()
        self.assertTrue(path.exists())
        self.trash.assert_not_called()
        self.assertEqual(self.bridge.report["failed"], 1)
        self.assertEqual(self.model.get(0)["markState"], "delete")

    def test_replacement_with_same_size_and_time(self):
        path = self.add()
        self.start()
        stamp = path.stat().st_mtime_ns
        path.rename(self.root / "original.jpg")
        path.write_bytes(b"new")
        os.utime(path, ns=(stamp, stamp))
        self.bridge.confirmDelete()
        self.finish()
        self.trash.assert_not_called()
        self.assertEqual(self.bridge.report["failed"], 1)

    def test_unlisted_large_file_stops_before_delete(self):
        self.add(data=b"x" * (1024 * 1024 + 1))
        self.model.get(0).update(size=0, mtime=0)
        self.start("failed")
        self.finish("failed")
        self.assertIn("重新核对", self.bridge.message)
        self.trash.assert_not_called()

    def test_confirmed_threshold_is_frozen(self):
        self.config.large_file_mb = 2
        path = self.add(data=b"x" * (1024 * 1024 + 1))
        self.start()
        self.config.large_file_mb = 1
        self.bridge.confirmDelete()
        self.finish()
        self.trash.assert_called_once_with(str(path))

    def test_approved_large_file_only(self):
        large = self.add(data=b"x" * (1024 * 1024 + 1))
        normal = self.add()
        self.start(approve=True)
        self.assertEqual(self.bridge.deletePreview["permanent"], 1)
        self.bridge.confirmDelete()
        self.finish()
        self.assertFalse(large.exists())
        self.trash.assert_called_once_with(str(normal))

    def test_missing_or_modified_move_destination(self):
        missing = self.add("fav:move")
        modified = self.add("fav:move")
        normal = self.add("fav:move")
        self.start()
        saved = self.root / "saved"
        (saved / missing.name).rename(saved / "renamed.jpg")
        (saved / modified.name).write_bytes(b"new")
        self.bridge.confirmDelete()
        self.finish()
        self.trash.assert_called_once_with(str(normal))
        self.assertEqual(self.bridge.report["failed"], 2)
        self.assertIn("已保留原文件", self.bridge.message)
        self.assertEqual([r["markState"] for r in self.model.rows], ["fav:move", "fav:move", ""])

    def test_cancel_after_verify_failure(self):
        bad = self.add("fav:move")
        self.add("fav:copy")

        def damage(results, **kwargs):
            Path(results[0].dest).write_bytes(b"bad")
            return pipeline.run_verify_stage(results, **kwargs)

        with patch.object(process_bridge, "run_verify_stage", damage):
            self.start("failed")
            self.bridge.cancel()
            self.finish("cancelled")
        self.assertTrue(bad.exists())
        self.assertEqual((self.root / "saved" / bad.name).read_bytes(), b"bad")
        self.assertEqual([r["markState"] for r in self.model.rows], ["fav:move", ""])
        self.trash.assert_not_called()

    def test_source_changed_after_copy(self):
        src = self.add("fav:copy")
        job = pipeline.Job(str(src), "copy", str(self.root / "saved"))
        result = pipeline.run_copy_stage([job]).results
        src.write_bytes(b"edited")
        self.assertEqual(pipeline.run_verify_stage(result).failed, 1)
        self.assertEqual(Path(result[0].dest).read_bytes(), b"old")
        self.assertEqual(src.read_bytes(), b"edited")

    def test_destination_claimed_at_commit(self):
        src = self.add("fav:copy")
        folder = self.root / "saved"
        op = "rename" if os.name == "nt" else "link"
        commit = getattr(os, op)
        def race(part, dest):
            if Path(dest) == folder / src.name:
                Path(dest).write_bytes(b"other")
            return commit(part, dest)
        with patch.object(os, op, race):
            result = pipeline.run_copy_stage([pipeline.Job(str(src), "copy", str(folder))])
        self.assertEqual(result.failed, 0)
        self.assertEqual((folder / src.name).read_bytes(), b"other")
        self.assertEqual(Path(result.results[0].dest).read_bytes(), b"old")
        self.assertFalse(list(folder.glob("*.part")))

    def test_nanosecond_stamp_overrides_rounded_seconds(self):
        path = self.add()
        ns = 1700000000000000600
        os.utime(path, ns=(ns, ns))
        st = path.stat()
        self.model.physical = True
        self.model._items = self.model.rows
        self.model.rows[0].update(mtime=st.st_mtime_ns / 1e9,
            _stamp=[st.st_size, st.st_mtime_ns, st.st_dev, st.st_ino])
        self.start()
        self.bridge.cancel()
        self.finish("cancelled")

    def test_cancel_is_terminal_until_refresh(self):
        self.add()
        self.start()
        self.bridge.cancel()
        self.finish("cancelled")
        self.assertFalse(self.bridge.canStart)
        self.bridge.startProcessing()
        self.finish("cancelled")
        self.bridge.refresh()
        self.assertEqual(self.bridge.confirmStep, 0)
        self.assertFalse(self.bridge.canStart)

    def test_cancel_while_rechecking_move(self):
        path = self.add("fav:move")
        self.start()
        fingerprint = pipeline._fingerprint

        def interrupted(*args, **kwargs):
            self.bridge.cancel()
            return fingerprint(*args, **kwargs)

        with patch.object(pipeline, "_fingerprint", interrupted):
            self.bridge.confirmDelete()
            self.finish("cancelled")
        self.assertTrue(path.exists())
        self.trash.assert_not_called()

    def test_cancel_during_preview(self):
        self.add()
        entered = threading.Event()
        resume = threading.Event()
        compute = self.bridge._compute_preview

        def delayed(*args):
            entered.set()
            resume.wait(3)
            return compute(*args)

        with patch.object(self.bridge, "_compute_preview", delayed):
            self.bridge.refresh()
            for step in (1, 2, 3):
                self.bridge.confirmAt(step)
            self.bridge.startProcessing()
            try:
                self.assertTrue(entered.wait(2))
                self.bridge.cancel()
            finally:
                resume.set()
            self.finish("cancelled")
        self.trash.assert_not_called()


if __name__ == "__main__":
    unittest.main(verbosity=2)
