"""Per-directory virtual albums. Runtime IDs never survive a MediaModel reset."""
from __future__ import annotations

import hashlib
import json
import os
from dataclasses import dataclass, field
from pathlib import Path

from app.core.session import _key, _save


def log_path(directory: Path, folder: str) -> Path:
    key = hashlib.sha256(_key(folder).encode("utf8")).hexdigest()
    return directory / "groups" / (key + ".json")


def identify(path: str):
    try:
        st = os.stat(path)
        return (os.path.basename(path), st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)
    except OSError:
        return None


@dataclass
class GroupBook:
    groups: list[dict] = field(default_factory=list)
    excluded: set[int] = field(default_factory=set)

    def recognize(self, clusters, order):
        manual = [g for g in self.groups if g["manual"]]
        locked = self.excluded.union(*(g["ids"] for g in manual))
        rank = {mid: i for i, mid in enumerate(order)}
        groups = list(manual)
        for cluster in clusters:
            ids = sorted((m for m in cluster if m not in locked), key=rank.get)
            if len(ids) > 1:
                groups.append(dict(ids=ids, cover=ids[0], manual=False))
        self.groups = sorted(groups, key=lambda g: min(rank[m] for m in g["ids"]))

    def edit(self, action, ids):
        if action == "clear":
            self.groups.clear()
            self.excluded.clear()
            return
        membership = {mid: g for g in self.groups for mid in g["ids"]}
        first = ids[0]
        group = membership.get(first)
        if action == "merge":
            # First destination retains both its fixed cover and member order.
            merged, seen = [], set()
            for mid in ids:
                if mid in seen:
                    continue
                source = membership.get(mid)
                members = source["ids"] if source else [mid]
                merged.extend(members)
                seen.update(members)
                if source:
                    self.groups.remove(source)
            if len(merged) < 2:
                raise ValueError("请至少选择两张照片")
            self.excluded.difference_update(seen)
            self.groups.append(dict(ids=merged, cover=group["cover"] if group else first, manual=True))
        elif group and action == "cover":
            group.update(cover=first, manual=True)
        elif group and action in ("remove", "dissolve"):
            if action == "dissolve" or len(group["ids"]) == 2:
                self.excluded.update(group["ids"])
                self.groups.remove(group)
            else:
                group["ids"].remove(first)
                self.excluded.add(first)
                group.update(manual=True)
                if group["cover"] == first:
                    group["cover"] = group["ids"][0]
        else:
            raise ValueError("照片组已变更，请重新选择")

    def save(self, path, folder, identities):
        active = sorted(self.excluded.union(*(g["ids"] for g in self.groups)))
        # Keys below are local references within this snapshot, never model indices on load.
        _save(path, dict(version=1, folder=_key(folder), groups=self.groups,
                         excluded=sorted(self.excluded),
                         files={m: identities[m] for m in active}))

    @classmethod
    def load(cls, path, folder, rows):
        data = json.loads(path.read_text(encoding="utf8"))
        if data["version"] != 1 or data["folder"] != _key(folder):
            raise ValueError("分类日志版本或目录不匹配")
        identities, by_file, exact = {}, {}, {}
        for mid, photo in rows:
            record = identify(photo)
            if record:
                identities[mid] = record
                exact[record] = mid
                if record[2]:
                    by_file.setdefault(record[1:], []).append(mid)
        mapping = {}
        used = set()
        # Exact names take precedence over rename inference (including hard links).
        files = data["files"]
        for key, rec in sorted(files.items(), key=lambda pair: tuple(pair[1]) not in exact):
            mid = exact.get(tuple(rec))
            matches = by_file.get(tuple(rec[1:]), ())
            if mid is None and len(matches) == 1:
                mid = matches[0]
            if mid is not None and mid not in used:
                mapping[int(key)] = mid
                used.add(mid)
        book = cls(excluded={mapping[k] for k in data["excluded"] if k in mapping})
        claimed = set(book.excluded)
        for group in data["groups"]:
            ids = [mapping[k] for k in group["ids"] if k in mapping]
            if claimed.intersection(ids) or len(set(ids)) != len(ids):
                raise ValueError("照片组有重复成员")
            claimed.update(ids)
            if len(ids) >= 2:
                cover = mapping.get(group["cover"])
                book.groups.append(dict(ids=ids, cover=cover if cover in ids else ids[0],
                                        manual=bool(group["manual"])))
            elif group["manual"]:
                book.excluded.update(ids)
        return book, identities
