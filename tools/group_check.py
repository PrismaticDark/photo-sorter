"""Offscreen workspace integration. Uses a disposable home and generated photos."""
import json
import os
import sys
import tempfile
import time
from pathlib import Path

from e2e_check import (Q_ARG, QGuiApplication, QMetaObject, QPoint, QQmlApplicationEngine,
                       QTest, QUrl, Qt, QML_DIR, find_by_object_name, find_child, pump,
                       _WARNINGS, _ERRORS, _handler, qInstallMessageHandler)
from PIL import Image, ImageDraw
from PySide6.QtGui import QWheelEvent
from PySide6.QtCore import QPointF


def invoke(obj, method, *args):
    assert QMetaObject.invokeMethod(obj, method, Qt.DirectConnection,
                                    *(Q_ARG("QVariant", arg) for arg in args))


def until(condition, timeout=10):
    start = time.monotonic()
    while not condition():
        pump(25)
        assert time.monotonic() - start < timeout, condition


def run(home):
    from main import Runtime
    from app.bridge.icon_provider import SvgIconProvider
    from app.core.photo_groups import GroupBook
    qInstallMessageHandler(_handler)
    app = QGuiApplication(sys.argv)
    runtime = Runtime()
    mm = runtime.media_model
    viewer = runtime.viewer_bridge
    classifier = viewer.classification
    classifier.message.connect(print)
    settings = runtime.settings_bridge
    engine = QQmlApplicationEngine()
    engine.addImportPath(str(QML_DIR))
    runtime.install_context(engine)
    engine.addImageProvider("thumb", mm.thumbProvider())
    engine.addImageProvider("viewer", viewer.imageProvider())
    engine.addImageProvider("ai", runtime.ai_bridge.imageProvider())
    engine.addImageProvider("icon", SvgIconProvider(QML_DIR / "glass" / "icons"))
    engine.load(QUrl.fromLocalFile(str(QML_DIR / "Main.qml")))
    window = engine.rootObjects()[0]
    runtime.attach(window)
    content = find_child(window, "MainContent")
    ws = find_by_object_name(window, "workspaceView")
    grid = find_by_object_name(ws, "gridView")
    album = home / "burst"
    sub = album / "folder"
    sub.mkdir(parents=True)
    for i in range(180):
        image = Image.new("RGB", (320, 220), "#125576")
        draw = ImageDraw.Draw(image)
        draw.ellipse((65, 30, 185, 150), fill="#ffbb52")
        draw.text((136, 91), str(i), fill="#14181f")
        image.save(album / f"DSC{i:03d}.jpg")
        if i < 9:
            image.save(sub / f"mini{i}.jpg")
    Image.new("RGB", (320, 220), "red").save(album / "single.jpg")
    try:
        previews = []
        mm.folderPreviewReady.connect(lambda path, count, edge, urls: previews.append(len(urls)))
        runtime.app_bridge.openWorkspace(str(album))
        invoke(content, "setScreen", "canvas")
        until(lambda: grid.property("count") == 182 and classifier.ready)
        pump(600)
        print("folder", previews)
        invoke(ws, "recognize")
        assert ws.property("gathering") and classifier.progress >= 0
        start = time.monotonic()
        counts, live, liveChanges, prevCount = [], 0, 0, grid.property("count")
        while ws.property("gathering"):
            pump(30)
            now = grid.property("count")
            counts.append(now)
            if classifier.progress >= 0:
                live += 1
                if now < prevCount:
                    liveChanges += 1
            prevCount = now
            assert time.monotonic() - start < 6
        pump(250)
        print("grid", counts, "live", live, "liveChanges", liveChanges,
              "seconds", round(time.monotonic()-start-.25, 2))
        assert live >= 1 and liveChanges >= 1 and counts == sorted(counts, reverse=True)
        assert grid.property("count") == 3
        assert classifier.progress < 0 and classifier.path.exists()
        assert len(classifier.book.groups[0]["ids"]) == 180
        # 流式识别中途取消：临时聚拢立即撤回，恢复原有 3 项（组 + 单张 + 文件夹）
        invoke(ws, "recognize")
        assert ws.property("gathering") and classifier.progress >= 0
        pump(120)
        invoke(ws, "recognize")
        until(lambda: classifier.progress < 0 and not ws.property("gathering"))
        pump(250)
        assert grid.property("count") == 3 and len(classifier.book.groups[0]["ids"]) == 180
        # 识别后视图里再次识别：自动展开为平铺起点再流式聚拢，结束后折叠回 3 项
        invoke(ws, "recognize")
        assert ws.property("gathering") and classifier.progress >= 0
        until(lambda: not ws.property("gathering"), 15)
        pump(250)
        assert classifier.progress < 0 and grid.property("count") == 3
        assert len(classifier.book.groups[0]["ids"]) == 180
        ids = classifier.book.groups[0]["ids"][:]
        settings.setClassification("folder", "tiles")
        pump(500)
        print("previews", previews)
        if "--capture" in sys.argv:
            window.grabWindow().save("group-check.png")
        assert 1 in previews and 9 in previews
        def point(col):
            return grid.mapToScene(QPoint(int(ws.property("cellW")*(col+.5)), 85)).toPoint()
        def current():
            return ws.property("items").toVariant()[0]["mediaId"]
        for delta in [-120]*15 + [120]*4:
            event = QWheelEvent(QPointF(point(1)), QPointF(point(1)), QPoint(), QPoint(0, delta),
                                Qt.NoButton, Qt.NoModifier, Qt.NoScrollPhase, False)
            app.sendEvent(window, event)
            pump(12)
        print("wheel", current(), ids[11])
        assert current() == ids[11]
        QTest.mouseClick(window, Qt.LeftButton, Qt.ControlModifier, point(1))
        invoke(ws, "batchMark", "pending")
        assert mm.pendingCount == 1 and mm.markOf(11) == "pending"
        viewer.undoWorkspace()
        settings.setClassification("scope", "group")
        invoke(ws, "batchMark", "delete")
        runtime.process_bridge.refresh()
        assert len(runtime.process_bridge.plan["delete"]) == 180
        viewer.undoWorkspace()
        invoke(ws, "batchMark", "fav:" + settings.categoryList[0]["id"])
        runtime.process_bridge.refresh()
        assert len(runtime.process_bridge.plan["favorite"]) == 180
        viewer.undoWorkspace()
        print("Current/group marks and review OK")
        QTest.mouseClick(window, Qt.RightButton, Qt.NoModifier, point(1))
        pump(350)
        assert grid.property("count") == 182 and ws.property("expanded")
        invoke(ws, "handleBack")
        pump(350)
        assert grid.property("count") == 3
        invoke(ws, "clearSelection")
        QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, point(1))
        pump(350)
        assert content.property("screen") == "viewer" and viewer.count == 180
        invoke(content, "setScreen", "canvas")
        pump(350)
        for mode in ["floating", "workspace"]:
            settings.setClassification("opening", mode)
            QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, point(1))
            pump(350)
            assert grid.property("count") == 180 and ws.property("inside")
            invoke(ws, "handleBack")
            pump(350)
        classifier.edit("cover", [ids[11]])
        classifier.edit("remove", [ids[12]])
        pump(250)
        assert current() == ids[11]
        settings.setClassification("animation", "off")
        invoke(ws, "recognize")
        until(lambda: classifier.progress < 0)
        pump(200)
        assert classifier.book.groups[0]["cover"] == ids[11] and ids[12] in classifier.book.excluded
        snapshot = classifier.path
        old = album / "DSC011.jpg"
        renamed = album / "newname.jpg"
        old.rename(renamed)
        rows = [(i, str(p)) for i, p in enumerate(album.glob("*.jpg"), 1000)]
        book, files = GroupBook.load(snapshot, str(album), rows)
        assert files[book.groups[0]["cover"]][0] == renamed.name
        assert len(book.excluded) == 1
        print("Manual edits, re-analysis and rename OK")
        mm.setFolder(str(sub))
        until(lambda: classifier.ready and mm.count == 9)
        assert not classifier.book.groups
        mm.setFolder(str(album))
        until(lambda: classifier.ready and bool(classifier.book.groups))
        pump(300)
        assert mm.pathOfMediaId(classifier.book.groups[0]["cover"]) == str(renamed)
        classifier.edit("dissolve", [classifier.book.groups[0]["cover"]])
        invoke(ws, "recognize")
        until(lambda: classifier.progress < 0)
        assert not classifier.book.groups
        classifier.edit("clear", [])
        assert not classifier.hasEdits
        classifier.edit("undo", [])
        assert classifier.book.excluded
        print("Restore, isolation, dissolve and undo OK")
        # 多组流式识别：三组同色连拍 + 5 张独立照片，识别中边聚拢、完成即折叠
        settings.setClassification("animation", "adaptive")
        mixed = home / "mixed"
        mixed.mkdir()
        for gi, color in enumerate(("#b33", "#3b3", "#33b")):
            for j in range(8):
                im = Image.new("RGB", (200, 140), color)
                ImageDraw.Draw(im).text((60, 50), f"{gi}-{j}", fill="#fff")
                im.save(mixed / f"g{gi}_{j}.jpg")
        for j, color in enumerate(("#111", "#eee", "#a5a", "#5aa", "#aa5")):
            Image.new("RGB", (200, 140), color).save(mixed / f"s{j}.jpg")
        mm.setFolder(str(mixed))
        until(lambda: classifier.ready and mm.count == 29)
        pump(250)
        invoke(ws, "recognize")
        assert ws.property("gathering") and classifier.progress >= 0
        until(lambda: not ws.property("gathering"), 15)
        pump(300)
        assert classifier.progress < 0
        assert sorted(len(g["ids"]) for g in classifier.book.groups) == [8, 8, 8]
        assert grid.property("count") == 8
        print("Multi-group streaming OK")
        assert not _ERRORS and not _WARNINGS
    finally:
        del engine
        runtime.shutdown()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="groups_", ignore_cleanup_errors=True) as tmp:
        os.environ["USERPROFILE"] = os.environ["HOME"] = tmp
        run(Path(tmp))
