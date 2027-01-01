"""Library projection. Physical rows remain the unit of the safe review plan."""
from __future__ import annotations

from collections import Counter, defaultdict
from copy import deepcopy
import json
import os
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

from PySide6.QtCore import QObject, QTimer, Signal

from app.core.marks import is_fav
from app.core.session import _key, _save
from app.core.scanner import _natural_key

MODULES = {
    "hist": ["clipping"],
    "exposure": ["iso", "speed", "aperture", "ev"],
    "tags": [],
    "camera": ["camera", "lens", "focal", "serial", "make", "white", "flash",
               "meter", "mode", "equiv", "software", "orientation", "artist", "copyright"],
    "recipe": ["recipe", "style", "contrast", "saturation", "sharpness"],
    "file": ["date", "dimensions", "bytes", "folder", "type", "hdr", "pair", "live", "duration"],
    "crop": ["aspect", "crop", "rotation", "angle"]
}
DEFAULTS = dict(setupComplete=False, gpu=True, theme=0, language=1, square=False, advance=False, rounds=True, keep=True,
                flat=False, merge=True, raw=False, fold=True, hdr=False, hdrConfigured=False, enlarge=False,
                seconds=3, wheel=0, double=0, info=True, strip=True, hints=True,
                sidebar=False, size=202, modules=list(MODULES), hidden=[], scheme=0,
                bindings={}, profiles=[], offsets={}, tagDirs=True, editor="", exportDir="", rawDir="", version="2.1.0")
KEYS = dict(folder="Ctrl+Shift+O", file="Ctrl+O", undo="Ctrl+Z", redo="Ctrl+Shift+Z",
            export="Ctrl+E", refresh="Ctrl+R", raw="Ctrl+Alt+R", settings="Ctrl+,",
            palette="Ctrl+K", search="Ctrl+F", tab="Ctrl+Tab", all="Ctrl+A",
            prev="A", next="D", before="W", after="S", play="P", pick="F", reject="X",
            clear="U", tags="T", compare="C", af="Q", info="I", sidebar="B", filters="Shift+V",
            edit="R", copy="Ctrl+Shift+C", paste="Ctrl+Shift+V", review="Ctrl+Enter",
            rotate="Ctrl+]", full="F11", zoom="Z", shortcuts="~", align="Ctrl+Shift+T",
            first="Alt+1", second="Alt+2", resume="Ctrl+Space", grid="G", film="H",
            **{f"star{i}":str(i) for i in range(6)})
SCHEMES = [{}, dict(pick="P", play="Ctrl+P", prev="Left", next="Right", grid="G",
                    compare="C", edit="R"),
           dict(pick="T", tags="Shift+T", clear="Shift+U", prev="Left", next="Right",
                **{f"star{i}":f"Ctrl+{i}" for i in range(6)})]
FACETS = ("camera", "lens", "focal", "type", "hdr", "iso", "aperture", "speed")
PALETTE = ["#ff453a", "#ff9500", "#ffcc00", "#30c759", "#28baca", "#007aff", "#af52de", "#ff4280"]


def identity(path):
    try:
        st = os.stat(path)
        return [st.st_size, st.st_mtime_ns, st.st_dev, st.st_ino]
    except OSError:
        return None


def _filters(value):
    if not isinstance(value, dict):
        return {}
    return {k: v for k, v in value.items()
            if isinstance(v, str if k in ("search", "status") else list)}


