from __future__ import annotations

import os
from pathlib import Path

#: RAW 显影参数版本。改了 _decode_raw 里 postprocess 的参数后递增它，
#: 让磁盘 / 内存缓存的旧显影结果失效，避免「参数改了但缓存还是旧画质」。
RAW_DECODE_VARIANT = "v2"

from PySide6.QtCore import QBuffer, QByteArray, QIODevice, QSize, Qt
from PySide6.QtGui import QImage, QImageReader

try:  # app.core.media 由同项目其他模块提供
    from app.core.media import HEIC_EXTS, RAW_EXTS, VIDEO_EXTS, ensure_heif, kind_of
except Exception:  # pragma: no cover - 兜底，便于单独测试
    HEIC_EXTS = {".heic", ".heif", ".hif"}
    RAW_EXTS = {
        ".raf", ".cr2", ".cr3", ".nef", ".nrw", ".arw", ".srf", ".sr2",
        ".orf", ".rw2", ".pef", ".dng", ".raw", ".3fr", ".erf", ".mrw",
        ".kdc", ".dcr", ".mos", ".iiq", ".x3f",
    }
    VIDEO_EXTS = {".mp4", ".mov", ".avi", ".mkv", ".m4v", ".webm", ".wmv", ".mjpg", ".mpeg", ".mpg"}

    def ensure_heif() -> bool:  # type: ignore[misc]
        try:
            from pillow_heif import register_heif_opener

            register_heif_opener()
            return True
        except Exception:
            return False

    def kind_of(path):  # type: ignore[misc]
        ext = Path(path).suffix.lower()
        if ext in RAW_EXTS:
            return "raw"
        if ext in HEIC_EXTS:
            return "image"
        if ext in VIDEO_EXTS:
            return "video"
        return "image"


#: 预计算小写后缀集合：避免每次解码都重新构造集合推导式（列表页/查看器高频调用）
_HEIC_LOWER = frozenset(str(e).lower() for e in HEIC_EXTS)
_RAW_LOWER = frozenset(str(e).lower() for e in RAW_EXTS)

#: 大尺寸照片（>1 亿像素 RGB32 约 400MB）可能超过 Qt 默认 256MB 的读图分配上限；
#: 调高上限，避免高像素照片在查看器里直接解码失败留白。
try:
    QImageReader.setAllocationLimit(1024)
except Exception:  # pragma: no cover - 旧版本 Qt 无此接口时忽略
    pass


def _is_heic(path: str | Path) -> bool:
    try:
        return Path(path).suffix.lower() in _HEIC_LOWER
    except Exception:
        return False


def _is_raw(path: str | Path) -> bool:
    try:
        return Path(path).suffix.lower() in _RAW_LOWER
    except Exception:
        return False


def missing_decoder_hint(path: str | Path) -> str:
    """解码失败时返回缺失依赖的可操作提示；无法判断时返回空串。"""
    try:
        p = Path(path)
    except Exception:
        return ""
    if _is_heic(p):
        if not ensure_heif():
            return "HEIC/HEIF 无法打开：缺少 pillow-heif，请运行 pip install pillow-heif"
    elif _is_raw(p):
        try:
            import rawpy  # noqa: F401
        except Exception:
            return "RAW 无法打开：缺少 rawpy，请运行 pip install rawpy"
    return ""


def fit_edge(width: int, height: int, max_edge: int | None) -> tuple[int, int]:
    """按比例把 (w, h) 缩到最长边不超过 max_edge，返回缩放后的 (w, h)。"""
    try:
        w = int(width)
        h = int(height)
    except Exception:
        return (0, 0)
    if w <= 0 or h <= 0:
        return (0, 0)
    if max_edge is None:
        return (w, h)
    try:
        max_edge = int(max_edge)
    except Exception:
        return (w, h)
    if max_edge <= 0:
        return (w, h)
    longest = max(w, h)
    if longest <= max_edge:
        return (w, h)
    if w >= h:
        nw = max_edge
        nh = max(1, int(round(h * max_edge / w)))
    else:
        nh = max_edge
        nw = max(1, int(round(w * max_edge / h)))
    if nw > max_edge:
        nw = max_edge
    if nh > max_edge:
        nh = max_edge
    return (max(1, nw), max(1, nh))


