from __future__ import annotations

import hashlib
import os
import sqlite3
import threading
import time
from pathlib import Path

from PySide6.QtCore import Qt
from PySide6.QtGui import QImage


class ThumbCache:
    """磁盘缩略图缓存：SQLite 索引 + JPEG 文件，线程安全，失败不抛异常。

    并发说明（缩略图解码现在是 8 线程）：旧版把「算 key / 读文件 / 写文件 /
    写 SQLite」全塞在一把大锁里，8 个线程排队等锁，等于把并行解码又串回去了。
    现在：
      * 路径解析（realpath）结果按路径缓存，命中直接返回，不再每次都走系统调用；
      * 读 / 写 JPEG 文件不持锁（同名文件互相覆盖也只会是同一张图的同一份像素）；
      * SQLite 只在小锁内做短事务，并且每 N 次写入才 commit 一次。
    """

    def __init__(self, cache_dir: str | Path | None = None, max_mb: int = 2048) -> None:
        #: 保护内存索引 / 计数器（短临界区）
        self._lock = threading.RLock()
        #: 串行化 SQLite（sqlite3 默认线程模型下一次只允许一个写者）
        self._db_lock = threading.RLock()
        self._max_bytes = max(1, int(max_mb)) * 1024 * 1024
        self._hits = 0
        self._misses = 0
        self._errors = 0
        self._pending_last_used: dict[str, float] = {}
        self._puts_since_evict = 0
        self._puts_since_commit = 0
        #: 路径 -> 解析后的真实路径（realpath 是系统调用，同一张图只算一次）
        self._resolved: dict[str, str] = {}
        self._resolved_limit = 4096

        if cache_dir is None:
            self._dir = Path.home() / ".photo_viewer" / "thumbs"
        else:
            self._dir = Path(cache_dir)
        self._index_path = self._dir / "index.sqlite3"
        self._db: sqlite3.Connection | None = None

        try:
            self._dir.mkdir(parents=True, exist_ok=True)
        except Exception:
            self._errors += 1

        self._connect()

    # ---------- 内部工具 ----------

    def _connect(self) -> None:
        try:
            self._dir.mkdir(parents=True, exist_ok=True)
            db = sqlite3.connect(str(self._index_path), check_same_thread=False, timeout=10.0)
            db.execute("PRAGMA journal_mode=WAL")
            # 缩略图索引是可重建的派生数据：NORMAL 已经能保证一致性，
            # 每次写入都 fsync（FULL）在 8 线程下会明显拖慢解码。
            db.execute("PRAGMA synchronous=NORMAL")
            # 只读索引页走内存映射（256MB 上限）：几百~几千条索引的查询
            # 少一次 read() 系统调用，切目录 / 查看器 get_closest 更快。
            try:
                db.execute("PRAGMA mmap_size=268435456")
            except Exception:
                pass
            db.execute(
                "CREATE TABLE IF NOT EXISTS thumbs ("
                "key TEXT PRIMARY KEY, file TEXT, size INTEGER, bytes INTEGER, last_used REAL)"
            )
            # 兼容旧库：新增 path 列，用于「按文件路径取最近尺寸」的查看器快路径。
            # 旧行 path 为空时 get_closest 查不到，但新写入的缓存都带 path。
            for column, decl in (("path", "TEXT"), ("variant", "TEXT"),
                                 ("mtime", "INTEGER"), ("fsize", "INTEGER")):
                try:
                    db.execute(f"ALTER TABLE thumbs ADD COLUMN {column} {decl}")
                except Exception:
                    pass
            # 查看器 get_closest 走 (path, variant, mtime, fsize) 查询，
            # 没有索引时每次都要全表扫，几百条之后肉眼可见地卡。
            try:
                db.execute(
                    "CREATE INDEX IF NOT EXISTS idx_thumbs_path "
                    "ON thumbs(path, variant, mtime, fsize)"
                )
            except Exception:
                pass
            db.commit()
            self._db = db
        except Exception:
            self._errors += 1
            self._db = None

    def _flush_last_used(self) -> None:
        """把内存里缓存的 last_used 批量写回数据库。"""
        db = self._db
        with self._lock:
            if db is None or not self._pending_last_used:
                return
            items = list(self._pending_last_used.items())
            self._pending_last_used.clear()
        try:
            with self._db_lock:
                db.executemany("UPDATE thumbs SET last_used=? WHERE key=?",
                               [(ts, k) for k, ts in items])
                db.commit()
        except Exception:
            self._errors += 1

    def _stat_of(self, path: Path) -> tuple[int, int]:
        st = path.stat()
        return (int(st.st_mtime_ns), int(st.st_size))

    def _resolve(self, path: str | Path) -> str:
        """realpath 带缓存：缩略图请求动辄每秒上百次，每次都 realpath 太亏。"""
        raw = str(path)
        cached = self._resolved.get(raw)
        if cached is not None:
            return cached
        try:
            resolved = str(Path(raw).resolve())
        except Exception:
            resolved = raw
        if len(self._resolved) >= self._resolved_limit:
            self._resolved.clear()
        self._resolved[raw] = resolved
        return resolved

    # ---------- 对外接口 ----------

    def _key_from(self, resolved: str, size: int, mtime: int, fsize: int,
                  variant: str) -> str:
        """由已取得的 stat 结果算 key（避免算 key 时再 stat 一次导致版本漂移）。"""
        raw = f"{resolved}|{size}|{mtime}|{fsize}|{variant or ''}".encode("utf-8", "replace")
        return hashlib.sha1(raw).hexdigest()[:24]

    def key(self, path: str | Path, size: int, variant: str = "") -> str:
        """根据路径、大小、mtime、文件大小与显影变体计算缓存 key。"""
        resolved = self._resolve(path)
        try:
            size = int(size)
        except Exception:
            size = 0
        try:
            mtime, fsize = self._stat_of(Path(resolved))
        except Exception:
            mtime, fsize = 0, 0
        return self._key_from(resolved, size, mtime, fsize, variant)

    def _file_for(self, key: str) -> Path:
        return self._dir / f"{key}.jpg"

    def _load(self, fpath: Path, key: str) -> QImage | None:
        """读一张缓存图（不持锁：读文件是 IO，不该挡住别的线程）。"""
        if not fpath.exists():
            return None
        try:
            img = QImage(str(fpath))
        except Exception:
            self._errors += 1
            return None
        if img is None or img.isNull():
            try:
                fpath.unlink(missing_ok=True)
            except Exception:
                pass
            return None
        with self._lock:
            self._hits += 1
            self._pending_last_used[key] = time.time()
        return img

    def get(self, path: str | Path, size: int, variant: str = "") -> QImage | None:
        try:
            key = self.key(path, size, variant)
        except Exception:
            self._errors += 1
            self._misses += 1
            return None
        img = self._load(self._file_for(key), key)
        if img is None:
            self._misses += 1
        return img

    def get_closest(self, path: str | Path, want_size: int,
                    variant: str = "") -> QImage | None:
        """按文件路径取「尺寸最接近 want_size」的缓存（查看器快路径）。

        查看器目标边长和照片墙缩略图尺寸往往不同，原来的 get() 只按
        ``(path, size)`` 精确命中，导致查看器永远吃不到已有缓存。这里用
        path 索引挑一个最接近的缓存，先显示低清，再后台解原图替换。
        """
        resolved = self._resolve(path)
        try:
            want = int(want_size)
        except Exception:
            want = 0
        # 先取源文件当前版本；缓存行必须与之一致，否则就是过期缩略图
        try:
            cur_mtime, cur_fsize = self._stat_of(Path(resolved))
        except Exception:
            self._misses += 1
            return None
        db = self._db
        row = None
        if db is not None:
            try:
                with self._db_lock:
                    row = db.execute(
                        "SELECT key, file FROM thumbs WHERE path=? AND variant=? "
                        "AND mtime=? AND fsize=? "
                        "ORDER BY ABS(size-?) ASC LIMIT 1",
                        (resolved, variant or "", cur_mtime, cur_fsize, want),
                    ).fetchone()
            except Exception:
                self._errors += 1
                row = None
        if row is None:
            self._misses += 1
            return None
        key = str(row[0])
        fpath = Path(row[1]) if row[1] else self._file_for(key)
        img = self._load(fpath, key)
        if img is None:
            self._misses += 1
        return img

    def put(self, path: str | Path, size: int, image: QImage,
            variant: str = "", expect: tuple[int, int] | None = None) -> None:
        """写入缩略图。

        ``expect`` 是「开始解码前」取到的 (mtime_ns, size)。解码期间源文件可能
        被替换，此时写进去的是旧像素；只要与当前 stat 不一致就直接丢弃，
        避免把旧画面挂到新版本的 key 上。
        """
        try:
            if image is None or image.isNull():
                return
            size = int(size)
        except Exception:
            self._errors += 1
            return
        resolved = self._resolve(path)
        try:
            mtime, fsize = self._stat_of(Path(resolved))
        except Exception:
            mtime, fsize = 0, 0
        if expect is not None and (int(expect[0]), int(expect[1])) != (mtime, fsize):
            # 源文件在解码过程中变了：这份像素已经过期
            return
        key = self._key_from(resolved, size, mtime, fsize, variant)

        img = image
        longest = max(img.width(), img.height())
        if longest > size > 0:
            from app.core.decoder import fit_edge

            tw, th = fit_edge(img.width(), img.height(), size)
            img = img.scaled(tw, th, Qt.KeepAspectRatio, Qt.SmoothTransformation)
            if img.isNull():
                return

        try:
            self._dir.mkdir(parents=True, exist_ok=True)
        except Exception:
            pass
        fpath = self._file_for(key)
        tmp = self._dir / f".{key}.{os.getpid()}.{threading.get_ident()}.tmp"
        try:
            # 缩略图缓存只用于「下次打开同一文件夹瞬间出图」和查看器低清打底，
            # 88 → 84 肉眼无差别，单张编码从 ~2ms 降到 ~1.4ms；
            # 8 线程同时写时这部分本来会被放大。
            ok = img.save(str(tmp), "JPEG", 84)
        except Exception:
            ok = False
        if not ok:
            self._errors += 1
            try:
                tmp.unlink(missing_ok=True)
            except Exception:
                pass
            return
        try:
            os.replace(str(tmp), str(fpath))
        except Exception:
            self._errors += 1
            try:
                tmp.unlink(missing_ok=True)
            except Exception:
                pass
            return

        try:
            nbytes = int(fpath.stat().st_size)
        except Exception:
            nbytes = 0
        now = time.time()
        db = self._db
        if db is not None:
            try:
                with self._db_lock:
                    db.execute(
                        "INSERT INTO thumbs(key, file, size, bytes, last_used, path, variant, mtime, fsize) "
                        "VALUES(?,?,?,?,?,?,?,?,?) "
                        "ON CONFLICT(key) DO UPDATE SET file=excluded.file, size=excluded.size, "
                        "bytes=excluded.bytes, last_used=excluded.last_used, "
                        "path=excluded.path, variant=excluded.variant, "
                        "mtime=excluded.mtime, fsize=excluded.fsize",
                        (key, str(fpath), size, nbytes, now, resolved, variant or "",
                         mtime, fsize),
                    )
                    # 批量提交：每次 put 都 commit（含一次 WAL 落盘）在 8 线程下
                    # 是主要的串行瓶颈；缩略图索引丢了也只是重解码，不影响数据。
                    self._puts_since_commit += 1
                    if self._puts_since_commit >= 32:
                        self._puts_since_commit = 0
                        db.commit()
            except Exception:
                self._errors += 1
        with self._lock:
            self._pending_last_used.pop(key, None)
            self._puts_since_evict += 1
            need_evict = self._puts_since_evict >= 64
            if need_evict:
                self._puts_since_evict = 0
        if need_evict:
            self._flush_last_used()
            self._evict()

    def _evict(self) -> None:
        db = self._db
        if db is None:
            return
        try:
            with self._db_lock:
                rows = db.execute(
                    "SELECT key, file, bytes, last_used FROM thumbs ORDER BY last_used ASC"
                ).fetchall()
        except Exception:
            self._errors += 1
            return
        # 先清掉 DB 里没有记录的孤儿 jpg（例如 DB 被清空 / 损坏但文件残留），
        # 否则它们不计入配额，会一直占着磁盘。
        known = {str(row[0]) for row in rows}
        try:
            for p in self._dir.glob("*.jpg"):
                if p.stem not in known:
                    try:
                        p.unlink(missing_ok=True)
                    except Exception:
                        pass
        except Exception:
            self._errors += 1
        total = sum(int(row[2] or 0) for row in rows)
        if total <= self._max_bytes:
            return
        target = int(self._max_bytes * 0.8)
        for key, file, nbytes, _last_used in rows:
            if total <= target:
                break
            try:
                if file:
                    Path(file).unlink(missing_ok=True)
                else:
                    self._file_for(key).unlink(missing_ok=True)
            except Exception:
                pass
            total -= int(nbytes or 0)
            try:
                with self._db_lock:
                    db.execute("DELETE FROM thumbs WHERE key=?", (key,))
            except Exception:
                self._errors += 1
        try:
            with self._db_lock:
                db.commit()
        except Exception:
            self._errors += 1

    def set_max_mb(self, max_mb: int) -> None:
        """线程安全地更新缓存上限，缩容时立即执行淘汰。"""
        with self._lock:
            new_max = max(1, int(max_mb)) * 1024 * 1024
            shrunk = new_max < self._max_bytes
            self._max_bytes = new_max
        if shrunk:
            self._flush_last_used()
            self._evict()

    def clear(self) -> None:
        with self._lock:
            self._pending_last_used.clear()
        db = self._db
        if db is not None:
            try:
                with self._db_lock:
                    rows = db.execute("SELECT file FROM thumbs").fetchall()
            except Exception:
                rows = []
                self._errors += 1
            for (file,) in rows:
                try:
                    if file:
                        Path(file).unlink(missing_ok=True)
                except Exception:
                    pass
            try:
                with self._db_lock:
                    db.execute("DELETE FROM thumbs")
                    db.commit()
            except Exception:
                self._errors += 1
        try:
            for p in self._dir.glob("*.jpg"):
                p.unlink(missing_ok=True)
            for p in self._dir.glob("*.tmp"):
                p.unlink(missing_ok=True)
        except Exception:
            self._errors += 1
        with self._lock:
            self._resolved.clear()

    def close(self) -> None:
        """关闭 SQLite 连接（Windows 下删除缓存目录前需要）。"""
        db = self._db
        # 先把内存里缓存的 last_used 写回 DB，再断开连接，
        # 否则最后一批使用时间会丢（_flush_last_used 读的是 self._db）。
        if db is not None:
            try:
                self._flush_last_used()
            except Exception:
                pass
            try:
                with self._db_lock:
                    db.commit()
            except Exception:
                pass
        self._db = None
        if db is not None:
            try:
                db.close()
            except Exception:
                self._errors += 1

    def stats(self) -> dict[str, int]:
        self._flush_last_used()
        count = 0
        total = 0
        db = self._db
        if db is not None:
            try:
                with self._db_lock:
                    row = db.execute(
                        "SELECT COUNT(*), COALESCE(SUM(bytes),0) FROM thumbs").fetchone()
                count = int(row[0] or 0)
                total = int(row[1] or 0)
            except Exception:
                self._errors += 1
        with self._lock:
            hits, misses = self._hits, self._misses
        return {
            "count": count,
            "bytes": total,
            "hits": hits,
            "misses": misses,
        }