"""Exercise the default Studio UI with a disposable profile and QTest events."""
import faulthandler, os, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
(ROOT / "tools/_out").mkdir(exist_ok=True)
tmp = tempfile.TemporaryDirectory(dir=ROOT / "tools/_out")
home = Path(tmp.name)
os.environ.update(USERPROFILE=str(home), HOME=str(home), QT_QPA_PLATFORM="offscreen")
faulthandler.enable()
from PySide6.QtCore import QUrl, QObject
from PySide6.QtWidgets import QApplication
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuickControls2 import QQuickStyle
from main import Runtime, QML_DIR
from app.bridge.studio import Studio
from app.bridge.icon_provider import SvgIconProvider

QQuickStyle.setStyle("Basic")
app = QApplication([])
from PySide6.QtGui import QFontDatabase
for font in ['msyh.ttc','msyhbd.ttc','seguisym.ttf','segoeui.ttf']:
    QFontDatabase.addApplicationFont('C:/Windows/Fonts/'+font)
runtime = Runtime()
runtime.missing_optional = []
engine = QQmlApplicationEngine()
engine.addImportPath(str(QML_DIR))
runtime.install_context(engine)
engine.addImageProvider("thumb", runtime.media_model.thumbProvider())
engine.addImageProvider("viewer", runtime.viewer_bridge.imageProvider())
engine.addImageProvider("ai", runtime.ai_bridge.imageProvider())
engine.addImageProvider("icon", SvgIconProvider(QML_DIR / "glass" / "icons"))
studio = Studio(runtime)
engine.rootContext().setContextProperty("Studio", studio)
engine.load(QUrl.fromLocalFile(str(QML_DIR / "studio/StudioWindow.qml")))
roots = engine.rootObjects()
assert roots, "QML 加载失败"
window = roots[0]
studio.attach(window)
from PySide6.QtTest import QTest
from PySide6.QtGui import QImage, QWindow
from PySide6.QtCore import Qt,QPoint

def check_setup(folder, hit, key):
    from unittest.mock import patch
    from app.core.library import LibraryStore
    from PySide6.QtWidgets import QFileDialog

    def saved_options(path):
        db = LibraryStore(path)
        db.close()
        return db.options

    legacy = home / "old-library.json"
    legacy.write_text('{"options":{"language":2}}')
    assert saved_options(legacy)["setupComplete"]
    studio.restore()
    QTest.qWait(530)
    assert studio.modal == "setup"
    assert window.visibility() == QWindow.FullScreen
    key(Qt.Key_F11)
    assert window.visibility() == QWindow.Windowed and studio.modal == "setup"
    assert window.width() >= window.minimumWidth() and window.height() >= window.minimumHeight()
    window.resize(1000,640)
    QTest.qWait(100)
    assert not saved_options(studio.db.path)["setupComplete"]
    guide = window.findChild(QObject, "setupGuide")
    sample = window.findChild(QObject, "setupPhoto")
    hit("sampleStar1")
    assert sample.property("stars") == 2
    key(Qt.Key_F)
    assert sample.property("flag") == "pick" and not studio.db.records
    key(Qt.Key_K, Qt.ControlModifier)
    assert studio.modal == "setup"
    hit("setupNext")
    assert guide.property("step") == 1
    assert not studio.finishSetup(str(folder/"missing"))
    assert studio.setupDrop(QUrl.fromLocalFile(str(folder)).toString()) == str(folder)
    with patch.object(QFileDialog, "getExistingDirectory", side_effect=[str(folder), ""]):
        hit("setupFolder")
        hit("setupFolder")
    assert guide.property("folder") == str(folder) and not studio.root
    hit("setupNext")
    hit("setupColor6")
    assert runtime.settings_bridge.theme == "darkMidnight"
    hit("setupClaritySlider")
    assert abs(runtime.config.glass_clarity - 50) <= 1
    assert window.findChild(QObject, "sampleGlass").property("clarity") == runtime.config.glass_clarity / 100
    hit("setupBack")
    assert guide.property("folder") == str(folder)
    key(Qt.Key_Right)
    hit("setupNext")
    hit("setup_advance")
    assert studio.opt["advance"]
    hit("setup_advance")
    hit("setupMoreGroups")
    hit("setup_animation_1")
    assert runtime.config.classification["animation"] == "fast"
    hit("setup_animation_0")
    hit("setupNext")
    hit("setup_scheme_1")
    key(Qt.Key_P)
    assert sample.property("flag") == ""
    hit("setup_scheme_0")
    hit("setupNext")
    hit("setup_quality_1")
    assert not runtime.config.viewer_original_nav and runtime.config.quality_mode == "auto"
    hit("setup_quality_0")
    hit("setupNext")
    hit("setupNext")
    assert guide.property("step") == 7
    hit("setupNext")
    assert not studio.modal and studio.root == str(folder)
    key(Qt.Key_F11)
    assert window.visibility() == QWindow.FullScreen
    window.maximize()
    QTest.qWait(100)
    assert window.visibility() == QWindow.Windowed and window.width() == 1000
    QTest.qWait(500)
    assert saved_options(studio.db.path)["setupComplete"]
    window.run("settings")
    QTest.qWait(550)
    hit("replaySetup")
    assert studio.modal == "setup"
    hit("setupSkip")
    assert not studio.modal and studio.root == str(folder)
    print("PASS first run, sample shortcuts, setup, workspace, saved profile and replay")