def _scale_image(img: QImage, max_edge: int | None) -> QImage:
    """把 QImage 等比缩到最长边 <= max_edge。"""
    if img is None or img.isNull():
        return img
    if max_edge is None:
        return img
    try:
        max_edge = int(max_edge)
    except Exception:
        return img
    if max_edge <= 0:
        return img
    w, h = img.width(), img.height()
    if w <= 0 or h <= 0:
        return img
    longest = max(w, h)
    if longest <= max_edge:
        return img

    tw, th = fit_edge(w, h, max_edge)
    # 缩放比很大时：先 Fast 缩到 2 倍目标，再 Smooth 缩到目标，避免一次超慢平滑缩放
    if longest >= 2 * max_edge:
        iw, ih = fit_edge(w, h, max_edge * 2)
        img = img.scaled(iw, ih, Qt.KeepAspectRatio, Qt.FastTransformation)
    scaled = img.scaled(tw, th, Qt.KeepAspectRatio, Qt.SmoothTransformation)
    if max(scaled.width(), scaled.height()) > max_edge:
        scaled = scaled.scaled(
            fit_edge(scaled.width(), scaled.height(), max_edge)[0],
            fit_edge(scaled.width(), scaled.height(), max_edge)[1],
            Qt.KeepAspectRatio,
            Qt.SmoothTransformation,
        )
    return scaled


def _pillow_to_qimage(pil_img) -> QImage:
    from PySide6.QtGui import QImage as _QImage

    if pil_img.mode != "RGB":
        pil_img = pil_img.convert("RGB")
    data = pil_img.tobytes("raw", "RGB")
    img = _QImage(data, pil_img.width, pil_img.height, 3 * pil_img.width, _QImage.Format_RGB888)
    return img.copy()


def _apply_exif_orientation(arr, orient: int):
    """按 EXIF Orientation 1..8 旋转 / 镜像 numpy 图像数组。

    等价于 PIL.ImageOps.exif_transpose。rawpy 输出的数组是 (H, W) 或 (H, W, C)：
    第 0 轴是图像的上方、第 1 轴是图像的左侧，因此旋转 / 翻转都作用在前两轴。
    np.rot90 默认逆时针，故顺时针 90 用 k=-1。
    """
    import numpy as np

    try:
        orient = int(orient)
    except Exception:
        orient = 1
    if orient == 2:  # 左右镜像
        return np.flip(arr, axis=1)
    if orient == 3:  # 旋转 180
        return np.rot90(arr, k=2)
    if orient == 4:  # 上下镜像
        return np.flip(arr, axis=0)
    if orient == 5:  # 转置（沿主对角线镜像）
        return np.swapaxes(arr, 0, 1)
    if orient == 6:  # 顺时针 90
        return np.rot90(arr, k=-1)
    if orient == 7:  # 横向镜像（沿副对角线 / transverse）
        return np.swapaxes(np.rot90(arr, k=2), 0, 1)
    if orient == 8:  # 逆时针 90
        return np.rot90(arr, k=1)
    return arr  # 1 或其它值：无变换


