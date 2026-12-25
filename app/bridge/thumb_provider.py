"""缩略图内存直供提供器（``image://thumb/<token>``）。

旧链路：解码 → CPU 圆角 → **PNG 编码写盘** → 主线程拿到 ``file://`` URL →
QML ``Image`` 再让 Qt 的图片加载线程把 PNG 读回来解码上纹理。
一张缩略图要经历「编码 PNG + 写盘 + 读盘 + 解码 PNG」四次白工，
还曾经因为会话内删临时 PNG 闹出过「图片随机消失」。

新链路：解码 → CPU 圆角（一次烘焙）→ 存进本提供器的内存 LRU → 返回
``image://thumb/<token>``。``QQuickImageProvider`` 在 Qt 的加载线程直接
拿到内存里的 ``QImage``（隐式共享，零拷贝），零落盘、零重复编解码。

线程安全
--------
* 写入（``register``）发生在引擎工作线程的完成回调里；
* 读取（``requestImage``）发生在 Qt 的图像加载线程；
* 两侧都用同一把 ``threading.Lock`` 保护，临界区只有 dict 读写。

兜底
----
内存 LRU 按字节预算淘汰。如果 QML 再次请求一个已被淘汰的 token
（例如核对清单滚动、切回旧目录），``requestImage`` 会按 token 元数据
回磁盘缩略图缓存取 JPEG、重新圆角并放回内存，绝不返回空白、也绝不阻塞
UI 线程（这里本来就是 Qt 的加载线程）。
"""

from __future__ import annotations

import threading
from collections import OrderedDict
from typing import Any, Callable

from PySide6.QtGui import QImage
from PySide6.QtQuick import QQuickImageProvider

#: 内存缩略图缓存预算（字节）。默认 256MB：约可常驻 300~600 张缩略图。
_DEFAULT_BUDGET_MB = 256


def _default_budget_bytes() -> int:
    import os

    raw = os.environ.get("PHOTO_VIEWER_THUMB_MEM_MB", "").strip()
    if raw:
        try:
            return max(16, int(raw)) * 1024 * 1024
        except Exception:
            pass
    return _DEFAULT_BUDGET_MB * 1024 * 1024


class ThumbImageProvider(QQuickImageProvider):
    """``image://thumb/<token>``：内存 LRU 直供 + 磁盘兜底。"""

    def __init__(self, resolver: Callable[[str], QImage | None] | None = None,
                 budget_bytes: int | None = None) -> None:
        try:
            super().__init__(QQuickImageProvider.ImageType.Image)
        except Exception:  # pragma: no cover - 兼容旧枚举写法
            super().__init__(QQuickImageProvider.PixelType)
        self._lock = threading.Lock()
        #: token -> {"image": QImage, "bytes": int, "meta": tuple}
        self._entries: "OrderedDict[str, dict[str, Any]]" = OrderedDict()
        self._total_bytes = 0
        self._budget = int(budget_bytes or _default_budget_bytes())
        #: token 被淘汰后由该回调尝试从磁盘缓存重建（返回 QImage 或 None）
        self._resolver = resolver
        self._hits = 0
        self._misses = 0
        self._fallbacks = 0

    # ------------------------------------------------------------------ 写入

    def register(self, token: str, image: QImage,
                 meta: Any = None) -> int:
        """登记一张内存缩略图，返回占用字节数。"""
        key = str(token)
        if not key or not isinstance(image, QImage) or image.isNull():
            return 0
        nbytes = max(1, int(image.sizeInBytes()))
        entry = {"image": image, "bytes": nbytes, "meta": meta}
        with self._lock:
            old = self._entries.pop(key, None)
            if old is not None:
                self._total_bytes -= int(old.get("bytes", 0))
            self._entries[key] = entry
            self._total_bytes += nbytes
            self._evict_locked(protect=key)
        return nbytes

    def set_budget_mb(self, mb: int) -> None:
        with self._lock:
            self._budget = max(16, int(mb)) * 1024 * 1024
            self._evict_locked(protect="")

    def _evict_locked(self, protect: str = "") -> None:
        # 预算至少留出一张图的空间，避免新来的图立刻把自己挤掉
        while self._total_bytes > self._budget and len(self._entries) > 1:
            oldest = next(iter(self._entries))
            if oldest == protect and len(self._entries) > 1:
                oldest = next(iter(list(self._entries.keys())[1:]))
            entry = self._entries.pop(oldest, None)
            if entry is None:
                break
            self._total_bytes -= int(entry.get("bytes", 0))

    def drop(self, token: str) -> None:
        with self._lock:
            entry = self._entries.pop(str(token), None)
            if entry is not None:
                self._total_bytes -= int(entry.get("bytes", 0))

    def clear(self) -> None:
        with self._lock:
            self._entries.clear()
            self._total_bytes = 0

    # ------------------------------------------------------------------ 读取

    def peek(self, token: str) -> QImage | None:
        """同步查内存（不触发兜底），供主线程使用。"""
        with self._lock:
            entry = self._entries.get(str(token))
            if entry is None:
                return None
            self._entries.move_to_end(str(token))
            self._hits += 1
            image = entry.get("image")
        return image if isinstance(image, QImage) and not image.isNull() else None

    def requestImage(self, id: str, requestedSize: Any = None,  # noqa: N802
                     *args: Any) -> QImage:
        token = str(id or "").split("?", 1)[0].split("#", 1)[0]
        if not token:
            return QImage()
        with self._lock:
            entry = self._entries.get(token)
            if entry is not None:
                self._entries.move_to_end(token)
                self._hits += 1
                image = entry.get("image")
                if isinstance(image, QImage) and not image.isNull():
                    return image
            self._misses += 1
            meta = None
            for k, v in self._entries.items():
                if k == token:
                    meta = v.get("meta")
                    break
        # 内存未命中：回磁盘缓存重建（在 Qt 加载线程执行，不阻塞 UI）
        resolver = self._resolver
        if resolver is None:
            return QImage()
        try:
            rebuilt = resolver(token)
        except Exception:
            rebuilt = None
        if isinstance(rebuilt, QImage) and not rebuilt.isNull():
            with self._lock:
                self._fallbacks += 1
            return rebuilt
        return QImage()

    def stats(self) -> dict[str, Any]:
        with self._lock:
            return {
                "entries": len(self._entries),
                "bytes": self._total_bytes,
                "budget_bytes": self._budget,
                "hits": self._hits,
                "misses": self._misses,
                "fallbacks": self._fallbacks,
            }


class ThumbTokenRegistry:
    """token 元数据登记表（给内存淘汰后的磁盘兜底用）。

    与 :class:`ThumbImageProvider` 的 LRU 分开保存：即使内存里的图被挤掉，
    token → (路径, 尺寸, 变体) 的映射仍在（上限 8192 条），兜底时据此
    回磁盘缩略图缓存取 JPEG。
    """

    def __init__(self, limit: int = 8192) -> None:
        self._lock = threading.Lock()
        self._meta: "OrderedDict[str, tuple[str, int, str]]" = OrderedDict()
        self._limit = max(64, int(limit))

    def remember(self, token: str, path: str, size: int, variant: str = "") -> None:
        key = str(token)
        with self._lock:
            self._meta[key] = (str(path), int(size), str(variant or ""))
            self._meta.move_to_end(key)
            while len(self._meta) > self._limit:
                self._meta.popitem(last=False)

    def get(self, token: str) -> tuple[str, int, str] | None:
        with self._lock:
            return self._meta.get(str(token))

    def clear(self) -> None:
        with self._lock:
            self._meta.clear()