"""Fast, cancellable directory scanning for the media tree.

The scanner is intentionally free of Qt / thread creation so it can be run
inside a worker thread.  ``app.core.media.is_media`` decides whether a file
counts as media.
"""

from __future__ import annotations

import os
import re
import threading
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

try:  # media.py is owned by another module in this project
    from app.core.media import RAW_EXTS, is_media
except Exception:  # pragma: no cover - resolved lazily below
    is_media = None  # type: ignore[assignment]
    RAW_EXTS = {  # type: ignore[assignment]
        ".raf", ".cr2", ".cr3", ".nef", ".nrw", ".arw", ".srf", ".sr2",
        ".orf", ".rw2", ".pef", ".dng", ".raw", ".3fr", ".erf", ".mrw",
        ".kdc", ".dcr", ".mos", ".iiq", ".x3f",
    }


#: Directories that are never worth scanning on Windows.
SKIP_DIR_NAMES = frozenset(
    {
        "$Recycle.Bin",
        "System Volume Information",
        "$Windows.~BT",
        "Recovery",
    }
)

#: How many files are visited between two progress callbacks.
PROGRESS_EVERY = 200

_NUM_RE = re.compile(r"(\d+)")


@dataclass
class DirNode:
    path: str
    name: str
    media_count: int = 0
    media_total: int = 0
    size_total: int = 0
    #: 目录（含下级）最近修改时间，用于工作区按「时间」排序文件夹
    mtime: float = 0.0
    children: list["DirNode"] = field(default_factory=list)
    parent: "DirNode | None" = None


def _natural_key(name: str) -> tuple:
    """Sort key that orders embedded numbers by their numeric value (case-insensitive)."""
    parts = _NUM_RE.split(name)
    key: list = []
    for part in parts:
        if part.isdecimal():
            try:
                key.append((1, int(part), ""))
            except (TypeError, ValueError):
                key.append((0, 0, part.lower()))
        else:
            key.append((0, 0, part.lower()))
    return (tuple(key), name)


def _resolve_is_media() -> Callable[[str], bool]:
    """Return the ``is_media`` callable, importing lazily when needed."""
    global is_media
    if is_media is None:
        from app.core.media import is_media as _im

        is_media = _im
    return is_media


def _is_skipped_dir(name: str) -> bool:
    if not name:
        return True
    if name.startswith("."):
        return True
    return name in SKIP_DIR_NAMES


def _emit(on_progress: Callable[[int, str], None] | None, media_total: int, path: str) -> None:
    if on_progress is None:
        return
    try:
        on_progress(media_total, path)
    except Exception:
        # A broken progress callback must never kill the scan.
        pass


def list_media(dir_path: str | Path, cancel: threading.Event | None = None) -> list[str]:
    """Return the media files directly inside *dir_path* (no sub directories).

    The result is sorted by file name using a natural ordering, so ``img2``
    comes before ``img10``.
    """
    media_check = _resolve_is_media()
    try:
        iterator = os.scandir(dir_path)
    except (OSError, ValueError):
        return []

    out: list[tuple[str, str]] = []
    try:
        with iterator:
            for entry in iterator:
                if cancel is not None and cancel.is_set():
                    return []
                try:
                    if not entry.is_file():
                        continue
                except OSError:
                    continue
                try:
                    if not media_check(entry.path):
                        continue
                except Exception:
                    continue
                out.append((entry.name, entry.path))
    except OSError:
        return []

    out.sort(key=lambda item: _natural_key(item[0]))
    return [path for _name, path in out]


