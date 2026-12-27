"""Desktop controller. IDs are transient, path + stat identities survive a rescan."""
from __future__ import annotations

import os
import uuid
from copy import deepcopy
from pathlib import Path

from PySide6.QtCore import (QObject, QTimer, Property, Signal, Slot, Qt, QEvent,
                            QFileSystemWatcher, QUrl, QLocale, QStandardPaths)
from PySide6.QtGui import QKeySequence, QDesktopServices
from PySide6.QtWidgets import QFileDialog

from app.core.library import (LibraryStore, MODULES, KEYS, SCHEMES, PALETTE,
                              pairs, status, project, stacks)
from app.core.session import _key
from app.core.marks import encode_fav
from app.core import capture, develop
from app.core.engine import get_engine, Priority
import tempfile
import shutil


class Studio(QObject):
    result = Signal(object)
    motionReady = Signal(int,str)
    hdrReady = Signal(str)
    previewChanged = Signal()
    texturesChanged = Signal()
    atlases = Property("QVariantMap",lambda s:s._atlases,notify=texturesChanged)
    histogram = Property("QVariantMap",lambda s:s._hist,notify=previewChanged)
    wall = Property("QVariantMap",lambda s:s._wall,notify=previewChanged)
    changed = Signal()
    layoutChanged = Signal()
    viewChanged = Signal()
    optionsChanged = Signal()
    foldersChanged = Signal()
    command = Signal(str)
    notice = Signal(str)
    dialog = Signal(str, str, str, str, str, bool)
    captureChanged = Signal()
    focusGrid = Signal(int)

    def __init__(self, runtime):
        super().__init__(runtime.app_bridge)
        self.app = runtime.app_bridge
        self.media = runtime.media_model
        self.viewer = runtime.viewer_bridge
        self.process = runtime.process_bridge
        self.db = LibraryStore(self.media.session.path.with_name("library.json"), self)
        self.db.failed.connect(self.notice)
        self.process.archive_subfolder=self._archive_tag
        self.opt = self.db.options
        if not self.opt["hdrConfigured"]:
            self.opt.update(hdr=False,hdrConfigured=True)
            self.db.dirty()
        self.media.physical = True
        self.media.flat = self.opt["flat"]
        self.window = None
        self.capture = self.modal = self.pending = ""
        self.root = self.folder = ""
        self._folders = []
        self._tree = []
        self._breakdown = dict(stats={},counts={},facets={})
        self._positions = {}
        self._selection = set()
        self._remember = set()
        self._focus = self.anchor = 0
        self._revision = 0
        self._history, self._redo = [], []
        self._pendingUndo=None
        self._expanded=set()
        self._collapsed=set()
        self._loadedFolder=""
        self._loadedRoot=""
        self._saved={}
        self._items, self.records, self.twins = {}, {}, {}
        self.hidden = set()
        self._grid, self._ids = [], []
        self.groups = {}
        self._mode = "grid"
        self._slots, self._pins, self._queue, self._strip = [], [], [], []
        self._active = 0
        self._paused = None
        self._round = 0
        self._clipboard = None
        self._hist,self._wall,self._rendered = {},{},{}
        self._draft = None
        self._gpu=False
        self._atlases={}
        self._request = 0
        self._tickets = {}
        self._temp = None
        self._preview = QTimer(self,singleShot=True,interval=65)
        self._preview.timeout.connect(self._render)
        self.result.connect(self._receive,Qt.QueuedConnection)
        self.viewChanged.connect(self._view_change)
        self._previous = 0
        self._ai_groups = False
        self._partial = []
        self.classifier = self.viewer.classification
        self.classifier.changed.connect(self._classification_changed)
        self.classifier.partialGroups.connect(self._stream_groups)
        self.classifier.message.connect(self.notice)
        self.scoring = {}
        self._defer = QTimer(self, singleShot=True, interval=140)
        self._defer.timeout.connect(self.rebuild)
        # Short bursts of EXIF callbacks are coalesced. Large albums still update periodically.
        self._max_wait = QTimer(self, singleShot=True, interval=1300)
        self._max_wait.timeout.connect(self.rebuild)
        self.watch = QFileSystemWatcher(self)
        self.watch.directoryChanged.connect(self._fs_changed)
        self._watchTimer = QTimer(self, singleShot=True, interval=600)
        self._watchTimer.timeout.connect(self._reload)
        self.media.modelReset.connect(self._reset)
        self.media.countChanged.connect(self._loaded)
        self.media.loadingChanged.connect(self._loaded)
        self.media.metaChanged.connect(self._metadata)
        self.media.marksChanged.connect(self._metadata)
        self.app.canvas_model.countChanged.connect(self._tree_changed)
        self.app.hintShown.connect(self.notice)
        self.app.systemDarkChanged.connect(lambda *_: self.optionsChanged.emit())
        self.viewer.imageChanged.connect(self._image_ready)
        self.missing = list(getattr(runtime, "missing_optional", []) or [])
        self._last_dest = ""
        self._raw = None
        self._pending_tag = ""
        self._deleted_tag = None
        self._bindings()

    def attach(self, window):
        self.window = window
        if self.app._key_filter:
            window.removeEventFilter(self.app._key_filter)
        window.installEventFilter(self)

    def shutdown(self):
        self._save_cursor()
        if self.window:
            self.window.removeEventFilter(self)
        self._watchTimer.stop()
        self._defer.stop()
        self._max_wait.stop()
        self._preview.stop()
        self._tickets.clear()
        if self._temp:
            self._temp.cleanup()
        self.db.close()

    @property
    def tab(self):
        return self.db.tabs.get(self.root, {})

    def _settings(self):
        return dict(self.opt, keys=self.keys, tags=self.db.tags, presets=self.db.presets,
                    looks=develop.LOOKS+[Path(p).stem for p in self.opt["profiles"]],
                    colors=PALETTE, fields=MODULES, systemDark=self.app.systemDark,
                    english=self.opt["language"] == 2 or (not self.opt["language"] and
                            QLocale.system().language() != QLocale.Chinese),
                    store=str(self.db.path), deps=self.missing,
                    version=str(self.opt.get("version") or "2.1.0"))

    def _dialog_dir(self, key="", fallback=""):
        """文件对话框起始目录：记住的路径 → 回退目录 → 图片目录 → 用户目录。
        不传 dir 时 Windows 会默认从 System32 打开。"""
        for value in ((str(self.opt.get(key) or "") if key else ""), fallback):
            if value and os.path.isdir(value):
                return value
        pictures=QStandardPaths.writableLocation(QStandardPaths.StandardLocation.PicturesLocation)
        if pictures and os.path.isdir(pictures):
            return pictures
        return str(Path.home())

    def _remember_dir(self, key, value):
        if key in self.opt and value:
            self.opt[key]=value
            self.db.dirty()

    def _archive_tag(self,mid):
        if not self.opt["tagDirs"]:
            return ""
        names=sorted(self.db.tags[t]["name"] for t in self.records.get(mid,{}).get("tags",[])
                     if t in self.db.tags)
        return develop.folder_name(" + ".join(names)) if names else ""

    def _nav(self):
        node = self.app.canvas_model._node_for_path(self.root) if self.root else None
        return dict(libraryTotal=node.media_total if node else 0,root=self.root, folder=self.folder, name=Path(self.root).name or self.root,
                    tabs=[dict(root=r, name=Path(r).name or r) for r in self.db.tabs],
                    tree=self._tree, folders=self._folders,
                    crumbs=[dict(path=p, name=Path(p).name or p) for p in self._ancestors()])

    def _state(self):
        groups = {tuple(g) for g in self.groups.values() if len(g) > 1}
        return dict(self._breakdown, aiGroups=self._ai_groups, revision=self._revision, focus=self._focus,
                    selected=len(self._selection.intersection(self._ids)), visible=len(self._ids),
                    filters=self.tab.get("filters", {}), sort=self.tab.get("sort", 0),
                    stacks=len(groups), analyzable=sum(1 for it in self._items.values() if it["kind"] != "video"),
                    undo=bool(self._history), redo=bool(self._redo), paused=bool(self._paused))

    def _view(self):
        return dict(mode=self._mode, slots=self._slots, pins=self._pins, active=self._active,
                    mid=self.current(), index=self._positions.get(self.current(), 0) if self._ids else 0,
                    remaining=len(self._queue), round=self._round, score=self.scoring)

    options = Property("QVariantMap", _settings, notify=optionsChanged)
    nav = Property("QVariantMap", _nav, notify=foldersChanged)
    state = Property("QVariantMap", _state, notify=changed)
    view = Property("QVariantMap", _view, notify=viewChanged)
    grid = Property("QVariantList", lambda self: self._grid, notify=layoutChanged)
    strip = Property("QVariantList", lambda self: self._strip, notify=viewChanged)
    capturing = Property(str, lambda self: self.capture, notify=captureChanged)

    def _touch(self):
        self._revision += 1
        self.changed.emit()

    @Slot(str)
    def overlay(self, name):
        if self.modal=="edit" and name!="edit":
            self._draft=None
            self._preview.start()
        self.modal = name
        if name=="filters":
            self._render_wall()
        self.bind("")
        if not name and self._watchTimer.isActive():
            self._watchTimer.start()

    def _bindings(self):
        i = self.opt["scheme"]
        self.keys = {**KEYS, **SCHEMES[i], **self.opt["bindings"].get(str(i), {})}

    @Slot(str)
    def bind(self, name):
        self.capture = name
        self.captureChanged.emit()

    def assign(self, key):
        if key in self.keys.values() and self.keys[self.capture] != key:
            owner = next(k for k, v in self.keys.items() if v == key)
            self.notice.emit(f"{key} · " + owner + " 已占用 / Already assigned")
            return
        if key in ("Esc", "Return", "Enter", "Left", "Right") and self.capture not in ("prev","next"):
            self.notice.emit("保留按键 / Reserved")
            return
        self.opt["bindings"].setdefault(str(self.opt["scheme"]), {})[self.capture] = key
        self.bind("")
        self.option("bindings", self.opt["bindings"])

    def eventFilter(self, obj, e):
        if e.type() != QEvent.KeyPress or self.app._settings_bridge.capturing:
            return False
        if e.key() in (Qt.Key_Shift, Qt.Key_Alt, Qt.Key_Control, Qt.Key_Meta):
            return False
        # Treat the numeric keypad and the number row identically.
        key = QKeySequence(e.keyCombination()).toString(QKeySequence.PortableText)
        if Qt.Key_0 <= e.key() <= Qt.Key_5 and e.modifiers() == Qt.KeypadModifier:
            key = str(e.key() - Qt.Key_0)
        if key=="Ctrl+Return":
            key="Ctrl+Enter"
        if self.capture:
            if key == "Esc":
                self.bind("")
            elif key and not e.isAutoRepeat():
                self.assign(key)
            return True
        focus = obj.activeFocusItem()
        writing = focus and (focus.inherits("QQuickTextInput") or focus.inherits("QQuickTextEdit"))
        if self.modal:
            if key == self.keys["palette"] and self.modal not in ("review", "advanced"):
                self.command.emit("back" if self.modal == "palette" else "palette")
                return True
            if key == "Esc" or (self.modal == "review" and key in ("Left", "Right")):
                self.command.emit({"Esc":"back","Left":"prev","Right":"next"}[key])
                return True
            return False
        if self.media.loading and key not in ("Esc",self.keys["palette"],self.keys["tab"]):
            return False
        if writing and key not in ("Esc", self.keys["palette"]):
            return False
        action = next((name for name, value in self.keys.items() if key == value), "")
        action = action or {"Esc":"back", "Return":"enter", "Enter":"enter",
                            "Left":"prev", "Right":"next", "Space":"space", "Delete":"reject"}.get(key)
        if self._mode == "pk" and key in ("Left", "Right"):
            action = "prev" if key == "Left" else "next"
        if not action and key.startswith("Shift+") and key[-1:] in "123456789":
            tags = list(self.db.tags)
            if int(key[-1]) <= len(tags):
                self.tag(tags[int(key[-1])-1])
                return True
        if action:
            if not e.isAutoRepeat() or (action in ("next", "prev") and self._mode != "pk"):
                self.command.emit(action)
            return True
        return False

    @Slot(str, "QVariant")
    def option(self, key, value):
        if key not in self.opt:
            return
        if hasattr(value, "toVariant"):
            value = value.toVariant()
        self.opt[key] = value
        if key in ("bindings", "scheme"):
            self._bindings()
        if key == "rounds" and not value:
            for tab in self.db.tabs.values():
                if tab.get("filters", {}).get("status") in ("new", "pending"):
                    tab["filters"].pop("status")
        self.db.dirty()
        self.optionsChanged.emit()
        if key in ("hdr","info","hidden","modules","gpu"):
            self._preview.start()
        if key == "flat":
            self.media.flat = value
            if self.root:
                self.navigate(self.root)
        if key in ("merge","raw","rounds","fold","offsets"):
            self.leave()
            self.twins, self.hidden = pairs(self._items, self.opt)
            self.rebuild()

    @Slot()
    def restore(self):
        target = self.db.active or self.app.config.last_root
        if target and os.path.isdir(target):
            self.open(target)

    @Slot(bool)
    def choose(self, file):
        path = (QFileDialog.getOpenFileName(None, "打开媒体 / Open media",
                    self._dialog_dir("", self.folder or self.root))[0]
                if file else QFileDialog.getExistingDirectory(None, "打开文件夹 / Open folder",
                    self._dialog_dir("", self.root)))
        if path:
            self.open(path)

    @Slot(str)
    def open(self, path):
        if self.process.processing:
            return
        if path.startswith("file:"):
            path = QUrl(path).toLocalFile()
        path = os.path.abspath(path)
        self.pending = ""
        if os.path.isfile(path):
            self.pending, path = path, os.path.dirname(path)
        if not os.path.isdir(path):
            self.notice.emit("无法打开 / Cannot open " + path)
            return
        self.root = self.db.active = path
        self.db.tabs.setdefault(path, dict(folder=path, filters={}, sort=0))
        folder = path if self.pending or self.opt["flat"] else self.tab["folder"]
        self.app.startScan(path)
        self.navigate(folder if os.path.isdir(folder) else path)

    @Slot(str)
    def closeTab(self, root):
        self.db.tabs.pop(root, None)
        self.db.dirty()
        if root == self.root:
            if self.db.tabs:
                self.open(next(iter(self.db.tabs)))
            else:
                self.root = self.folder = self.db.active = ""
                self.media.setFolder("")
                self._tree_changed()
        self.foldersChanged.emit()

    @Slot()
    def nextTab(self):
        roots = list(self.db.tabs)
        if self.root in roots and len(roots) > 1:
            self.open(roots[(roots.index(self.root)+1) % len(roots)])

    @Slot(str)
    def navigate(self, folder):
        if self.process.processing or not self.root or not folder:
            return
        if self.opt["flat"] and folder != self.root:
            self.opt["flat"] = self.media.flat = False
            self.optionsChanged.emit()
        self.leave()
        self._save_cursor()
        self._remember=set(self._saved.get(folder,([],None))[0])
        self._selection.clear()
        self.folder = self.tab["folder"] = folder
        self.db.dirty()
        self.app.openFolder(folder, True)
        self._tree_changed()

    def _ancestors(self):
        if not self.folder:
            return []
        chain = [self.folder]
        while chain[-1] != self.root:
            p = os.path.dirname(chain[-1])
            if p == chain[-1]:
                break
            chain.append(p)
        return chain[::-1]

    def _tree_changed(self):
        canvas = self.app.canvas_model
        chain = self._ancestors()
        self._tree = []
        paths = []
        def visit(path, depth):
            paths.append(path)
            expanded=path in self._expanded or (path in chain and path not in self._collapsed)
            if not expanded and not self.opt["flat"]:
                return
            for child in canvas.subfolders(path):
                if expanded:
                    p=child["path"]
                    self._tree.append(dict(child, depth=depth,opened=p in self._expanded or (p in chain and p not in self._collapsed)))
                    visit(p,depth+1)
                elif self.opt["flat"]:
                    paths.append(child["path"])
        if self.root:
            visit(self.root, 1)
        self._folders = [] if self.opt["flat"] else canvas.subfolders(self.folder)
        wanted = set(paths if self.opt["flat"] else chain)
        watched = set(self.watch.directories())
        if watched - wanted:
            self.watch.removePaths(list(watched - wanted))
        if wanted - watched:
            self.watch.addPaths(list(wanted - watched))
        self.foldersChanged.emit()

    def _fs_changed(self, *_):
        self._watchTimer.start()

    def _reload(self):
        if self.modal or self._mode != "grid" or self.process.processing or self.media.loading:
            self._watchTimer.start()
        else:
            self.refresh()

    @Slot()
    def refresh(self):
        if self.folder and not self.process.processing:
            self.leave()
            self._save_cursor()
            self._remember = {self._items[i]["path"] for i in self._selection if i in self._items}
            self.app.startScan(self.root)
            self.app.openFolder(self.folder, True)

    def _classification_changed(self, action):
        self._partial = []
        self._ai_groups = action not in ("reset", "restore") and bool(self.classifier.book.groups)
        self._metadata()

    def _stream_groups(self, groups):
        self._partial = groups
        self._ai_groups = True
        self._metadata()

    @Slot()
    def analyze(self):
        if self.classifier.progress >= 0:
            self.classifier.cancel()
            self._classification_changed("reset")
        elif not self.opt["flat"]:
            self._partial = []
            self.classifier.recognizeStreaming(list(self._items), False, True)

    @Slot()
    def toggleGroups(self):
        self._ai_groups = not self._ai_groups
        self.rebuild()

    @Slot()
    def groupSelection(self):
        self.classifier.edit("merge", self.selection())

    def _groups_for(self, ids):
        if not self._ai_groups or self.opt["flat"]:
            return stacks(ids, self._items) if self.opt["fold"] else {}
        visible = set(ids)
        groups = {}
        for group in self.classifier.book.groups + [{"ids": g} for g in self._partial]:
            members = list(dict.fromkeys(self.twins[i] if i in self.hidden else i
                                         for i in group["ids"] if i in self._items))
            members = [i for i in members if i in visible]
            if len(members) > 1:
                if group.get("cover") in members:
                    members.remove(group["cover"])
                    members.insert(0, group["cover"])
                groups.update(dict.fromkeys(members, members))
        return groups

    def _reset(self):
        if self.db.closed:
            return
        if self._mode != "grid":
            self._mode = "grid"
            self._slots, self._strip, self._queue, self._pins = [], [], [], []
            self._active = 0
            self.viewChanged.emit()
        self._defer.stop()
        self._loadedFolder=self.folder
        self._loadedRoot=self.root
        self._history[:]=[entry for entry in self._history if entry[0]=="edit"]
        self._rendered.clear()
        self._redo[:]=[entry for entry in self._redo if entry[0]=="edit"]
        self._paused = None
        self._items = {it["mediaId"]:it for it in self.media._items}
        self._selection = {i for i, it in self._items.items() if it["path"] in self._remember}
        self._remember.clear()
        self._focus = self.anchor = 0
        cursor=self._saved.get(self.folder,([],self.tab.get("cursor")))[1]
        self.records = {}
        for i, it in self._items.items():
            if it["path"]==cursor:
                self._focus=i
            self.records[i] = self.db.read(it)
            it["folder"] = os.path.dirname(it["path"])
            it["type"] = Path(it["name"]).suffix[1:].upper()
        self.twins, self.hidden = pairs(self._items, self.opt)
        movies={os.path.normcase(os.path.splitext(i["path"])[0]):i["path"] for i in self._items.values()
                if i["path"].lower().endswith(".mov")}
        for item in self._items.values():
            if item["kind"]=="image" and os.path.normcase(os.path.splitext(item["path"])[0]) in movies:
                item["live"]="Live Photo"
        self.scoring = {}
        self.rebuild()
        if capture.TOOL:
            paths = [it["path"] for it in self._items.values() if it["kind"] != "video"]
            self._read_notes(paths)

    def _read_notes(self, paths):
        # Return metadata progressively, including JPEG MakerNotes. Never mix directories.
        if not paths or self.db.closed:
            return
        generation = self._items
        def receive(rows):
            if generation is self._items:
                self._notes(rows)
                self._read_notes(paths[128:])
        self._submit("notes", capture.exiftool, (paths[:128],), receive)

    def _notes(self, results):
        from app.core.media import _exif_datetime, _compose_camera
        for item in self._items.values():
            row=results.get(os.path.normcase(item["path"]))
            if not row:
                continue
            fields={}
            if row.get("SerialNumber"):
                fields["serial"]=str(row["SerialNumber"])
            if row.get("Model"):
                fields["camera"]=_compose_camera(row.get("Make"),row["Model"])
            if row.get("LensModel"):
                fields["lens"]=str(row["LensModel"])
            if row.get("FocalLength"):
                fields["focal"]=str(row["FocalLength"])+" mm"
            for tag, field in (("Make", "make"), ("ISO", "iso"), ("WhiteBalance", "white"),
                               ("MeteringMode", "meter"), ("ExposureMode", "mode"), ("Flash", "flash"),
                               ("Contrast", "contrast"), ("Sharpness", "sharpness"),
                               ("Saturation", "saturation"), ("Orientation", "orientation"),
                               ("Software","software"), ("Artist","artist"), ("Copyright","copyright"),
                               ("FocalLengthIn35mmFormat","equiv"), ("PictureStyle","style")):
                if row.get(tag) is not None:
                    fields[field] = str(row[tag])
            for tag, field, fmt in (("FNumber","aperture","ƒ/{:g}"),
                                    ("ExposureCompensation","ev","{:+g} EV"),
                                    ("ExposureTime","speed","{:g} s")):
                value = row.get(tag)
                if isinstance(value, (float, int)):
                    fields[field] = (f"1/{round(1/value)} s" if tag == "ExposureTime"
                                     and 0 < value < 1 else fmt.format(value))
            t=_exif_datetime(row.get("DateTimeOriginal"))
            if t:
                sub=str(row.get("SubSecTimeOriginal",""))
                fields.update(shotTime=t+(float("0."+sub[:6]) if sub.isdigit() else 0),fraction=sub.isdigit())
            for key in ("PixelShiftGroupID","BurstUUID","BurstID"):
                if row.get(key):
                    fields["sequence"]=key+str(row[key])
                    break
            if row.get("SequenceNumber") or row.get("BracketSequence"):
                fields["burst"]=True
            if row.get("BracketMode") or row.get("BracketValue") or row.get("BracketSequence"):
                fields.update(burst=True,series="Bracket")
            if row.get("PixelShiftGroupID") or row.get("PixelShiftInfo") or row.get("PixelShiftShots"):
                fields.update(burst=True,series="Pixel Shift")
            if row.get("HDRPQ"):
                fields["hdr"]="PQ"
            recipe=row.get("PictureControlName") or row.get("FilmSimulation") or row.get("FilmMode")
            if recipe:
                fields["recipe"]=str(recipe)
            areas=capture.points(row,item)
            if areas:
                fields["af"]=areas
            item["_notes"]=fields
            item.update(fields)
        self._metadata()

    def _loaded(self):
        if self.media.loading or self.db.closed:
            return
        if not self.media.count and self._items:
            self._reset()
        if self._pendingUndo is not None:
            redo=self._pendingUndo
            self._pendingUndo=None
            self.undo(redo)
        if self._focus:
            self.focusGrid.emit(self._focus)
        if self.pending:
            mid = next((i for i, it in self._items.items() if _key(it["path"]) == _key(self.pending)), 0)
            self.pending = ""
            if mid:
                self.goFile(mid)

    def _metadata(self, *_):
        if self.db.closed:
            return
        self._defer.start()
        if not self._max_wait.isActive():
            self._max_wait.start()

    def rebuild(self):
        self._defer.stop()
        self._max_wait.stop()
        for i, it in self._items.items():
            if "_notes" in it:
                it.update(it["_notes"])
            it["body"] = it.get("serial") or it["camera"]
            it["clock"] = (it["shotTime"] + self.opt["offsets"].get(it["body"], 0)
                           if it["shotTime"] else 0)
            if i in self.twins:
                it["type"] = "RAW + JPG" if self.opt["merge"] else Path(it["name"]).suffix[1:].upper()
        ids, stats, counts, facets = project(self._items, self.records, self.twins, self.hidden,
                    self.tab.get("filters", {}), self.tab.get("sort", 0), self.opt)
        self._breakdown = dict(stats=stats, counts=counts, facets=facets)
        # Keep the current viewing queue stable while ratings or seen flags change.
        self.groups = self._groups_for(ids if self._mode == "grid" else self._ids)
        grid = []
        seen = set()
        for mid in ids:
            g = self.groups.get(mid)
            if not g or g[0] not in seen:
                grid.append(g[0] if g else mid)
                if g:
                    seen.add(g[0])
        if self._mode == "grid":
            old_focus = self._focus
            self._ids = ids
            self._positions = {mid:n for n, mid in enumerate(ids)}
            if self._focus not in self._positions:
                self._focus = grid[0] if grid else 0
            elif self._focus in self.groups:
                self._focus = self.groups[self._focus][0]
            if grid != self._grid:
                self._grid = grid
                self.layoutChanged.emit()
            # 折叠为堆叠/筛选变化后焦点可能被挪到封面，滚动到新位置保持焦点可见。
            if self._focus != old_focus:
                self.focusGrid.emit(self._focus)
        elif self._mode=="single":
            strip=self.groups.get(self.current(),self._ids)
            if strip != self._strip:
                self._strip=strip
                self.viewChanged.emit()
        self._touch()

    @Slot(str, "QVariant")
    def filter(self, field, value):
        if not self.root:
            return
        filters = self.tab["filters"]
        if field == "reset":
            filters.clear()
        elif field == "sort":
            self.tab["sort"] = int(value)
        elif field == "preset":
            self.tab["filters"] = deepcopy(self.db.presets.get(value, {}))
        elif field in ("status", "search"):
            if value and (field == "search" or filters.get(field) != value):
                filters[field] = value
            else:
                filters.pop(field, None)
        else:
            values = filters.setdefault(field, [])
            if value is None:
                values.clear()
            elif value in values:
                values.remove(value)
            else:
                values.append(value)
            if not values:
                filters.pop(field)
        if not self.opt["rounds"] and self.tab["filters"].get("status") in ("new","pending"):
            self.tab["filters"].pop("status")
        if not self.opt["keep"] and field != "sort":
            self._selection.clear()
        self.db.dirty()
        self.rebuild()

    @Slot(str, bool)
    def preset(self, name, remove):
        if not name.strip():
            return
        if remove:
            self.db.presets.pop(name, None)
        else:
            self.db.presets[name] = deepcopy(self.tab.get("filters", {}))
        self.optionsChanged.emit()
        self.db.dirty()

    @Slot(int, result="QVariantMap")
    def photo(self, mid):
        if mid not in self._items:
            return {}
        it = self._items[mid]
        rec = self.records[mid]
        twin = self._items.get(self.twins.get(mid), {})
        data = {k:v for k,v in it.items() if not k.startswith("_")}
        data.update(selected=mid in self._selection, stars=rec.get("stars",0),
                    rendered=self._rendered.get(mid,""),
                    tags=[t for t in rec.get("tags",[]) if t in self.db.tags],
                    edits=rec.get("edits", {}), status=status(it,rec),
                    stack=len(self.groups.get(mid, [])), pair=twin.get("name", ""),
                    series="AI" if self._ai_groups else it.get("series", ""),
                    url=QUrl.fromLocalFile(it["path"]).toString())
        return data

    def current(self):
        return self._slots[self._active] if self._slots else self._focus

    def selection(self):
        return [i for i in self._ids if i in self._selection]

    def targets(self):
        if self._mode == "grid":
            return self.selection() or ([self._focus] if self._focus else [])
        return self._slots[self._active:self._active+1]

    def physical(self, ids):
        return list(dict.fromkeys(j for i in ids for j in
                    ([i,self.twins[i]] if i in self.twins and self.opt["merge"] else [i])))

    @Slot(int, int)
    def select(self, mid, mode):
        if mode == 0:
            self._selection.clear()
        elif mode == 3:
            self._selection.update(self._ids)
        elif mode == 4:
            self._selection.update(self._strip)
        elif mid in self._positions:
            self._focus = mid
            if mode == 2 and self.anchor in self._positions:
                a,b = sorted([self._positions[mid], self._positions[self.anchor]])
                self._selection.update(self._ids[a:b+1])
            else:
                self.anchor = mid
                self._selection.symmetric_difference_update([mid])
        self._touch()

    def _apply(self, changes, forward=True):
        if self.media.loading or self.process.processing:
            return False
        updates = []
        for mid, old, new in changes:
            row = self.media.indexOfMediaId(mid)
            it = self._items[mid]
            current = (it.get("_state",""), self.records[mid])
            expected, target = (old,new) if forward else (new,old)
            if (current[0]!=expected[0] or dict(current[1],seen=True)!=dict(expected[1],seen=True)
                    or row < 0 or self.media.loading):
                self.notice.emit("状态已变更，未覆盖 / Selection changed")
                return False
            updates.append((row,target[0]))
        for mid, old, new in changes:
            rec = (new if forward else old)[1]
            if self.records[mid].get("seen"):
                rec=dict(rec,seen=True)
            if rec.get("edits")!=self.records[mid].get("edits"):
                self._rendered.pop(mid,None)
                self._items[mid].pop("developed",None)
            self.records[mid] = rec
            self.db.write(self._items[mid], rec)
        self.media.apply_states(updates)
        if self._slots:
            # 提交调色/评分后立刻刷新直方图，避免 GPU 预览已变而直方图还停在旧颜色。
            self._preview.start(0)
        self.rebuild()
        return True

    def _push(self, entry):
        self._history.append(entry)
        del self._history[:-150]
        self._redo.clear()

    def update(self, ids, change):
        if self.media.loading or self.process.processing:
            return
        changes = []
        for mid in self.physical(ids):
            it = self._items[mid]
            rec = self.records[mid]
            old = (it.get("_state", ""), rec)
            mark, record = change(*old)
            if old != (mark,record):
                changes.append((mid,old,(mark, record)))
        if changes and self._apply(changes):
            self._push(("edit",[(self._items[i]["path"],self._items[i]["_stamp"],old,new)
                                for i,old,new in changes],self.root,self.folder,self.opt["flat"]))
            self._touch()

    @Slot(bool)
    def undo(self, redo):
        src, dst = (self._redo,self._history) if redo else (self._history,self._redo)
        if not src or self.media.loading:
            return
        # In a tournament Ctrl+Z targets the last round, even if a rating changed since.
        if self._mode == "pk":
            pos = next((i for i in range(len(src)-1, -1, -1)
                        if src[i][0]=="match" and src[i][1][2]==self._strip), None)
            if pos is None:
                self.notice.emit("没有可重做的轮次" if redo else "已经是第一轮")
                return
            entry = src.pop(pos)
            self._restore_match(entry[2 if redo else 1])
            dst.append(entry)
            self._touch()
            return
        entry = src[-1]
        if entry[0] == "edit":
            _,values,root,folder,flat=entry
            if (root,folder,flat)!=(self.root,self.folder,self.opt["flat"]):
                if not os.path.isdir(folder):
                    self.notice.emit("原目录不可用 / Folder unavailable")
                    return
                self._pendingUndo=redo
                self.media.flat=self.opt["flat"]=flat
                self.optionsChanged.emit()
                self.db.tabs.setdefault(root,dict(filters={},sort=0))["folder"]=folder
                self.open(root)
                return
            lookup={it["path"]:i for i,it in self._items.items()}
            changes=[(lookup[p],old,new) for p,stamp,old,new in values
                     if p in lookup and self._items[lookup[p]]["_stamp"]==stamp]
            if len(changes)!=len(values):
                src.pop()
                self.notice.emit("文件身份变化，已跳过整批 / Files changed")
                return
            if not self._apply(changes, redo):
                return
        else:
            self._restore_match(entry[2 if redo else 1])
        dst.append(src.pop())
        self._touch()

    @Slot(str, int)
    def rate(self, kind, value):
        ids = self.targets()
        if not ids:
            return
        def change(mark, rec):
            if kind == "stars":
                return mark, dict(rec, stars=max(0,min(5,value)))
            # A dedicated copy-only category. User-defined 'move' categories never become defaults.
            return {"pick": encode_fav("studio"), "reject":"delete", "clear":""}[kind], rec
        nxt = 0
        if self.opt["advance"] and len(ids)==1 and kind!="clear" and (kind!="stars" or value):
            queue = self._grid if self._mode == "grid" else self._ids
            if ids[0] in queue:
                pos = queue.index(ids[0]) + 1
                if pos < len(queue):
                    nxt = queue[pos]
        self.update(ids,change)
        if nxt and self._mode=="single":
            self.show(nxt)
        elif nxt in self._positions and self._mode=="grid":
            self._focus = nxt
            if self._selection:
                self._selection.difference_update(ids)
                self._selection.add(nxt)
            self._touch()
            self.focusGrid.emit(nxt)

    @Slot(str, str, str, result=str)
    def saveTag(self, tid, name, color):
        name = name.strip()
        if not tid and not name:
            return ""
        tid = tid or uuid.uuid4().hex[:12]
        if name and color in PALETTE:
            self.db.tags[tid] = dict(name=name, color=color)
        elif not name:
            if tid in self.db.tags:
                self.requestDeleteTag(tid)
            return ""
        self.db.dirty()
        self.optionsChanged.emit()
        self.rebuild()
        return tid

    def _tag_keys(self, tid):
        keys = []
        for key, entry in self.db.records.items():
            if isinstance(entry, (list, tuple)) and len(entry) == 2:
                if tid in ((entry[1] or {}).get("tags") or []):
                    keys.append(key)
        return keys

    def _tag_count(self, tid):
        keys = set(self._tag_keys(tid))
        if not keys:
            return 0
        counted = set()
        loaded = set()
        for mid, it in self._items.items():
            key = it.get("_libraryKey")
            if key not in keys:
                continue
            loaded.add(key)
            stem = os.path.normcase(os.path.splitext(it["path"])[0])
            if stem not in counted:
                counted.add(stem)
        return len(counted) + len(keys - loaded)

    @Slot(str)
    def requestDeleteTag(self, tid):
        tag = self.db.tags.get(tid)
        if not tag:
            self.notice.emit("标签不存在 / Tag not found")
            return
        count = self._tag_count(tid)
        self._pending_tag = tid
        name = tag.get("name") or ""
        if count:
            message = "标签「%s」正用于 %d 张照片。\n删除后这些照片上的该标签会一并移除，照片文件本身不受影响；可立即撤销恢复。" % (name, count)
        else:
            message = "标签「%s」尚未用于任何照片，删除后不会影响照片；可立即撤销恢复。" % name
        self.dialog.emit("tagDelete", "删除标签", message, "删除标签", "取消", True)

    def _delete_pending_tag(self):
        tid = self._pending_tag
        self._pending_tag = ""
        shown = self._tag_count(tid)
        tag = self.db.tags.pop(tid, None)
        if not tag:
            return
        keys = []
        for key, entry in list(self.db.records.items()):
            if not (isinstance(entry, (list, tuple)) and len(entry) == 2):
                continue
            rec = entry[1] or {}
            tags = rec.get("tags") or []
            if tid in tags:
                self.db.records[key] = [entry[0], dict(rec, tags=[t for t in tags if t != tid])]
                keys.append(key)
        for tab in self.db.tabs.values():
            filters = tab.get("filters") or {}
            tags = filters.get("tags") or []
            if tid in tags:
                tags.remove(tid)
                if not tags:
                    filters.pop("tags", None)
        for filters in self.db.presets.values():
            tags = filters.get("tags") or []
            if tid in tags:
                tags.remove(tid)
                if not tags:
                    filters.pop("tags", None)
        for mid, it in self._items.items():
            key = it.get("_libraryKey")
            if key in keys and key in self.db.records:
                self.records[mid] = self.db.records[key][1]
        self._deleted_tag = dict(tid=tid, tag=dict(tag), keys=keys)
        self.db.dirty()
        self.optionsChanged.emit()
        self.rebuild()
        name = tag.get("name") or ""
        message = "已删除标签「%s」" % name
        if shown:
            message += "，并从 %d 张照片上移除了该标签。" % shown
        else:
            message += "。"
        message += "\n照片文件未被删除。"
        self.dialog.emit("tagUndo", "已删除标签", message, "撤销删除", "关闭", False)

    def _undo_tag_delete(self):
        saved = self._deleted_tag
        self._deleted_tag = None
        if not saved:
            return
        tid = saved["tid"]
        self.db.tags[tid] = dict(saved["tag"])
        for key in saved["keys"]:
            entry = self.db.records.get(key)
            if not (isinstance(entry, (list, tuple)) and len(entry) == 2):
                continue
            rec = entry[1] or {}
            tags = list(rec.get("tags") or [])
            if tid not in tags:
                tags.append(tid)
            self.db.records[key] = [entry[0], dict(rec, tags=tags)]
        for mid, it in self._items.items():
            key = it.get("_libraryKey")
            if key in saved["keys"] and key in self.db.records:
                self.records[mid] = self.db.records[key][1]
        self.db.dirty()
        self.optionsChanged.emit()
        self.rebuild()
        self.notice.emit("已恢复标签 / Tag restored")

    @Slot(str)
    def dialogConfirm(self, kind):
        if kind == "tagDelete":
            self._delete_pending_tag()
        elif kind == "tagUndo":
            self._undo_tag_delete()
        elif kind == "rawCopy":
            self._copy_raw()
        elif kind in ("exportDone", "rawDone"):
            self.openFolderPath(self._last_dest)

    @Slot(str)
    def dialogCancel(self, kind):
        if kind == "tagDelete":
            self._pending_tag = ""
        elif kind == "tagUndo":
            self._deleted_tag = None
        elif kind == "rawCopy":
            self._raw = None

    @Slot(str, result=bool)
    def openFolderPath(self, path):
        if not path or not os.path.isdir(path):
            self.notice.emit("文件夹不存在 / Folder not found")
            return False
        return bool(QDesktopServices.openUrl(QUrl.fromLocalFile(path)))

    @Slot(str, result=int)
    def tagState(self, tid):
        ids = self.targets()
        count = sum(tid in self.records[i].get("tags", []) for i in ids)
        return 0 if not count else 2 if count == len(ids) else 1

    @Slot(str)
    def tag(self, tid):
        if tid not in self.db.tags:
            return
        ids = self.targets()
        remove = all(tid in self.records[i].get("tags",[]) for i in ids)
        def change(mark, rec):
            tags = [t for t in rec.get("tags",[]) if t != tid]
            if not remove:
                tags.append(tid)
            return mark, dict(rec,tags=tags)
        self.update(ids,change)

    def _seen(self, mid):
        for i in self.physical([mid]):
            if self.opt["rounds"] and not self.records[i].get("seen"):
                rec = dict(self.records[i], seen=True)
                self.records[i] = rec
                self.db.write(self._items[i],rec)
                self._metadata()

    def _image_ready(self, mid, version):
        if self._slots and self.current() == mid:
            self._seen(mid)
            self._preview.start()

    @Slot(int)
    def goFile(self, mid):
        if mid in self.hidden:
            mid = self.twins[mid]
        if mid not in self._positions:
            self.leave()
            self.filter("reset","")
        self.show(mid)

    @Slot()
    def startPass(self):
        if self._ids:
            self.show(self._ids[0])
        else:
            self.notice.emit("当前筛选下没有照片")

    @Slot(int)
    def show(self, mid):
        mid = mid or self._focus
        if mid not in self._positions or self.media.loading:
            return
        if self._mode == "grid":
            if not self.viewer.openSequence(self._ids, mid):
                return
            self._strip = self.groups.get(mid,self._ids)
            self.media.setViewportIds(self._strip[:20])
        else:
            self.viewer.openIndex(self._positions[mid])
        self._mode = "single"
        self._focus = mid
        self._slots = [mid]
        self._active = 0
        self._pins = []
        self._strip = self.groups.get(mid,self._ids)
        self._queue = []
        self.viewChanged.emit()
        if not self.viewer.currentImage().isNull():
            self._seen(mid)

    @Slot()
    def leave(self):
        if self._mode == "grid":
            return
        if self._mode == "pk":
            self._paused = self._match()
        self._mode = "grid"
        self._slots, self._strip = [], []
        self._active = 0
        self.viewChanged.emit()
        self.rebuild()
        self.focusGrid.emit(self._focus)

    @Slot(int)
    def step(self, delta):
        if self._mode == "pk":
            self.chooseWinner(int(delta > 0))
        elif self._mode == "compare":
            self.swap(self._active, delta)
        elif self._ids:
            ids = self._grid if self._mode == "grid" else self._ids
            pos=self._positions.get(self._focus,0) if self._mode=="single" else (ids.index(self._focus) if self._focus in ids else 0)
            i = pos + delta
            if 0 <= i < len(ids):
                if self._mode == "grid":
                    self._focus = ids[i]
                    self._touch()
                    self.focusGrid.emit(self._focus)
                else:
                    self.show(ids[i])

    @Slot(int)
    def groupStep(self, delta):
        group = self.groups.get(self.current(),[self.current()])
        if group[0] in self._grid:
            n = self._grid.index(group[0])+delta
            if 0 <= n < len(self._grid):
                self.show(self._grid[n])

    @Slot()
    def compare(self):
        ids = self.selection()
        if self._paused and (len(ids) < 2 or ids == self._paused[2]):
            self._restore_match(self._paused)
            return
        if len(ids)<2 and self.current() in self._positions:
            ids = [self.current()] + [i for i in self._ids[self._positions[self.current()]+1:]
                                      if i != self.current()][:1]
        if len(ids)<2 or self.media.loading:
            self.notice.emit("请勾选至少两张 / Select at least two")
            return
        self.viewer.openSequence(self._ids, ids[0])
        self._paused = None
        self._mode = "pk" if len(ids)>4 else "compare"
        if self._mode == "pk":
            self._history[:] = [e for e in self._history if e[0] != "match"]
            self._redo.clear()
        self._strip = ids[:]
        self._slots = ids[:2] if self._mode=="pk" else ids[:]
        self._queue = ids[2:] if self._mode=="pk" else []
        self._round = 1
        self._pins = []
        self.activate(0)

    @Slot(int)
    def activate(self, n):
        if 0 <= n < len(self._slots):
            self._active = n
            self._focus = self._slots[n]
            self.viewer.openIndex(self._positions[self._focus])
            self._seen(self._focus)
            self.viewChanged.emit()

    @Slot(int)
    def pin(self,n):
        if n in self._pins:
            self._pins.remove(n)
        else:
            self._pins.append(n)
        self.viewChanged.emit()

    @Slot(int,int)
    def swap(self,n,delta):
        if n in self._pins or not 0 <= n < len(self._slots):
            return
        start = self._positions[self._slots[n]]
        for offset in range(1,len(self._ids)):
            mid = self._ids[(start+offset*delta)%len(self._ids)]
            if mid not in self._slots:
                self._slots[n]=mid
                self._strip = self._slots[:]
                self.activate(n)
                return

    def _match(self):
        return (self._slots[:],self._queue[:],self._strip[:],self._round,self._active)

    def _restore_match(self, snapshot):
        slots, queue, strip, number, active = snapshot
        if any(mid not in self._positions for mid in strip):
            self.filter("reset","")
        if any(mid not in self._positions for mid in strip):
            return
        self.viewer.openSequence(self._ids, slots[active])
        self._mode = "pk"
        self._paused = None
        self._pins = []
        self._slots, self._queue, self._strip = slots[:],queue[:],strip[:]
        self._round = number
        self.activate(active)
        self._touch()

    @Slot(int)
    def chooseWinner(self,n):
        if self._mode != "pk" or len(self._slots)!=2:
            return
        before = self._match()
        winner = self._slots[n]
        self._slots = [winner] + self._queue[:1]
        self._queue = self._queue[1:]
        self._round += 1
        self.activate(0)
        self._push(("match",before,self._match()))
        self._touch()

    @Slot()
    def confirmWinner(self):
        if self._mode=="pk" and len(self._slots)==1:
            self._paused = None
            self._history[:] = [e for e in self._history if e[0] != "match"]
            self._redo.clear()
            winner=self.current()
            name=self._items[winner]["name"]
            self.rate("pick",0)
            self.show(winner)
            self.leave()
            self._selection={winner}
            self._touch()
            self.notice.emit("胜出 / Winner  ·  "+name)

    @Slot(str,result="QVariantList")
    def files(self,text):
        if not text:
            return []
        found = []
        for mid,it in self._items.items():
            name = it["name"].casefold()
            letters = iter(name)
            if all(c in letters for c in text.casefold()):
                found.append(dict(key="file:"+str(mid), name=it["name"], icon="image"))
                if len(found)>=100:
                    break
        return found

    def _submit(self,kind,fn,args,callback,foreground=False,independent=False):
        # Every preview has a generation. Export jobs must not cancel one another.
        self._request+=1
        token=self._request
        channel="studio-"+kind+(str(token) if independent else "")
        self._tickets[channel]=token
        engine=get_engine()
        engine.bump_generation(channel)
        def send(value,error=""):
            self.result.emit((channel,token,callback,value,error))
        engine.submit(fn,*args,lane=Priority.VIEWPORT if foreground else Priority.BACKGROUND,
                      channel=channel,name=kind,on_done=send,on_error=lambda e:send(None,str(e)))

    @Slot(object)
    def _receive(self,payload):
        channel,token,callback,value,error=payload
        if self._tickets.get(channel)!=token:
            return
        self._tickets.pop(channel,None)
        if error:
            self.notice.emit(error)
        elif value is not None:
            callback(value)

    def _view_change(self):
        if self._previous!=self.current() or not self._slots:
            self._tickets.pop("studio-render",None)
            self._previous=self.current() if self._slots else 0
            self._hist={}
            self.previewChanged.emit()
            self._preview.start()
        if self._mode in ("compare","pk"):
            for mid in self._slots:
                self._seen(mid)
                if mid!=self.current() and self.records[mid].get("edits") and mid not in self._rendered:
                    self._render(mid)
            # 对比/淘汰赛里当前照片可能进入前就是同一张，但直方图仍需重新算。
            self._preview.start()

    def _register(self,image):
        key="studio-"+uuid.uuid4().hex
        self.media.thumbProvider().register(key,image)
        return "image://thumb/"+key

    @Slot(bool)
    def setGpu(self,enabled):
        self._gpu=enabled
        if enabled:
            self._load_tables()
        self._preview.start()

    def _load_tables(self):
        for path in self.opt["profiles"]:
            name=Path(path).stem
            def loaded(pair,name=name):
                n,image=pair
                self._atlases[name]=dict(n=n,url=self._register(image))
                self.texturesChanged.emit()
            self._submit("table"+name,develop.atlas,(path,),loaded)

    def _render(self,other=None):
        mid=other or self.current()
        if not self._slots or mid not in self._items:
            return
        record=self.records[mid]
        settings=self._draft if self._draft is not None and not other else record.get("edits",{})
        def accept(payload):
            if mid not in self._slots:
                return
            image,hist=payload
            if image:
                self._rendered[mid]=self._register(image)
            else:
                self._rendered.pop(mid,None)
            if mid==self.current():
                self._hist=hist
                self.previewChanged.emit()
            self._touch()
        photo=self._items[mid]
        q=self.viewer.cachedImage(mid)
        hdr=self.opt["hdr"] and photo.get("hdr","SDR")!="SDR"
        need_hist=bool(self.opt["info"]) and "hist" not in self.opt["hidden"]
        if self._gpu and not hdr:
            # GPU 画面由着色器直接渲染；信息栏可见时仍需单独算一份直方图。
            if other or not need_hist:
                return
        elif not q and not other and not settings and not need_hist:
            return
        self._submit("render"+(str(mid) if other else ""),develop.preview,
                     (photo["path"],q,dict(settings),self.opt["profiles"][:],False,
                      hdr,self._gpu and not hdr),accept,True)

    def _render_wall(self):
        mid=self.current()
        if mid not in self._items:
            return
        self._wall={}
        self.previewChanged.emit()
        if self._gpu:
            return
        def accept(payload):
            if mid==self.current():
                self._wall={k:self._register(v) for k,v in payload.items()}
                self.previewChanged.emit()
        self._submit("wall",develop.preview,(self._items[mid]["path"],self.viewer.cachedImage(mid),
                     self.records[mid].get("edits",{}),self.opt["profiles"][:],True),accept,True)

    @Slot(int)
    def editedThumb(self,mid):
        it=self._items.get(mid)
        if not it or it["kind"]=="video":
            return
        recipe=self.records[mid].get("edits")
        if not recipe or it.get("developed"):
            return
        def accept(im):
            if self.records.get(mid,{}).get("edits")==recipe:
                it["developed"]=self._register(im)
                self._touch()
        self._submit("thumb"+str(mid),develop.edited_thumb,(it["path"],recipe,
                     self.opt["profiles"][:]),accept)

    @Slot("QVariantMap",bool)
    def edits(self,data,commit):
        if not self._slots:
            return
        if commit:
            self._draft=None
            self.update(self.targets(),lambda m,r:(m,dict(r,edits=data)))
        else:
            self._draft=data
        self._preview.start()

    @Slot(str)
    def setLook(self,name):
        self.update(self.targets(),lambda m,r:(m,dict(r,edits=dict(r.get("edits",{}),filter=name))))

    @Slot()
    def rotate(self):
        def change(m,r):
            ed=r.get("edits",{})
            return m,dict(r,edits=dict(ed,rotation=(ed.get("rotation",0)+1)%4))
        self.update(self.targets(),change)

    @Slot()
    def copyEdits(self):
        if self.current() in self.records:
            self._clipboard={**develop.NEUTRAL,**self.records[self.current()].get("edits",{})}
            self.notice.emit("已复制调整 / Edits copied")

    @Slot("QVariantList")
    def paste(self,params):
        if not self._clipboard:
            self.notice.emit("请先复制调整 / Copy edits first")
            return
        patch={k:self._clipboard[k] for k in params if k in self._clipboard}
        self.update(self.selection() or self.targets(),lambda m,r:(m,dict(r,edits={**r.get("edits",{}),**patch})))

    @Slot()
    def importLook(self):
        path=QFileDialog.getOpenFileName(None,"LUT",self._dialog_dir(),"3D LUT (*.cube *.3dl *.png *.vlt)")[0]
        if not path:
            return
        def accept(_):
            if Path(path).stem in develop.LOOKS:
                self.notice.emit("预设名称冲突 / Duplicate name")
                return
            self.option("profiles",[p for p in self.opt["profiles"] if Path(p).stem!=Path(path).stem]+[path])
            if self._gpu:
                self._load_tables()
        self._submit("lut",develop.lut,(path,Path(path).stat().st_mtime_ns),accept)

    @Slot(result="QVariantMap")
    def exportPlan(self):
        selected = self.selection()
        ids = selected or self.targets()
        entries = []
        copy_count = bake_count = stacks = pairs = 0
        for mid in ids:
            it = self._items.get(mid)
            if not it:
                continue
            members = [m for m in self.groups.get(mid, []) if m in self._items]
            stack = len(members)
            twin_id = self.twins.get(mid) if self.opt.get("merge") else None
            twin = self._items.get(twin_id) if twin_id else None
            pair = twin.get("name", "") if twin else ""
            member_text = ""
            if stack > 1:
                names = [self._items[m]["name"] for m in members[:3]]
                member_text = "、".join(names) + ((" 等 %d 张" % stack) if stack > 3 else "")
            entries.append(dict(name=it["name"], kind=it.get("kind", ""), stack=stack,
                                pair=pair, members=member_text))
            if stack > 1:
                stacks += 1
            if pair:
                pairs += 1
            copy_count += 2 if pair else 1
            bake_count += 1
        return dict(entries=entries, count=len(entries), copyCount=copy_count,
                    bakeCount=bake_count, stacks=stacks, pairs=pairs,
                    selected=bool(selected), usingSelection=bool(selected))

    def _export_done(self, res, kind="export"):
        if not isinstance(res, dict):
            self.notice.emit(str(res) if res else "导出失败 / Export failed")
            return
        dest = str(res.get("dest") or "")
        count = int(res.get("count") or 0)
        renamed = int(res.get("renamed") or 0)
        failed = list(res.get("failed") or [])
        self._last_dest = dest
        if kind == "raw":
            title = "RAW 复制完成" if count else "没有复制 RAW"
            head = "已复制 RAW：%d 个文件" % count
        else:
            title = "导出完成" if count else ("导出失败" if failed else "没有导出文件")
            head = "已导出：成功 %d 个文件" % count
        if renamed:
            head += "，另有 %d 个因重名自动改名（-1、-2…）" % renamed
        if failed:
            head += "，失败 %d 个" % len(failed)
        lines = [head]
        for name, err in failed[:3]:
            lines.append("· %s：%s" % (name, err))
        if len(failed) > 3:
            lines.append("… 另有 %d 个失败未列出" % (len(failed) - 3))
        if dest:
            lines.append("保存位置：" + dest)
        lines.append("同名文件不会覆盖，会自动追加 -1、-2 后缀。")
        confirm = "打开文件夹" if dest and os.path.isdir(dest) else "知道了"
        self.dialog.emit(kind + "Done", title, "\n".join(lines), confirm, "关闭", False)

    @Slot(bool)
    def exportFiles(self,bake):
        ids=self.selection() or self.targets()
        if not ids:
            self.notice.emit("没有可导出的照片 / Nothing to export")
            return
        dest=QFileDialog.getExistingDirectory(None,"选择导出位置 / Export to",self._dialog_dir("exportDir"))
        if not dest:
            return
        self._remember_dir("exportDir",dest)
        rows=[]
        for mid in ids if bake else self.physical(ids):
            rec=self.records[mid]
            tags=[self.db.tags[t]["name"] for t in rec.get("tags",[]) if t in self.db.tags]
            rows.append((dict(self._items[mid]),rec.get("edits",{}),tags if self.opt["tagDirs"] else []))
        self.notice.emit("正在导出 / Exporting…")
        self._submit("export",develop.export_files,(rows,dest,bake,self.opt["profiles"][:]),
                     lambda res:self._export_done(res,"export"),independent=True)

    @Slot()
    def findRaw(self):
        paths=[Path(self._items[i]["path"]) for i in self.physical(self.selection() or self.targets())]
        stems={p.stem.casefold() for p in paths if p.suffix.lower() in (".jpg",".jpeg")}
        if not stems:
            self.notice.emit("请选择 JPEG / Select JPEGs")
            return
        src=QFileDialog.getExistingDirectory(None,"搜索 RAW / Search RAW",self._dialog_dir("",self.folder or self.root))
        if not src:
            return
        self._raw=dict(stems=stems, source=src, matches=[])
        self.notice.emit("正在查找同名 RAW / Searching RAW…")
        self._submit("rawscan",develop.raw_matches,(stems,src),self._raw_scanned)

    def _raw_scanned(self, matches):
        state=self._raw
        if not state:
            return
        matches=list(matches or [])
        total=len(state["stems"])
        if not matches:
            self._raw=None
            self.dialog.emit("info","未找到匹配的 RAW",
                             "在所选目录及其子文件夹中没有找到与这些 JPEG 同名的 RAW 文件（共检查 %d 张 JPEG）。\n原文件不受影响，没有复制任何文件。" % total,
                             "知道了","",False)
            return
        state["matches"]=matches
        matched={Path(p).stem.casefold() for p,_ in matches}
        missing=max(0,total-len(matched))
        names=[Path(p).name for p,_ in matches]
        preview="、".join(names[:6])+(" 等 %d 个" % len(names) if len(names)>6 else "")
        lines=["匹配到 %d 张同名 RAW（对应 %d / %d 张 JPEG）：" % (len(matches), len(matched), total), preview]
        if missing:
            lines.append("另有 %d 张 JPEG 未找到同名 RAW。" % missing)
        lines.append("接下来选择复制目标；原 RAW 文件保留不动。")
        self.dialog.emit("rawCopy","找到匹配的 RAW","\n".join(lines),"选择复制位置…","取消",False)

    def _copy_raw(self):
        state=self._raw
        if not state or not state.get("matches"):
            return
        dest=QFileDialog.getExistingDirectory(None,"复制到 / Copy to",self._dialog_dir("rawDir"))
        if not dest:
            return
        self._remember_dir("rawDir",dest)
        entries=[]
        for path,stamp in state["matches"]:
            p=Path(path)
            entries.append((dict(path=str(p),kind="raw",name=p.name,_stamp=stamp,_libraryKey=""),{},[]))
        self._raw=None
        self.notice.emit("正在复制 RAW / Copying RAW…")
        self._submit("rawcopy",develop.export_files,(entries,dest,False,[]),
                     lambda res:self._export_done(res,"raw"),independent=True)

    @Slot(result="QVariantMap")
    def alignment(self):
        ids=self.selection()
        if len(ids)!=2:
            return {}
        a,b=[self._items[i] for i in ids]
        if not (a.get("body") and b.get("body") and a["body"]!=b["body"] and a["shotTime"] and b["shotTime"]):
            return {}
        return dict(reference=a["body"],target=b["body"],offset=a["clock"]-b["shotTime"])

    @Slot()
    def align(self):
        ids=self.selection()
        if len(ids)!=2:
            self.notice.emit("请选择两张同时拍摄的照片 / Select two simultaneous shots")
            return
        a,b=[self._items[i] for i in ids]
        if not (a.get("body") and b.get("body") and a["body"]!=b["body"] and a["shotTime"] and b["shotTime"]):
            self.notice.emit("需要不同机身及拍摄时间 / Missing EXIF or same camera")
            return
        offset=a["clock"]-b["shotTime"]
        self.option("offsets",{**self.opt["offsets"],b["body"]:offset})
        self.filter("sort",2)
        self.notice.emit(f'{b["body"]}  {offset:+.3f} s')

    @Slot(int)
    def focusPoints(self,mid):
        if mid not in self._items:
            return
        it=self._items[mid]
        if "af" in it:
            if not it["af"] and mid == self.current():
                self.notice.emit("这张照片未记录可用的 AF 坐标")
            return
        def accept(notes):
            if mid not in self._items:
                return
            it["af"]=capture.points(notes.get(os.path.normcase(it["path"]),{}),it)
            if not it["af"] and mid == self.current():
                self.notice.emit("这张照片未记录可用的 AF 坐标" if capture.TOOL
                                 else "未安装 ExifTool / ExifTool required")
            self._touch()
        self._submit("af"+str(mid),capture.exiftool,([it["path"]],),accept,True)

    @Slot()
    def sharpest(self):
        group=self._strip[:]
        if not group:
            return
        self.notice.emit("正在评估清晰度 / Analyzing…")
        def accept(scores):
            if not scores or self._strip!=group:
                return
            best=max(scores,key=scores.get)
            self.scoring={str(i):round(100*v/max(scores[best],1e-6),1) for i,v in scores.items()}
            self.show(best)
        self._submit("sharp",capture.score_burst,([dict(self._items[i]) for i in group],),accept)

    @Slot(int)
    def playMotion(self,mid):
        if mid not in self._items:
            return
        if not self._temp:
            self._temp=tempfile.TemporaryDirectory(dir=self.db.path.parent,ignore_cleanup_errors=True)
        self._submit("motion",capture.motion_file,(self._items[mid]["path"],self._temp.name),
                     lambda path:self.motionReady.emit(mid,QUrl.fromLocalFile(path).toString()))

    @Slot(bool)
    def compose(self,apple=False):
        if len(self._strip)<2:
            return
        path=QFileDialog.getSaveFileName(None,"Live Photo" if apple else "Motion Photo",
                  str(Path(self._dialog_dir("exportDir"))/("Live.jpg" if apple else "Motion.jpg")),"JPEG (*.jpg)")[0]
        if not path:
            return
        paths=[self._items[i]["path"] for i in self._strip]
        self.notice.emit("合成中 / Encoding…")
        self._submit("compose",capture.compose,(paths,self._items[self.current()]["path"],path,apple),
                     self.notice.emit,independent=True)


    def _save_cursor(self):
        if self._loadedFolder and self._focus in self._items:
            path=self._items[self._focus]["path"]
            self._saved[self._loadedFolder]=([self._items[i]["path"] for i in self._selection if i in self._items],path)
            tab=self.db.tabs.get(self._loadedRoot)
            if tab and tab.get("folder")==self._loadedFolder:
                tab["cursor"]=path
                self.db.dirty()

    @Slot(str,bool)
    def expand(self,path,opened):
        (self._expanded if opened else self._collapsed).add(path)
        (self._collapsed if opened else self._expanded).discard(path)
        self._tree_changed()

    @Slot(str,result="QVariantList")
    def candidates(self, text):
        return [dict(key=f"replace:{i}",name=self._items[i]["name"],icon="image")
                for i in self._ids if i not in self._slots and text.casefold() in self._items[i]["name"].casefold()]

    @Slot(int)
    def replaceSlot(self,mid):
        if self._mode=="compare" and mid in self._positions and mid not in self._slots and self._active not in self._pins:
            self._slots[self._active]=mid
            self._strip=self._slots[:]
            self.activate(self._active)

    @Slot("QVariantList",bool)
    def band(self,ids,add):
        if not add:
            self._selection.clear()
        self._selection.update(i for i in ids if i in self._positions)
        if ids and ids[-1] in self._positions:
            self._focus=ids[-1]
        self._touch()

    @Slot()
    def chooseEditor(self):
        path=QFileDialog.getOpenFileName(None,"选择编辑软件 / Choose editor",self._dialog_dir(),"Application (*.exe)")[0]
        if path:
            self.option("editor",path)

    @Slot()
    def editCopy(self):
        from PySide6.QtCore import QProcess
        if not self.opt["editor"]:
            self.chooseEditor()
        program=self.opt["editor"]
        if not program or self.current() not in self._items:
            return
        it=dict(self._items[self.current()])
        if it["kind"]=="video":
            return
        dest=self.db.path.parent/"edits"/uuid.uuid4().hex
        dest.mkdir(parents=True)
        def launch(_):
            if not QProcess.startDetached(program,[str(dest/(Path(it["path"]).stem+".jpg"))])[0]:
                self.notice.emit("无法启动编辑器 / Could not start editor")
        self._submit("external",develop.export_files,([(it,self.records[self.current()].get("edits",{}),[])],
                     dest,True,self.opt["profiles"][:]),launch,independent=True)

    @Slot(str)
    def removeProfile(self,name):
        self.option("profiles",[p for p in self.opt["profiles"] if Path(p).stem!=name])
        self._atlases.pop(name,None)
        self.texturesChanged.emit()

    @Slot()
    def extractRecipe(self):
        from app.core.nikon import extract
        raw=next((self._items[i]["path"] for i in self.physical(self.targets())
                  if self._items[i]["path"].lower().endswith((".nef",".nrw"))),None)
        if not raw:
            self.notice.emit("请选择尼康 RAW / Select Nikon RAW")
            return
        dest=QFileDialog.getSaveFileName(None,"Picture Control",
                     str(Path(self._dialog_dir("exportDir"))/Path(raw).stem),
                     "Picture Control (*.json)")[0]
        if dest:
            self._submit("extract",extract,(raw,dest),self.notice.emit,independent=True)

    @Slot()
    def openHdr(self):
        from app.core import hdr
        item=self._items.get(self.current(),{})
        if item.get("hdr") in ("Gain map","PQ","HLG"):
            self.notice.emit("HDR · scRGB …")
            self._submit("hdr",hdr.decode,(item["path"],item["hdr"]),
                         lambda img:self.hdrReady.emit(self._register(img)),True)