def check():
    folder = home / "图库"
    folder.mkdir()
    for i in range(18):
        pic = QImage(2400, 1600, QImage.Format_RGB32) if i == 0 else QImage(320, 220, QImage.Format_RGB32)
        pic.fill(0xff224488 + 10*i)
        assert pic.save(str(folder / f"IMG_{i:02}.jpg"))
    s = studio
    def click(i, mod=Qt.NoModifier, button=Qt.LeftButton, double=False):
        w,h = grid.property("cellWidth"), grid.property("cellHeight")
        pt = grid.mapToScene(QPoint(int(w*(i+.5)),int(h/2))).toPoint()
        (QTest.mouseDClick if double else QTest.mouseClick)(window,button,mod,pt)
        QTest.qWait(55)
    def key(k,mod=Qt.NoModifier):
        QTest.keyClick(window,k,mod)
        QTest.qWait(50)
    def wait_for(predicate, timeout=1200):
        for _ in range(timeout//20):
            if predicate():
                return True
            QTest.qWait(20)
        return predicate()
    def visible_items(name, item=None):
        item = window.contentItem() if item is None else item
        if not item.isVisible():
            return []
        results = [item] if item.objectName()==name else []
        for child in item.childItems():
            results.extend(visible_items(name, child))
        return results
    def hit(name, index=0):
        item = visible_items(name)[index]
        point = item.mapToScene(QPoint(int(item.width()/2),int(item.height()/2))).toPoint()
        QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, point)
        QTest.qWait(100)
    check_setup(folder, hit, key)
    assert wait_for(lambda: len(s.grid)==18 and not s.media.loading, 5000)
    QTest.qWait(250)
    grid = window.findChild(QObject, "photoGrid")
    assert grid
    a,b,c,d = s.grid[:4]
    click(0)
    assert s.selection()==[a] and s.view["mode"]=="grid"
    QTest.qWait(250)
    rotate = visible_items("gridRotate")[0]
    point = rotate.mapToScene(QPoint(int(rotate.width()/2), int(rotate.height()/2))).toPoint()
    QTest.mousePress(window, Qt.LeftButton, Qt.NoModifier, point)
    assert wait_for(lambda: rotate.scale() < .98)
    QTest.mouseRelease(window, Qt.LeftButton, Qt.NoModifier, point)
    assert wait_for(lambda: rotate.scale() == 1)
    assert s.photo(a)["edits"]["rotation"] == 1
    s.undo(False)
    for turn in (1, 2, 3, 0):
        hit("gridRotate")
        thumb = next(t for t in visible_items("gridThumb") if t.property("mid")==a)
        assert thumb.rotation()==90*turn and s.selection()==[a] and s.view["mode"]=="grid"
        assert not s.photo(b)["edits"].get("rotation")
    click(2,Qt.ControlModifier)
    assert s.selection()==[a,c]
    click(0,Qt.ShiftModifier)
    assert s.selection()==[a,b,c]
    click(1,Qt.ShiftModifier)
    assert s.selection()==[b,c]
    click(1,button=Qt.RightButton)
    assert s.current()==b and s.selection()==[b,c]
    key(Qt.Key_Escape)
    QTest.qWait(250)
    click(2)
    assert s.selection()==[c]
    click(2,double=True)
    assert s.view["mode"]=="single" and s.current()==c, s.view
    ring = window.findChild(QObject, "studioRing")
    QTest.qWait(450)
    assert ring and ring.property("active") and ring.property("currentIndex")==2
    room = window.findChild(QObject, "studioDarkroom")
    for _ in range(2):
        key(Qt.Key_Space)
        assert not ring.property("active") and s.current()==c
        key(Qt.Key_Space)
        assert ring.property("active") and s.current()==c and not room.property("nativeMode")
    center = ring.property("slotIndex").toVariant().index(2)
    assert 0 < ring.property("slotW").toVariant()[center] <= 320
    for turn in (1, 2, 3, 0):
        s.rotate()
        QTest.qWait(100)
        assert ring.property("turns")[center] == str(turn)
        w, h = [ring.property(key).toVariant()[center] for key in ("slotW", "slotH")]
        assert (w < h) == bool(turn % 2), (turn, w, h)
    QTest.mouseClick(window,Qt.LeftButton,Qt.NoModifier,QPoint(930,310))
    QTest.qWait(150)
    assert not ring.property("active") and s.current()==d
    key(Qt.Key_Escape)
    key(Qt.Key_Left)
    QTest.qWait(400)
    QTest.mouseClick(window,Qt.LeftButton,Qt.NoModifier,QPoint(500,310))
    QTest.qWait(200)
    assert not ring.property("active") and s.current()==c
    assert not room.property("nativeMode") and room.property("factor")==1
    actions = visible_items("detailActions")[0]
    inspector = visible_items("detailInspector")[0]
    assert actions.x() >= 0 and actions.x()+actions.width() <= inspector.x()
    assert wait_for(lambda: actions.property("reveal") == 1)
    for direction in (1, -1):
        s.step(direction)
        QTest.qWait(45)
        assert actions.property("reveal")==1 and room.property("detail")
    assert s.current()==c
    tid=s.saveTag("", "Test", s.options["colors"][0])
    s.tag(tid)
    QTest.qWait(100)
    hit("removePhotoTag")
    assert not s.photo(c)["tags"]
    window.run("full")
    QTest.qWait(350)
    assert window.windowState() == Qt.WindowFullScreen
    bounds = (ring.x(), ring.y(), ring.width(), ring.height())
    QTest.qWait(3100)
    assert room.property("chrome") and bounds == (ring.x(), ring.y(), ring.width(), ring.height())
    window.run("full")
    QTest.qWait(250)
    room.zoom()
    assert room.property("nativeMode")
    key(Qt.Key_Escape)
    assert ring.property("active") and not room.property("nativeMode")
    key(Qt.Key_Right)
    assert s.exportPlan()["entries"][0]["name"]==s.photo(d)["name"]
    key(Qt.Key_Escape)
    assert s.selection()==[d]
    key(Qt.Key_Left)
    assert s.selection()==[c] and s.current()==c
    key(Qt.Key_X)
    assert s.photo(c)["status"]=="reject" and s.photo(d)["status"]!="reject"
    key(Qt.Key_Down)
    assert s.current()==s.grid[2+grid.property("cols")]
    key(Qt.Key_Home)
    key(Qt.Key_Enter,Qt.KeypadModifier)
    assert s.view["mode"]=="single" and s.current()==a
    QTest.qWait(350)
    room = window.findChild(QObject, "studioDarkroom")
    ring = window.findChild(QObject, "studioRing")
    center = ring.property("slotIndex").toVariant().index(0)
    assert 0 < ring.property("slotW").toVariant()[center] <= ring.width()
    assert 0 < ring.property("slotH").toVariant()[center] <= ring.height()
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, QPoint(500,310))
    QTest.mouseDClick(window, Qt.LeftButton, Qt.NoModifier, QPoint(500,310))
    QTest.qWait(100)
    assert not ring.property("active") and not room.property("nativeMode")
    QTest.qWait(600)
    QTest.mouseDClick(window, Qt.LeftButton, Qt.NoModifier, QPoint(500,310))
    assert room.property("nativeMode")
    key(Qt.Key_Escape)
    key(Qt.Key_Escape)
    key(Qt.Key_F,Qt.ControlModifier)
    key(Qt.Key_0)
    assert s.state["filters"].get("search")=="0"
    key(Qt.Key_Escape)
    key(Qt.Key_Escape)
    key(Qt.Key_Escape)
    for name in ("sort","presets","tags","export","settings","palette","edit","filters"):
        if name=="filters":
            damaged = home / "broken.cube"
            damaged.write_text("LUT_3D_SIZE 2")
            s.option("profiles",[str(damaged),str(home/"missing.cube")])
        window.run(name)
        QTest.qWait(100)
        assert window.property("modal")==name, name
        if name=="settings":
            # Wait for the bottom row to enter the clipped panel in a 640px window.
            shell = visible_items("overlayShell")[0]
            card = visible_items("overlayCard")[0]
            assert wait_for(lambda: shell.width()==card.width() and shell.height()==card.height())
            bridge = runtime.settings_bridge
            from app.core.config import Config
            slider = visible_items("glassClaritySlider")[0]
            for clarity in (0, 100, 82):
                bridge.setGlassClarity(clarity)
                assert slider.property("value") == clarity
                assert Config().glass_clarity == clarity
            hit("theme_violet")
            assert bridge.theme=="violet" and window.property("accent").name()=="#6054c7"
            for mode,night in [(1,False),(2,True)]:
                s.option("theme",mode)
                assert bridge.appearanceMode==("dark" if night else "light")
                before=window.property("tile")
                bridge.setTone(night,12)
                assert before!=window.property("tile")
            bridge.setAppearanceMode("system")
            assert s.options["theme"]==0
            for page, expected in [(9,2),(0,0),(1,4),(4,1),(7,3),(8,5)]:
                window.setProperty("page",page)
                QTest.qWait(100)
                scroll=visible_items("settingsScroll")[0]
                scroll.setProperty("contentY", max(0,scroll.property("contentHeight")-scroll.height()))
                QTest.qWait(60)
                panel = visible_items("integratedSettings")[0]
                assert panel.property("currentIndex")==expected and panel.height()>0
                assert panel.y()+panel.height() <= scroll.property("contentHeight")+1
            bridge.addDockButton("selectAll")
            QTest.qWait(80)
            assert visible_items("dock_selectAll")
            bridge.resetDockButtons()
        if name=="filters":
            for _ in range(60):
                if "Mono" in s.wall: break
                QTest.qWait(50)
            assert "Mono" in s.wall and "Original" in s.wall and "broken" not in s.wall and "missing" not in s.wall
            looks=window.findChild(QObject,"lookGrid")
            looks.setProperty("currentIndex",4)
            QTest.qWait(100)
            assert window.findChild(QObject,"largeLook").property("source").toString()==s.wall["Mono"]
            key(Qt.Key_Return)
            assert window.property("modal")=="" and s.photo(s.current())["edits"]["filter"]=="Mono"
            assert window.findChild(QObject,"studioDarkroom").property("detail")
            s.undo(False)
            assert s.photo(s.current())["edits"].get("filter")!="Mono"
            continue
        key(Qt.Key_Escape)
        assert window.property("modal")=="", name
    # A closing overlay must release focus and never destroy a newer panel.
    window.run("settings")
    QTest.qWait(80)
    window.run("back")
    window.run("palette")
    QTest.qWait(420)
    assert window.property("modal")=="palette" and len(visible_items("overlayCard"))==1
    assert window.activeFocusItem().property("search")
    key(Qt.Key_Escape)
    assert wait_for(lambda: not visible_items("overlayCard"))
    from PIL import Image
    bursts = home / "bursts"
    bursts.mkdir()
    for i, sub in enumerate(("100", "250", "950")):
        tags = Image.Exif()
        tags[272] = "Test camera"
        tags[36867] = "2025:01:01 12:00:00"
        tags[37521] = sub
        Image.new("RGB", (320, 220)).save(bursts / f"{i}.jpg", exif=tags)
    s.leave()
    s.open(str(bursts))
    for _ in range(60):
        QTest.qWait(80)
        if s.state["stacks"] == 1 and len(s.grid)==2: break
    assert len(s.grid)==2 and s.photo(s.grid[0])["stack"]==2, s.state
    cover=s.grid[0]
    bridge.setClassification("scope","group")
    s.select(cover,5)
    s.rate("reject",0)
    s.process.refresh()
    assert s.process.plan["deleteCount"]==2
    s.undo(False)
    bridge.setClassification("scope","ask")
    s.rate("reject",0)
    # The scope overlay clips its buttons while it grows into place.
    shell = visible_items("overlayShell")[0]
    card = visible_items("overlayCard")[0]
    assert wait_for(lambda: shell.width()==card.width() and shell.height()==card.height())
    hit("markCurrent")
    s.process.refresh()
    assert s.process.plan["deleteCount"]==1
    s.undo(False)
    bridge.setClassification("scope","current")
    bridge.setClassification("opening","inline")
    click(0,double=True)
    assert len(s.grid)==3 and s.state["expandedStack"]==cover
    key(Qt.Key_Escape)
    assert len(s.grid)==2
    bridge.setClassification("opening","workspace")
    click(0,double=True)
    assert len(s.grid)==2 and s.grid==s.stackMembers(cover)
    key(Qt.Key_Escape)
    bridge.setClassification("opening","floating")
    click(0,double=True)
    QTest.qWait(200)
    assert s.modal=="stackPopup"
    key(Qt.Key_Escape)
    QTest.qWait(200)
    assert not s.modal
    bridge.setClassification("opening","viewer")
    s.show(cover)
    key(Qt.Key_1)
    assert s.photo(cover)["stars"]==1
    assert s.options["viewerKeys"]["favcat_deliver"]=="Ctrl+Alt+1"
    key(Qt.Key_1,Qt.ControlModifier|Qt.AltModifier)
    s.leave()
    s.reviewScope(True)
    assert s.process.plan["favoriteCount"]==1 and s.process.plan["deleteCount"]==0
    s.reviewScope(False)
    assert not s.process.plan["favorite"]
    s.undo(False)
    s.option("fold",False)
    assert len(s.grid)==3 and len(list(bursts.glob("*.jpg")))==3
    for _ in range(15):
        for fold in (True, False):
            s.option("fold", fold)
            QTest.qWait(20)
            assert grid.property("count") == (2 if fold else 3)
    s.select(s.grid[0],0)
    s.show(s.grid[0])
    s.rate("pick",0)
    s.show(s.grid[1])
    s.rate("reject",0)
    s.process.refresh()
    assert not s.process.plan["favorite"] and s.process.plan["deleteCount"]==1
    assert s.process.plan["delete"][0]["path"]==s.photo(s.grid[1])["path"]
    s.leave()
    s.filter("tags",tid)
    QTest.qWait(100)
    hit("filterChip")
    assert "tags" not in s.state["filters"], s.state["filters"]
    s.filter("stars",0)
    QTest.qWait(100)
    hit("filterChip")
    assert "stars" not in s.state["filters"]
    bridge.setClassification("storage","physical")
    s.select(s.grid[0],5)
    s.select(s.grid[1],1)
    original={p.name:p.read_bytes() for p in bursts.glob("*.jpg")}
    plan=s.archive.prepareLocalArchive([dict(ids=s.selection())])
    assert plan["count"]==2 and not plan["large"]
    s.archive.confirmLocalArchive(False)
    assert len(list(bursts.glob("*.jpg")))==1 and s.archive.canUndoArchive()
    s.archive.undoArchive()
    assert original=={p.name:p.read_bytes() for p in bursts.glob("*.jpg")}
    QTest.qWait(700)
    assert len(s.nav["tabs"])==2
    hit("closeTab",1)
    QTest.qWait(500)
    assert len(s.nav["tabs"])==1 and s.root==str(folder),s.nav
    hit("closeTab")
    assert not s.nav["tabs"] and not s.root
    print("PASS tabs, tags, filters, deletion-only plan, appearance and toolbar bounds")
    print("PASS ring, detail, automatic burst stacking and unfolding")
    print("PASS click, double click, multiselect, menu, navigation, flag and export targets, overlays")
try:
    check()
finally:
    window.hide()
    studio.shutdown()
    runtime.shutdown()