def scan_tree(
    root: str | Path,
    on_progress: Callable[[int, str], None] | None = None,
    cancel: threading.Event | None = None,
    max_depth: int = 64,
    follow_symlinks: bool = False,
) -> DirNode | None:
    """Scan *root* and build a :class:`DirNode` tree.

    Returns ``None`` when the scan was cancelled or the root does not exist.
    """
    media_check = _resolve_is_media()
    root_path = os.path.abspath(os.fspath(root))

    if cancel is not None and cancel.is_set():
        return None

    if not os.path.isdir(root_path):
        return None

    state = {
        "files": 0,
        "media": 0,
        "visited": set(),
    }

    def _scan_dir(abs_path: str, depth: int) -> DirNode | None:
        if cancel is not None and cancel.is_set():
            return None

        # 即使不跟随符号链接，也要防目录环（Windows junction 在
        # is_dir(follow_symlinks=False) 下仍可能是 True）。统一用真实路径
        # 去重，同时不跟随时就跳过 junction / 符号链接目录。
        try:
            real = os.path.realpath(abs_path)
        except OSError:
            real = abs_path
        if real in state["visited"]:
            return None
        state["visited"].add(real)

        node = DirNode(path=abs_path, name=os.path.basename(abs_path.rstrip("\\/")) or abs_path)
        try:
            node.mtime = float(os.stat(abs_path).st_mtime)
        except OSError:
            node.mtime = 0.0

        # 同名 JPG+RAW 是同一张照片（照片墙只显示一格），统计时也只算一张
        jpg_stems: set[str] = set()
        raw_stems: set[str] = set()

        sub_dirs: list[str] = []
        try:
            with os.scandir(abs_path) as it:
                for entry in it:
                    if cancel is not None and cancel.is_set():
                        return None
                    try:
                        if not follow_symlinks:
                            is_junction = getattr(entry, "is_junction", None)
                            if callable(is_junction) and is_junction():
                                continue
                            if entry.is_symlink():
                                continue
                        is_dir = entry.is_dir(follow_symlinks=follow_symlinks)
                    except OSError:
                        continue
                    if is_dir:
                        if _is_skipped_dir(entry.name):
                            continue
                        sub_dirs.append(entry.path)
                        continue
                    try:
                        if not entry.is_file(follow_symlinks=follow_symlinks):
                            continue
                    except OSError:
                        continue
                    state["files"] += 1
                    try:
                        if media_check(entry.path):
                            node.media_count += 1
                            state["media"] += 1
                            try:
                                _stem, _ext = os.path.splitext(entry.name)
                                _ext = _ext.lower()
                                if _ext in (".jpg", ".jpeg"):
                                    jpg_stems.add(_stem.lower())
                                elif _ext in RAW_EXTS:
                                    raw_stems.add(_stem.lower())
                            except Exception:
                                pass
                            try:
                                node.size_total += entry.stat(follow_symlinks=False).st_size
                            except OSError:
                                pass
                    except Exception:
                        pass
                    if state["files"] % PROGRESS_EVERY == 0:
                        _emit(on_progress, state["media"], abs_path)
        except (PermissionError, OSError):
            # Unreadable directory: keep it in the tree, but empty.
            pass

        # 同名 JPG+RAW 只算一张（与照片墙的显示保持一致）
        _dup = len(jpg_stems & raw_stems)
        if _dup:
            node.media_count -= _dup
            state["media"] -= _dup

        # 与 list_media 保持一致的自然序，避免子节点顺序随文件系统变化。
        sub_dirs.sort(key=lambda s: _natural_key(os.path.basename(s)))

        # 根为第 1 层（depth=0），最多扫描 max_depth 层：
        # depth+1 < max_depth 时才继续深入，避免多扫一层。
        if depth + 1 < max_depth:
            for sub in sub_dirs:
                if cancel is not None and cancel.is_set():
                    return None
                child = _scan_dir(sub, depth + 1)
                if child is None:
                    if cancel is not None and cancel.is_set():
                        return None
                    continue
                child.parent = node
                node.children.append(child)

        # Roll children up into this node.
        node.media_total = node.media_count
        for child in node.children:
            node.media_total += child.media_total
            node.size_total += child.size_total
            if child.mtime > node.mtime:
                node.mtime = child.mtime
        return node

    result = _scan_dir(root_path, 0)
    if result is None:
        return None
    if cancel is not None and cancel.is_set():
        return None
    return result