class LibraryStore(QObject):
    """Single writer, detached snapshots, never store jobs or file permissions."""
    failed = Signal(str)

    def __init__(self, path, parent=None):
        super().__init__(parent)
        self.path = Path(path)
        try:
            data = json.loads(self.path.read_text(encoding="utf8"))
            if not isinstance(data, dict):
                data = {}
        except (ValueError, OSError):
            data = {}
        # Existing Studio libraries predate the tour. Persist False on a new
        # profile too, since startup itself can write the library before setup.
        existing_profile = isinstance(data.get("options"), dict)
        for field in ("records", "options", "tabs", "tags", "presets"):
            if not isinstance(data.get(field), dict):
                data[field] = {}
        self.records = {k: v for k, v in data["records"].items()
                        if isinstance(v, list) and len(v) == 2 and isinstance(v[1], dict)}
        for _, record in self.records.values():
            if not isinstance(record.get("tags", []), list):
                record.pop("tags", None)
            if not isinstance(record.get("edits", {}), dict):
                record.pop("edits", None)
        self.options = deepcopy(DEFAULTS)
        self.options["setupComplete"] = existing_profile
        for key, value in data["options"].items():
            if key not in DEFAULTS or type(value) is type(DEFAULTS[key]):
                self.options[key] = value
        self.options.pop("autoHide", None)
        # Older profiles saved the automatic upscaling default alongside user options.
        if not self.options.get("fitOnOpenV2"):
            self.options.update(enlarge=False, fitOnOpenV2=True)
        if self.options["theme"] not in range(3):
            self.options["theme"] = DEFAULTS["theme"]
        if self.options["scheme"] not in range(len(SCHEMES)):
            self.options["scheme"] = DEFAULTS["scheme"]
        self.options["bindings"] = {
            scheme: {k: v for k, v in mapping.items() if k in KEYS and isinstance(v, str)}
            for scheme, mapping in self.options["bindings"].items() if isinstance(mapping, dict)}
        self.options["profiles"] = [p for p in self.options["profiles"] if isinstance(p, str) and p]
        self.options["offsets"] = {k: v for k, v in self.options["offsets"].items()
                                   if type(v) in (int, float)}
        self.tabs = {k: v for k, v in data["tabs"].items() if isinstance(v, dict)}
        for root, tab in self.tabs.items():
            if not isinstance(tab.get("folder"), str) or not tab["folder"]:
                tab["folder"] = root
            tab["filters"] = _filters(tab.get("filters"))
            if tab.get("sort") not in range(8):
                tab["sort"] = 0
        self.active = data.get("active") if isinstance(data.get("active"), str) else ""
        self.tags = {k: v for k, v in data["tags"].items()
                     if isinstance(v, dict) and isinstance(v.get("name"), str)}
        self.presets = {k: _filters(v) for k, v in data["presets"].items()}
        self.writer = ThreadPoolExecutor(1, thread_name_prefix="library-save")
        self.timer = QTimer(self, singleShot=True, interval=350)
        self.timer.timeout.connect(self.flush)
        self.closed = False

    def dirty(self):
        if not self.closed and not self.timer.isActive():
            self.timer.start()

    def flush(self):
        self.timer.stop()
        # Record values are immutable after insertion.
        data = dict(version=1, records=self.records.copy(), active=self.active,
                    options=deepcopy(self.options), tabs=deepcopy(self.tabs),
                    tags=deepcopy(self.tags), presets=deepcopy(self.presets))
        future = self.writer.submit(_save, self.path, data)
        future.add_done_callback(self._done)

    def _done(self, result):
        if result.exception():
            self.failed.emit(str(result.exception()))

    def close(self):
        if not self.closed:
            if self.timer.isActive():
                self.flush()
            self.closed = True
            self.writer.shutdown()

    def read(self, item):
        key = item.setdefault("_libraryKey", _key(item["path"]))
        entry = self.records.get(key)
        if (isinstance(entry, list) and len(entry) == 2
                and entry[0] == item.get("_stamp") and isinstance(entry[1], dict)):
            return entry[1]
        return {}

    def write(self, item, record):
        key = item.setdefault("_libraryKey", _key(item["path"]))
        if record:
            self.records[key] = [item["_stamp"], record]
        else:
            self.records.pop(key, None)
        self.dirty()


