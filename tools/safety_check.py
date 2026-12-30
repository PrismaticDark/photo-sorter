"""Regression checks using an isolated library and simulated photo files."""
import errno
import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from PySide6.QtCore import QCoreApplication

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.bridge import ai_bridge as ai
from app.core import pipeline
from app.core.develop import export_files
from app.core.library import LibraryStore, identity
from app.core.thumbs import ThumbCache


class SafetyCheck(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QCoreApplication.instance() or QCoreApplication([])

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = root
        self.enterContext(patch.multiple(ai, CONFIGS_FILE=root/"cfg.json",
            RESULTS_FILE=root/"results.json", REJECT_LOG_FILE=root/"log.json"))
        self.jpg = root/"photo.jpg"
        self.raw = root/"photo.nef"
        self.jpg.write_bytes(b"jpg")
        self.raw.write_bytes(b"raw")
        self.rows = [dict(path=str(self.jpg)), dict(path=str(self.raw))]
        self.model = SimpleNamespace(count=2, get=self.rows.__getitem__, folderPath=str(root))
        self.bridge = ai.AiBridge(self.model)
        self.bridge._reject_root = lambda: str(root/"Rejected")
        self.bridge._store_result(str(self.jpg), "red", "test", pair_raw=str(self.raw))
        self.bridge._save_timer.stop()

    def test_move_collision(self):
        dest = self.root/"target.jpg"
        publish = pipeline.publish_file
        def race(src, name):
            if Path(name) == dest:
                dest.write_bytes(b"other")
            publish(src, name)
        with patch.object(pipeline, "publish_file", race):
            actual = pipeline.move_unique(str(self.jpg), str(dest), identity(self.jpg))
        self.assertEqual(dest.read_bytes(), b"other")
        self.assertEqual(Path(actual).read_bytes(), b"jpg")
        self.assertFalse(self.jpg.exists())

    def test_cross_volume(self):
        publish = pipeline.publish_file
        def cross(src, dest):
            if Path(src) == self.jpg:
                raise OSError(errno.EXDEV, "different volumes")
            publish(src, dest)
        with patch.object(pipeline, "publish_file", cross):
            with patch.object(pipeline, "_fingerprint", side_effect=["a", "b"]):
                with self.assertRaises(OSError):
                    pipeline.move_unique(str(self.jpg), str(self.root/"bad.jpg"), identity(self.jpg))
            self.assertEqual(self.jpg.read_bytes(), b"jpg")
            actual = pipeline.move_unique(str(self.jpg), str(self.root/"ok.jpg"), identity(self.jpg))
        self.assertEqual(Path(actual).read_bytes(), b"jpg")
        self.assertFalse(self.jpg.exists())

    def test_archive_changed_after_preview(self):
        self.bridge._similar_groups = [dict(id=1, paths=[str(self.jpg), str(self.raw)])]
        self.bridge._archive_stamps = {os.path.normcase(str(p)): identity(p)
                                       for p in (self.jpg, self.raw)}
        self.raw.write_bytes(b"replacement")
        result = self.bridge.archiveSimilarGroups([1])
        self.assertEqual((result["ok"], result["failed"]), (0, 2))
        self.assertTrue(self.jpg.exists() and self.raw.exists())

    def test_failed_move_report(self):
        with patch.object(ai, "move_unique", side_effect=PermissionError("locked")):
            result = self.bridge.rejectLevels(["red"])
        self.assertEqual(result["failed"], 2)
        self.assertIn("locked", result["message"])

    def test_export_write_failure(self):
        dest = self.root/"out"
        row = dict(path=str(self.jpg), kind="image", _stamp=identity(self.jpg))
        with patch("app.core.develop.publish_file", side_effect=OSError("full")):
            result = export_files([(row, {}, [])], dest, False, [])
        self.assertEqual(len(result["failed"]), 1)
        self.assertFalse(list(dest.iterdir()))

    def test_nested_library(self):
        path = self.root/"library.json"
        path.write_text(json.dumps(dict(options=dict(scheme=999, bindings={"0":None},
            profiles=[None]), tabs={"album":dict(filters=None)}, tags={"bad":None})))
        store = LibraryStore(path)
        self.addCleanup(store.close)
        self.assertEqual(store.options["scheme"], 0)
        self.assertEqual(store.options["bindings"], {})
        self.assertEqual(store.tabs["album"]["folder"], "album")
        self.assertEqual(store.tabs["album"]["filters"], {})
        self.assertFalse(store.tags)

    def test_replace(self):
        self.assertEqual(self.bridge.aiLevelOf(str(self.jpg)), "red")
        new = self.root/"new.jpg"
        new.write_bytes(b"new")
        ns = self.jpg.stat().st_mtime_ns
        os.utime(new, ns=(ns, ns))
        os.replace(new, self.jpg)
        self.assertEqual(self.bridge.resultForPath(str(self.jpg)), {})
        self.assertEqual(self.bridge.aiLevelOf(str(self.jpg)), "")
        self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 0)
        self.assertTrue(self.jpg.exists() and self.raw.exists())

    def test_scope(self):
        self.model.count = 1
        self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 1)
        self.assertTrue(self.raw.exists())

    def test_cross_folder_pair(self):
        other = self.root/"other"/self.raw.name
        other.parent.mkdir()
        self.raw.rename(other)
        self.rows[1]["path"] = str(other)
        self.bridge._store_result(str(self.jpg), "red", "test", pair_raw=str(other))
        self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 1)
        self.assertTrue(other.exists())

    def test_changed_during_review(self):
        path = str(self.jpg)
        self.bridge._batch_stamps = {os.path.normcase(path): identity(path)}
        self.bridge._running = True
        self.jpg.write_bytes(b"changed")
        self.bridge._store_result(path, "red", "late result")
        self.assertEqual(self.bridge.resultForPath(path), {})

    def test_legacy_undo(self):
        log = dict(operations=[dict(moves=[dict(src=str(self.root/"original.jpg"),
                                                dst=str(self.jpg))])])
        self.assertTrue(self.bridge._save_reject_log(log))
        self.assertEqual(self.bridge.undoReject()["failed"], 1)
        self.assertTrue(self.jpg.exists())

    def test_pair(self):
        self.assertTrue(self.bridge._save_results())
        self.bridge._load_results()
        self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 2)

    def test_undo_does_not_adopt_replacement_raw(self):
        self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 2)
        self.raw.write_bytes(b"unreviewed")
        self.assertEqual(self.bridge.undoReject()["ok"], 2)
        self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 1)
        self.assertEqual(self.raw.read_bytes(), b"unreviewed")
        self.assertEqual((self.root/"photo (1).nef").read_bytes(), b"raw")

    def test_undo_recovers_pair_and_history(self):
        for _ in range(2):
            self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 2)
            self.assertEqual(self.bridge.undoReject()["ok"], 2)
        self.assertEqual(len(self.bridge._load_reject_log()["history"]), 2)

    def test_changed_raw(self):
        self.raw.write_bytes(b"changed")
        self.assertEqual(self.bridge.rejectLevels(["red"])["ok"], 1)
        self.assertTrue(self.raw.exists())

    def test_bad_results(self):
        row = next(iter(self.bridge._results.values()))
        ai.RESULTS_FILE.write_text(json.dumps(dict(results=dict(
            bad=dict(row, mtime="not a number"), good=row))))
        self.bridge._load_results()
        self.assertEqual(self.bridge.aiLevelOf(str(self.jpg)), "red")

    def test_model_cache(self):
        self.bridge._store_result(str(self.jpg), "green", "ok", model="m", prompt_sig="p")
        self.assertTrue(self.bridge._save_results())
        self.bridge._load_results()
        row = next(iter(self.bridge._results.values()))
        self.assertEqual((row["model"], row["prompt_sig"]), ("m", "p"))

    def test_archive(self):
        self.bridge._similar_groups = [dict(id=1, paths=[str(self.jpg), str(self.raw)])]
        self.assertEqual(self.bridge.archiveSimilarGroups(["invalid"])["ok"], 0)
        self.assertTrue(self.jpg.exists())
        result = self.bridge.archiveSimilarGroups([1])
        self.assertEqual((result["ok"], result["failed"]), (2, 0))
        move = self.bridge._load_reject_log()["operations"][-1]["moves"][0]
        dest = Path(move["dst"])
        dest.write_bytes(b"new content")
        undo = self.bridge.undoReject()
        self.assertEqual((undo["ok"], undo["failed"]), (1, 1))
        self.assertEqual(dest.read_bytes(), b"new content")
        self.assertFalse(self.jpg.exists())
        self.assertTrue(self.raw.exists())

    def test_motion_directory(self):
        from app.core.capture import motion_file
        self.jpg.with_suffix(".mov").mkdir()
        with self.assertRaises(ValueError):
            motion_file(self.jpg, self.root)

    def test_long_png_header(self):
        from app.core.decoder import is_animated_image
        from PIL import Image, PngImagePlugin
        info = PngImagePlugin.PngInfo()
        for i in range(70):
            info.add_text(str(i), "text")
        path = self.root/"animation.png"
        Image.new("RGB", (4, 4), "red").save(path, save_all=True, pnginfo=info,
            append_images=[Image.new("RGB", (4, 4), "blue")], duration=100)
        self.assertTrue(is_animated_image(path))

    def test_invalid_library(self):
        path = self.root/"library.json"
        path.write_text('{"options":null,"records":[],"tabs":null}')
        store = LibraryStore(path)
        self.addCleanup(store.close)
        self.assertEqual(store.options["theme"], 0)
        self.assertEqual(store.tabs, {})

    def test_cache(self):
        cache = ThumbCache(self.root/"cache", max_mb=1)
        self.addCleanup(cache.close)
        for action in (cache._evict, cache.clear):
            cache._db.execute("INSERT INTO thumbs(key,file,bytes) VALUES(?,?,?)",
                              ("a"*24, str(self.jpg), 2**21))
            action()
            self.assertEqual(self.jpg.read_bytes(), b"jpg")

    def test_export(self):
        ns = 1234567890123456700
        os.utime(self.raw, ns=(ns, ns))
        dest = self.root/"output"
        row = dict(path=str(self.raw), kind="raw", _stamp=identity(self.raw))
        result = export_files([(row, {}, [])], dest, False, [])
        self.assertEqual(result["failed"], [])
        self.assertEqual(identity(self.raw)[:2], identity(dest/self.raw.name)[:2])

    def test_rotate_crop(self):
        from app.bridge.studio import Studio
        from app.core.develop import render
        from PIL import Image
        original = Image.new("RGB", (100, 60), "red")
        original.paste("blue", (50, 0, 100, 60))
        edits = dict(rotation=0, crop=[0, 0, .5, 1])
        for _ in range(4):
            edits = Studio.rotatedEdits(None, edits)
            self.assertEqual(render(original, edits, []).getcolors(), [(3000, (255, 0, 0))])
        self.assertEqual(edits, dict(rotation=0, crop=[0, 0, .5, 1]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
