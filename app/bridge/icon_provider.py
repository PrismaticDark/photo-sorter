"""SVG 矢量图标提供器（image://icon/<name>/<hexcolor>）。

直接用 QtSvg 栅格化 SVG 并按请求颜色染色，彻底摆脱对
Qt5Compat.GraphicalEffects.ColorOverlay 着色器的依赖：
在 GPU 渲染与纯软件渲染（QSG_RHI_BACKEND=software / 无独显环境）
以及浅色 / 深色主题切换下都能保持一致的清晰度与准确配色。
"""

from __future__ import annotations

from pathlib import Path

from PySide6.QtCore import QByteArray, QSize, Qt
from PySide6.QtGui import QColor, QImage, QPainter
from PySide6.QtQuick import QQuickImageProvider
from PySide6.QtSvg import QSvgRenderer


class SvgIconProvider(QQuickImageProvider):
    """按路径 `image://icon/<icon_name>/<hex_color>` 渲染单色 SVG 图标。"""

    def __init__(self, icons_dir: Path) -> None:
        super().__init__(QQuickImageProvider.ImageType.Image)
        self._icons_dir = Path(icons_dir)
        self._svg_cache: dict[str, QByteArray] = {}

    def _load_svg_bytes(self, name: str) -> QByteArray | None:
        key = name.strip().lower()
        if not key or "/" in key or "\\" in key or ".." in key:
            return None
        cached = self._svg_cache.get(key)
        if cached is not None:
            return cached
        path = self._icons_dir / f"{key}.svg"
        if not path.is_file():
            return None
        try:
            data = QByteArray(path.read_bytes())
        except OSError:
            return None
        self._svg_cache[key] = data
        return data

    def requestImage(self, id: str, size: QSize, requestedSize: QSize) -> QImage:
        parts = str(id or "").split("/", 1)
        name = parts[0] if parts else ""
        color_hex = parts[1] if len(parts) > 1 else "212121"

        w = requestedSize.width() if requestedSize.width() > 0 else 48
        h = requestedSize.height() if requestedSize.height() > 0 else w
        w = max(1, min(w, 512))
        h = max(1, min(h, 512))

        img = QImage(w, h, QImage.Format.Format_ARGB32_Premultiplied)
        img.fill(Qt.GlobalColor.transparent)

        svg_bytes = self._load_svg_bytes(name)
        if svg_bytes is None:
            if size is not None:
                size.setWidth(w)
                size.setHeight(h)
            return img

        renderer = QSvgRenderer(svg_bytes)
        if renderer.isValid():
            painter = QPainter(img)
            painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
            painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
            renderer.render(painter)

            color = QColor("#" + color_hex.lstrip("#"))
            if not color.isValid():
                color = QColor("#212121")
            painter.setCompositionMode(QPainter.CompositionMode.CompositionMode_SourceIn)
            painter.fillRect(img.rect(), color)
            painter.end()

        if size is not None:
            size.setWidth(w)
            size.setHeight(h)
        return img
