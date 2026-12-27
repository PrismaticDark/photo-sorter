"""选片工具。后台解码可见区域，Qt 主线程只接收当前请求的结果。"""
from __future__ import annotations

import threading
from collections import OrderedDict

from PySide6.QtCore import QObject, QRect, Signal, Slot, Qt
from PySide6.QtGui import QImage, QImageIOHandler, QImageReader

from app.core.decoder import decode_image, decode_video_frame, missing_decoder_hint
from app.core.engine import get_engine, Priority


def read_region(path, kind, rect, edge):
    """rect 是经过 EXIF 旋转后的图像坐标。返回图像和实际覆盖的源区域。"""
    if not rect:
        image = (decode_video_frame(path, max_edge=edge) if kind == "video"
                 else decode_image(path, max_edge=edge))
        if image is None or image.isNull():
            raise ValueError(missing_decoder_hint(path) or "无法解码这张照片")
        return image, ()
    x, y, w, h = rect
    region = QRect(x, y, w, h)
    reader = QImageReader(path)
    size = reader.size()
    clip = (reader.supportsOption(QImageIOHandler.ImageOption.ClipRect)
            and reader.transformation() == QImageIOHandler.Transformation.TransformationNone)
    if clip:
        region = region.intersected(QRect(0, 0, size.width(), size.height()))
        if region.isEmpty():
            raise ValueError("无效的图像区域")
        reader.setClipRect(region)
        if max(region.width(), region.height()) > edge:
            reader.setScaledSize(region.size().scaled(edge, edge, Qt.KeepAspectRatio))
        image = reader.read()
        if not image.isNull():
            return image, region.getRect()
    # PNG、旋转图片、RAW 等格式可能不支持区域解码。只将可见部分上传至纹理。
    if size.width() * size.height() > 80_000_000:
        raise ValueError("此格式无法分区读取超大原图，已保留预览")
    image = decode_image(path, max_edge=None)
    if image is None or image.isNull():
        raise ValueError(missing_decoder_hint(path) or "无法读取原图")
    if not image.rect().contains(region):
        raise ValueError("图片可用尺寸不足，已保留预览")
    image = image.copy(region)
    if max(region.width(), region.height()) > edge:
        image = image.scaled(edge, edge, Qt.KeepAspectRatio, Qt.SmoothTransformation)
    return image, region.getRect()


class Inspector(QObject):
    ready = Signal(str, int, str, "QVariantList", str)
    _returned = Signal(object)

    def __init__(self, model, parent):
        super().__init__(parent)
        self.model = model
        self._engine = get_engine()
        self._lock = threading.Lock()
        self._images = OrderedDict()
        self._serial = 0
        self._requests = {}
        self._returned.connect(self._accept, Qt.QueuedConnection)
        self._channel = f"inspect-{id(self)}-"
        if hasattr(model, "modelReset"):
            model.modelReset.connect(self.reset)

    def reset(self):
        for token in list(self._requests):
            self.release(token)
        with self._lock:
            self._images.clear()

    def image(self, token):
        with self._lock:
            return self._images.get(token, QImage())

    @Slot(str)
    def release(self, token):
        self._requests.pop(token, None)
        self._engine.bump_generation(self._channel + token)
        with self._lock:
            for key in list(self._images):
                if key.startswith(token + "/"):
                    del self._images[key]

    @Slot(str, int, int, int, int, int, int)
    def request(self, token, mid, x, y, w, h, edge):
        row = self.model.indexOfMediaId(mid)
        if row < 0:
            return
        data = self.model.get(row)
        self._serial += 1
        serial = self._serial
        self._requests[token] = serial
        channel = self._channel + token
        self._engine.bump_generation(channel)
        rect = (x, y, w, h) if w > 0 and h > 0 else ()
        def send(result, error=""):
            self._returned.emit((token, mid, serial, result, error))
        self._engine.submit(
            read_region, data["path"], data["kind"], rect, min(8192, max(64, edge)),
            channel=channel, lane=Priority.CURRENT, name="pixel-region",
            on_done=send, on_error=lambda exc: send(None, str(exc)))

    @Slot(object)
    def _accept(self, payload):
        token, mid, serial, result, error = payload
        if self._requests.get(token) != serial:
            return
        image, rect = result or (None, ())
        if image is None or image.isNull():
            self.ready.emit(token, mid, "", [], error or "无法解码这张照片")
            return
        key = f"{token}/{serial}"
        with self._lock:
            self._images[key] = image
            # 每个检查窗只保留最近两帧，避免装入异步纹理前被释放。
            keys = [k for k in self._images if k.startswith(token + "/")]
            for old in keys[:-2]:
                del self._images[old]
            while len(self._images) > 1 and sum(i.sizeInBytes() for i in self._images.values()) > 128 << 20:
                self._images.popitem(last=False)
        self.ready.emit(token, mid, "image://viewer/inspect/" + key, list(rect), "")