def pairs(items, options):
    """One-to-one pairing. Never hide extra RAW files or link across subfolders."""
    buckets = defaultdict(lambda: [[], []])
    for mid, item in items.items():
        stem, ext = os.path.splitext(item["path"])
        if item["kind"] == "raw" or ext.lower() in (".jpg", ".jpeg"):
            buckets[os.path.normcase(stem).casefold()][int(item["kind"] == "raw")].append(mid)
    twins = {}
    hidden = set()
    for jpgs, raws in buckets.values():
        for jpg, raw in zip(jpgs, raws):
            twins[jpg] = raw
            twins[raw] = jpg
            if options["merge"]:
                hidden.add(jpg if options["raw"] else raw)
    return twins, hidden


def status(item, rec):
    state = item.get("_state")
    if is_fav(state):
        return "pick"
    if state == "delete":
        return "reject"
    return "pending" if state == "pending" or rec.get("seen") else "new"


def project(items, records, twins, hidden, filters, order, options):
    stats = Counter()
    facets = {k: Counter() for k in FACETS}
    counts = Counter()
    ids = []
    text = filters.get("search", "").casefold()
    marks = filters.get("status")
    stars = filters.get("stars", [])
    tags = filters.get("tags", [])
    params = [(k, filters[k]) for k in FACETS if filters.get(k)]
    for mid, item in items.items():
        if mid in hidden:
            continue
        rec = records[mid]
        st = status(item, rec)
        stats[st] += 1
        stats["total"] += 1
        own = rec.get("tags", [])
        counts.update(own)
        for key, counter in facets.items():
            value = item.get(key)
            if value:
                counter[value] += 1
        if marks and marks != st and not (marks == "unmarked" and st in ("new", "pending")):
            continue
        if stars and rec.get("stars", 0) not in stars:
            continue
        if tags and not all(t in own for t in tags):
            continue
        if any(item.get(k) not in values for k, values in params):
            continue
        if text and text not in item["name"].casefold() and (
                not options["merge"] or mid not in twins or text not in items[twins[mid]]["name"].casefold()):
            continue
        ids.append(mid)
    stats["unmarked"] = stats["new"] + stats["pending"]
    if order in (0, 1) and options.get("flat"):
        ids.sort(key=lambda i: _natural_key(items[i]["name"]), reverse=order==1)
    elif order == 1:
        ids.reverse()
    elif order in (2, 5):
        ids.sort(key=lambda i: items[i].get("clock") or items[i]["mtime"], reverse=(order == 5))
    elif order in (3, 6):
        ids.sort(key=lambda i: records[i].get("stars", 0), reverse=(order == 3))
    elif order in (4, 7):
        ids.sort(key=lambda i: items[i]["size"], reverse=(order == 4))
    return ids, dict(stats), dict(counts), {
        k: [dict(label=v, count=n) for v, n in c.most_common()] for k, c in facets.items() if c}


def stacks(ids, items):
    """Group by capture sequence, never by filesystem mtime or unrelated cameras."""
    groups = defaultdict(list)
    for mid in ids:
        it = items[mid]
        if it["kind"] == "video":
            continue
        seq = it.get("sequence")
        if (it.get("clock") and it.get("body")) or seq:
            groups[(it["folder"], it.get("body"), seq)].append(mid)
    lookup = {}
    for (_, _, seq), members in groups.items():
        members.sort(key=lambda i: items[i].get("clock", 0))
        run = []
        for mid in members:
            if run:
                a, b = items[run[-1]], items[mid]
                gap = b.get("clock", 0) - a.get("clock", 0)
                same_series=a.get("series") and a.get("series")==b.get("series")
                if not seq and (gap > (3 if same_series else .65)
                                or (not gap and not a.get("fraction") and not a.get("burst") and not b.get("burst"))
                                or (a.get("lens") and b.get("lens") and a["lens"] != b["lens"])):
                    run = []
            run.append(mid)
            if len(run) == 2:
                lookup[run[0]] = run
            if len(run) >= 2:
                lookup[mid] = run
    return lookup
