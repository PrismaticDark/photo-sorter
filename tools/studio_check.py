"""Run the new library against disposable files and a disposable profile."""
import os, sys, tempfile, time
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
(ROOT/"tools/_out").mkdir(exist_ok=True)
tmp = tempfile.TemporaryDirectory(dir=ROOT/"tools/_out")
home = Path(tmp.name)
os.environ.update(USERPROFILE=str(home), HOME=str(home), QT_QPA_PLATFORM="offscreen")
from PIL import Image
from PySide6.QtWidgets import QApplication
from main import Runtime
from app.bridge.studio import Studio
from app.core.library import LibraryStore
app = QApplication([])
r = Runtime()
s = Studio(r)

def wait(done, timeout=10):
    start = time.monotonic()
    while not done():
        app.processEvents()
        time.sleep(.005)
        assert time.monotonic()-start < timeout, "timeout"

def check():
    library = home / "图库"
    library.mkdir()
    for n in range(7):
        Image.new("RGB",(240,160),(100,n*20,80)).save(library/f"{n}.jpg")
    (library/"0.NEF").write_bytes(b"pair identity test")
    s.open(str(library))
    wait(lambda: not s.media.loading)
    assert len(s.grid)==7 and len(s._items)==8
    a,b = s.grid[:2]
    s.select(a,1)
    s.select(b,1)
    s.rate("stars",4)
    tag = s.saveTag("","red",s.options["colors"][0])
    s.tag(tag)
    s.rate("pick",0)
    s.process.refresh()
    assert len(s.media.markedRows())==3
    assert not s.process.plan["favorite"] and not s.process.plan["delete"]
    s.rate("reject",0)
    s.process.refresh()
    assert s.process.plan["deleteCount"]==3 and not s.process.plan["favorite"]
    s.undo(False)
    s.undo(False)
    assert not s.media.markedRows()
    s.undo(False)
    assert not s.photo(a)["tags"]
    s.undo(True)
    s.filter("stars",0)
    assert len(s.grid)==5 and s.state["selected"]==0
    s.filter("stars",4)
    assert len(s.grid)==7 and s.state["selected"]==2
    s.preset("both",False)
    s.filter("reset","")
    s.compare()
    s.pin(0)
    s.swap(0,1)
    assert s.current()==a
    s.leave()
    s.select(0,3)
    s.compare()
    s.step(1)
    assert s.current()==b
    s.undo(False)
    assert s.current()==a and s.view["round"]==1
    s.leave()
    s.select(0,0)
    s.compare()
    assert s.view["mode"]=="pk"
    s.leave()
    from app.core.develop import export_files
    item = s._items[a]
    source = Path(item["path"])
    original = source.read_bytes()
    entries = [(item,dict(rotation=1,crop=[0,0,.5,1],light=1),["red"])]
    for _ in range(2):
        export_files(entries,home,True,[])
    with Image.open(home/"red/0.jpg") as result:
        assert result.size==(80,240)
    assert (home/"red/0-1.jpg").exists() and source.read_bytes()==original
    s.db.close()
    db=LibraryStore(s.db.path)
    assert db.read(s._items[a])["stars"]==4 and db.presets["both"]=={"stars":[0,4]}
    assert not db.read(dict(s._items[a],_stamp=[]))
    db.close()
    print("PASS paired physical review, batch undo/redo, filtering, PK, identity & persistence")
try:
    check()
finally:
    s.shutdown()
    r.shutdown()