def _try_raw_embedded_thumb(
    raw,
    max_edge: int,
    apply_exif_rotation: bool,
) -> QImage | None:
    """缩略图场景优先提取 RAW 内嵌 JPEG/位图预览，速度较完整解拜耳快 100 倍以上。"""
    import rawpy

    try:
        thumb = raw.extract_thumb()
    except Exception:
        return None
    fmt = getattr(thumb, "format", None)
    data = getattr(thumb, "data", None)
    if data is None:
        return None

    min_acceptable = max(64, max_edge // 2)
    if fmt == getattr(rawpy.ThumbFormat, "JPEG", None):
        try:
            ba = QByteArray(data)
            buf = QBuffer(ba)
            if not buf.open(QIODevice.ReadOnly):
                return None
            reader = QImageReader(buf)
            if apply_exif_rotation:
                reader.setAutoTransform(True)
            orig = reader.size()
            if orig.isValid() and max(orig.width(), orig.height()) > max_edge > 0:
                tw, th = fit_edge(orig.width(), orig.height(), max_edge)
                if tw > 0 and th > 0:
                    reader.setScaledSize(QSize(tw, th))
            img = reader.read()
            if img is not None and not img.isNull() and max(img.width(), img.height()) >= min_acceptable:
                return img
        except Exception:
            return None
    elif fmt == getattr(rawpy.ThumbFormat, "BITMAP", None):
        try:
            import numpy as np

            arr = np.asarray(data)
            if arr.ndim == 3 and arr.shape[2] == 3 and max(arr.shape[0], arr.shape[1]) >= min_acceptable:
                arr = np.ascontiguousarray(arr)
                h, w = arr.shape[0], arr.shape[1]
                return QImage(arr.data, w, h, 3 * w, QImage.Format_RGB888).copy()
        except Exception:
            return None
    return None


def decode_raw_embedded(path: str | Path, max_edge: int | None = None,
                        apply_exif_rotation: bool = True) -> QImage | None:
    """只抽 RAW 内嵌预览图（毫秒级），不做完整拜耳显影。

    给查看器当「低清打底」用：先让画面立刻出来，高清显影随后覆盖。
    内嵌预览小于目标边长一半时返回 None（宁缺毋滥，避免糊图冒充高清）。
    失败返回 None，绝不抛异常。
    """
    try:
        import rawpy

        edge = int(max_edge) if max_edge is not None and int(max_edge) > 0 else 1600
        with rawpy.imread(str(path)) as raw:
            return _try_raw_embedded_thumb(raw, edge, apply_exif_rotation)
    except Exception:
        return None


def _decode_raw(
    path: str | Path,
    max_edge: int | None,
    apply_exif_rotation: bool = True,
) -> QImage | None:
    import numpy as np
    import rawpy

    with rawpy.imread(str(path)) as raw:
        # 缩略图小尺寸优先走内嵌预览快路径，大幅加速相册墙加载 RAW 目录
        if max_edge is not None and int(max_edge) <= 640:
            fast_thumb = _try_raw_embedded_thumb(raw, int(max_edge), apply_exif_rotation)
            if fast_thumb is not None:
                return fast_thumb

        sizes = raw.sizes
        longest = max(int(sizes.width), int(sizes.height))
        raw_flip = int(getattr(sizes, "flip", 0) or 0)
        half = False
        if max_edge is not None:
            try:
                half = int(max_edge) < longest // 2
            except Exception:
                half = False
        # 显影参数（相对旧版改进：去马赛克 / gamma / 高光阈值 / 轻度彩色中值
        # 降噪）。字段名以本机 rawpy 0.28 的 Params 实测为准：只接受
        # demosaic_algorithm / gamma / median_filter_passes，不接受
        # use_camera_matrix / noise_threshold（传了会直接 TypeError）。
        post_kwargs: dict[str, object] = {
            "use_camera_wb": True,
            "half_size": half,
            "output_bps": 8,
            "no_auto_bright": False,
            # 0.01（默认）会把稍亮的照片压得很暗；0.1 只在明显过曝时压高光。
            "auto_bright_thr": 0.1,
            "output_color": getattr(rawpy.ColorSpace, "sRGB", None),
            # sRGB gamma（等价于默认 0.45/4.5 曲线），避免线性输出发灰。
            "gamma": (2.222, 4.5),
            # AHD 去马赛克：细节与伪色的平衡较好。
            "demosaic_algorithm": getattr(rawpy.DemosaicAlgorithm, "AHD", None),
            # 一轮彩色中值滤波：压掉高 ISO 彩色噪点，细节损失很小；
            # 不做小波强降噪，避免涂抹感。
            "median_filter_passes": 1,
        }
        # 过滤掉当前 rawpy 版本不支持（属性不存在）的参数。
        post_kwargs = {k: v for k, v in post_kwargs.items() if v is not None}
        # LibRaw 默认 user_flip=None 会按 raw.sizes.flip 自动转正；
        # 关闭旋转时显式传 user_flip=0，避免误旋。
        if not apply_exif_rotation:
            post_kwargs["user_flip"] = 0
        rgb = raw.postprocess(**post_kwargs)
    arr = np.asarray(rgb)
    # 仅在 LibRaw 未识别到 RAW 方向（raw_flip == 0）时再回退读取 EXIF，
    # 避免对已转正的竖拍 RAW（DNG/NEF/ARW/CR2）二次旋转成倒置或横置。
    if apply_exif_rotation and raw_flip == 0:
        arr = _apply_exif_orientation(arr, _exif_orientation(path))
    arr = np.ascontiguousarray(arr)  # 旋转 / 翻转会生成非连续视图，QImage 需要连续内存
    h, w = arr.shape[0], arr.shape[1]
    img = QImage(arr.data, w, h, 3 * w, QImage.Format_RGB888).copy()
    return img


def _decode_with_pillow(
    path: str | Path,
    apply_exif_rotation: bool,
    max_edge: int | None = None,
) -> QImage | None:
    from PIL import Image, ImageOps

    with Image.open(str(path)) as im:
        if max_edge is not None and int(max_edge) > 0:
            try:
                im.draft("RGB", (int(max_edge), int(max_edge)))
            except Exception:
                pass
        im.load()
        if apply_exif_rotation:
            im = ImageOps.exif_transpose(im)
        else:
            im = im.copy()
        if max_edge is not None and int(max_edge) > 0:
            edge = int(max_edge)
            if max(im.width, im.height) > edge:
                resample = getattr(getattr(Image, "Resampling", Image), "LANCZOS", Image.LANCZOS)
                im.thumbnail((edge, edge), resample)
        return _pillow_to_qimage(im)


def _decode_with_qt(
    path: str | Path,
    apply_exif_rotation: bool,
    max_edge: int | None = None,
) -> QImage | None:
    reader = QImageReader(str(path))
    if apply_exif_rotation:
        reader.setAutoTransform(True)
    reader.setDecideFormatFromContent(True)
    # 利用 libjpeg-turbo DCT 边解码边降采样，大幅降低大图解码耗时与峰值内存
    if max_edge is not None and int(max_edge) > 0:
        try:
            orig = reader.size()
            if orig.isValid() and max(orig.width(), orig.height()) > int(max_edge):
                tw, th = fit_edge(orig.width(), orig.height(), int(max_edge))
                if tw > 0 and th > 0:
                    reader.setScaledSize(QSize(tw, th))
        except Exception:
            pass
    img = reader.read()
    if img is not None and img.isNull():
        return None
    return img


def _raw_embedded_fallback(
    path: str | Path,
    max_edge: int | None,
    apply_exif_rotation: bool = True,
) -> QImage | None:
    """从 RAW 里直接抽内嵌 JPEG 预览（不跑完整显影），作为大图解码失败的后备。

    这里刻意不复用 ``_try_raw_embedded_thumb``：那个函数会按 ``min_acceptable``
    要求预览接近目标尺寸，而内嵌预览通常只有 1600~2000 px；作为兜底只要拿得到
    图就用，糊一点也比白屏好。
    """
    try:
        import rawpy

        with rawpy.imread(str(path)) as raw:
            thumb = raw.extract_thumb()
            fmt = getattr(thumb, "format", None)
            data = getattr(thumb, "data", None)
            if data is None:
                return None
            img: QImage | None = None
            if fmt == getattr(rawpy.ThumbFormat, "JPEG", None):
                ba = QByteArray(data)
                buf = QBuffer(ba)
                if not buf.open(QIODevice.ReadOnly):
                    return None
                reader = QImageReader(buf)
                reader.setAutoTransform(bool(apply_exif_rotation))
                img = reader.read()
            elif fmt == getattr(rawpy.ThumbFormat, "BITMAP", None):
                import numpy as np

                arr = np.asarray(data)
                if arr.ndim == 3 and arr.shape[2] == 3:
                    arr = np.ascontiguousarray(arr)
                    img = QImage(arr.data, arr.shape[1], arr.shape[0],
                                 3 * arr.shape[1], QImage.Format_RGB888).copy()
            if img is None or img.isNull():
                return None
            if max_edge and int(max_edge) > 0:
                img = _scale_image(img, int(max_edge))
            return img
    except Exception:
        return None


def decode_image(
    path: str | Path,
    max_edge: int | None = None,
    apply_exif_rotation: bool = True,
    kind_hint: str | None = None,
) -> QImage | None:
    """把任意支持的图片解码成 QImage。max_edge 限制最长边（像素），None 表示不限制。

    ``kind_hint`` 可传入调用方已知的媒体类型（image/raw/video），
    省掉重复的后缀解析；不传时自行判定。
    """
    try:
        p = Path(path)
        if not p.exists():
            return None

        kind = str(kind_hint or "") or kind_of(p)
        if kind == "video":
            return None

        img: QImage | None = None
        if kind == "raw" or _is_raw(p):
            try:
                img = _decode_raw(p, max_edge, apply_exif_rotation=apply_exif_rotation)
            except Exception:
                img = None
            if img is None or img.isNull():
                # 显影失败（半截文件 / 缺解码器 / 内存不足）不能留白屏：
                # 退回抽 RAW 内嵌 JPEG 预览，稍糊但总比打不开强。
                img = _raw_embedded_fallback(p, max_edge, apply_exif_rotation)
        elif _is_heic(p) or (kind == "image" and p.suffix.lower() in _HEIC_LOWER):
            if ensure_heif():
                try:
                    img = _decode_with_pillow(p, apply_exif_rotation, max_edge)
                except Exception:
                    img = None
            if img is None:
                try:
                    img = _decode_with_qt(p, apply_exif_rotation, max_edge)
                except Exception:
                    img = None
        else:
            try:
                img = _decode_with_qt(p, apply_exif_rotation, max_edge)
            except Exception:
                img = None
            if img is None:
                try:
                    img = _decode_with_pillow(p, apply_exif_rotation, max_edge)
                except Exception:
                    img = None

        if img is None or img.isNull():
            return None
        if max_edge is not None:
            img = _scale_image(img, max_edge)
            if img is None or img.isNull():
                return None
        return img
    except Exception:
        return None


def decode_video_frame(
    path: str | Path,
    max_edge: int | None = None,
    t: float = 0.0,
) -> QImage | None:
    """取视频在 t 秒处的一帧（默认第一帧）。"""
    cap = None
    try:
        import cv2
        import numpy as np

        cap = cv2.VideoCapture(str(path))
        if not cap.isOpened():
            return None
        if t and t > 0:
            cap.set(cv2.CAP_PROP_POS_MSEC, float(t) * 1000.0)
        ok, frame = cap.read()
        if not ok or frame is None:
            return None
        rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
        rgb = np.ascontiguousarray(rgb)
        h, w = rgb.shape[0], rgb.shape[1]
        img = QImage(rgb.data, w, h, 3 * w, QImage.Format_RGB888).copy()
        if img.isNull():
            return None
        if max_edge is not None:
            img = _scale_image(img, max_edge)
            if img is None or img.isNull():
                return None
        return img
    except Exception:
        return None
    finally:
        try:
            if cap is not None:
                cap.release()
        except Exception:
            pass


#: 可能含多帧动画的格式（Qt 的 AnimatedImage 能在查看器里直接播放它们）
ANIMATED_EXTS = {".gif", ".webp", ".apng", ".png"}

#: 动图检测的小缓存：(realpath, mtime_ns, size) -> bool，避免切图时反复开文件
_ANIM_CACHE: dict[tuple[str, int, int], bool] = {}
_ANIM_CACHE_LIMIT = 256


def _probe_animated_fast(path: str, suffix: str) -> bool | None:
    """纯 Python 二进制头探测是否多帧动图；无法判断时返回 None 交回 Pillow。

    比 Pillow ``Image.open(...).n_frames`` 快一个数量级（后者在 GIF / WebP
    上会逐帧扫描整个文件），而且完全在调用线程内只读文件头，不创建图像对象。
    """
    try:
        if suffix in (".png", ".apng"):
            with open(path, "rb") as f:
                if f.read(8) != b"\x89PNG\r\n\x1a\n":
                    return None
                # acTL 必须出现在第一个 IDAT 之前；找到 acTL 即 APNG
                for _ in range(64):
                    head = f.read(8)
                    if len(head) < 8:
                        return False
                    length = int.from_bytes(head[:4], "big")
                    ctype = head[4:8]
                    if ctype == b"acTL":
                        data = f.read(min(length, 8))
                        if len(data) >= 4:
                            return int.from_bytes(data[:4], "big") > 1
                        return False
                    if ctype in (b"IDAT", b"IEND"):
                        return False
                    f.seek(length + 4, 1)  # 跳过数据 + CRC
            return None  # 元数据块过多，交给 Pillow 确认
        if suffix == ".webp":
            with open(path, "rb") as f:
                head = f.read(12)
                if len(head) < 12 or head[:4] != b"RIFF" or head[8:12] != b"WEBP":
                    return None
                for _ in range(128):
                    hdr = f.read(8)
                    if len(hdr) < 8:
                        return False
                    ctype = hdr[:4]
                    length = int.from_bytes(hdr[4:8], "little")
                    if ctype in (b"ANIM", b"ANMF"):
                        return True
                    f.seek(length + (length & 1), 1)
            return None
        if suffix == ".gif":
            with open(path, "rb") as f:
                head = f.read(13)
                if len(head) < 13 or head[:6] not in (b"GIF87a", b"GIF89a"):
                    return None
                packed = head[10]
                if packed & 0x80:
                    f.seek(3 * (1 << ((packed & 0x07) + 1)), 1)
                frames = 0
                while True:
                    byte = f.read(1)
                    if not byte:
                        return frames > 1
                    code = byte[0]
                    if code == 0x3B:  # trailer
                        return frames > 1
                    if code == 0x21:  # extension
                        if len(f.read(1)) < 1:
                            return frames > 1
                        while True:
                            sub = f.read(1)
                            if not sub:
                                return frames > 1
                            size = sub[0]
                            if size == 0:
                                break
                            f.seek(size, 1)
                    elif code == 0x2C:  # image descriptor
                        frames += 1
                        if frames > 1:
                            return True
                        desc = f.read(9)
                        if len(desc) < 9:
                            return False
                        lflags = desc[8]
                        if lflags & 0x80:
                            f.seek(3 * (1 << ((lflags & 0x07) + 1)), 1)
                        if len(f.read(1)) < 1:  # LZW minimum code size
                            return frames > 1
                        while True:
                            sub = f.read(1)
                            if not sub:
                                return frames > 1
                            size = sub[0]
                            if size == 0:
                                break
                            f.seek(size, 1)
                    else:
                        return None  # 结构异常：交回 Pillow 兜底
            return False
    except Exception:
        return None
    return None


def is_animated_image(path: str | Path) -> bool:
    """判断是不是多帧动图（GIF / 动态 WebP / APNG）。读不到就按静态图处理。"""
    try:
        p = Path(path)
        suffix = p.suffix.lower()
        if suffix not in ANIMATED_EXTS:
            return False
        stat = os.stat(str(p))
        key = (os.path.normcase(str(p)), int(stat.st_mtime_ns), int(stat.st_size))
        cached = _ANIM_CACHE.get(key)
        if cached is not None:
            return cached
        animated = _probe_animated_fast(str(p), suffix)
        if animated is None:
            try:
                from PIL import Image

                ensure_heif()
                with Image.open(str(p)) as im:
                    animated = int(getattr(im, "n_frames", 1) or 1) > 1
            except Exception:
                animated = False
        if len(_ANIM_CACHE) >= _ANIM_CACHE_LIMIT:
            _ANIM_CACHE.clear()
        _ANIM_CACHE[key] = animated
        return animated
    except Exception:
        return False


def _exif_orientation(path: str | Path) -> int:
    try:
        from PIL import Image

        ensure_heif()  # HEIC/HEIF 需先注册解码器，否则 Image.open 失败
        with Image.open(str(path)) as im:
            exif = im.getexif()
            if not exif:
                return 1
            return int(exif.get(0x0112, 1) or 1)
    except Exception:
        return 1


def image_size(path: str | Path) -> tuple[int, int]:
    """快速读取图片原始宽高 (w, h)，读不到返回 (0, 0)。不完整解码。"""
    try:
        p = Path(path)
        if not p.exists():
            return (0, 0)
        kind = kind_of(p)
        if kind == "video":
            return (0, 0)

        w = h = 0
        raw_flip = 0
        is_raw_file = kind == "raw" or _is_raw(p)
        if is_raw_file:
            try:
                import rawpy

                with rawpy.imread(str(p)) as raw:
                    w = int(raw.sizes.width)
                    h = int(raw.sizes.height)
                    raw_flip = int(getattr(raw.sizes, "flip", 0) or 0)
            except Exception:
                return (0, 0)
        else:
            try:
                reader = QImageReader(str(p))
                size = reader.size()
                if size.isValid() and size.width() > 0 and size.height() > 0:
                    w, h = int(size.width()), int(size.height())
            except Exception:
                w = h = 0
            if w <= 0 or h <= 0:
                try:
                    from PIL import Image

                    ensure_heif()
                    with Image.open(str(p)) as im:
                        w, h = int(im.width), int(im.height)
                except Exception:
                    return (0, 0)

        if w <= 0 or h <= 0:
            return (0, 0)
        if is_raw_file and raw_flip != 0:
            # LibRaw flip: 5 (90° CCW) / 6 (90° CW) 表示宽高对调
            if raw_flip in (5, 6):
                w, h = h, w
            return (w, h)
        # EXIF Orientation 5~8 表示宽高对调
        ori = _exif_orientation(p)
        if 5 <= ori <= 8:
            w, h = h, w
        return (w, h)
    except Exception:
        return (0, 0)
