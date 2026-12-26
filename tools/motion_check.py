"""Frame timing probe for the local 180-photo sample set, using an isolated user profile."""
import os
import sys
import tempfile
import time
from pathlib import Path

from e2e_check import (Q_ARG, QGuiApplication, QMetaObject, QQmlApplicationEngine,
                       QUrl, Qt, QML_DIR, find_by_object_name, find_child, pump,
                       _WARNINGS, _ERRORS, _handler, qInstallMessageHandler)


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
    album = Path("tools/_out/测试图库").resolve()
    assert album.is_dir()
    ring = find_by_object_name(window, "viewerRing")
    from PySide6.QtCore import QTimer
    from statistics import median, pstdev
    times, positions = [], []
    def record():
        times.append(time.perf_counter())
        positions.append(ring.property("centerPos"))
    def report(label):
        dt = [(y-x)*1000 for x,y in zip(times,times[1:])]
        if not dt:
            return
        print(label, "frames", len(dt), "median/p95/max(ms)", [round(v,2) for v in (median(dt), sorted(dt)[int(.95*len(dt))], max(dt))], "over 32 ms",sum(t>32 for t in dt))
        if label=="viewer":
            speed = [1000*(positions[i+1]-positions[i])/gap for i,gap in enumerate(dt) if i>16 and gap>2]
            print("frames speed",round(median(speed),2),"std",round(pstdev(speed),2), "stopped",sum(v==0 for v in speed),len(speed))
        times.clear()
        positions.clear()
    try:
        runtime.app_bridge.openWorkspace(str(album))
        invoke(content,"setScreen","canvas")
        until(lambda: grid.property("count") > 180 and classifier.ready)
        pump(800)
        window.afterAnimating.connect(record)
        invoke(ws,"recognize")
        until(lambda: ws.property("gathering"))
        times.clear()
        positions.clear()
        pump(3900)
        report("gather")
        until(lambda: not ws.property("gathering"),20)
        pump(300)
        print("final",grid.property("count"))
        ids=classifier.book.groups[0]["ids"]
        assert len(ids)==180
        invoke(content,"openSequenceInViewer",ids[0],ids)
        pump(700)
        times.clear()
        positions.clear()
        ticks=[]
        viewer.currentChanged.connect(lambda i:ticks.append(time.perf_counter()))
        timer=QTimer()
        timer.setTimerType(Qt.PreciseTimer)
        timer.timeout.connect(viewer.next)
        timer.start(12)
        pump(3000)
        timer.stop()
        report("viewer")
        gaps = [(b-a)*1000 for a,b in zip(ticks,ticks[1:])][4:]
        print("navigation step median and std",round(median(gaps),2),round(pstdev(gaps),2),"steps",len(gaps))
        pump(480)
        assert abs(ring.property("centerPos")-viewer.currentIndex)<.002
        assert not _WARNINGS and not _ERRORS
    finally:
        window.afterAnimating.disconnect(record)
        del engine
        runtime.shutdown()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="motion_", ignore_cleanup_errors=True) as tmp:
        os.environ["USERPROFILE"] = os.environ["HOME"] = tmp
        run(Path(tmp))
