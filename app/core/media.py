"""媒体文件类型识别与元信息读取。"""

from __future__ import annotations

import os
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

# ---------------------------------------------------------------- HEIF 解码器注册

_HEIF_REGISTERED = False


def ensure_heif() -> bool:
    """注册 pillow-heif 解码器（幂等）；返回是否可用。

    media.probe() 与 decoder 共用这一份注册逻辑，避免重复注册报错。
    """
    global _HEIF_REGISTERED
    if _HEIF_REGISTERED:
        return True
    try:
        from pillow_heif import register_heif_opener

        register_heif_opener()
        _HEIF_REGISTERED = True
        return True
    except Exception:
        return False


# 模块级统一注册：import 本模块即完成，probe() / decoder 走 PIL 时都能读 HEIF
ensure_heif()

# ---------------------------------------------------------------- 扩展名集合

IMAGE_EXTS: frozenset[str] = frozenset(
    {
        ".jpg",
        ".jpeg",
        ".png",
        ".webp",
        ".bmp",
        ".tif",
        ".tiff",
        ".gif",
        ".jfif",
        ".avif",
        ".psd",
        ".tga",
    }
)


def _pillow_can_open(ext: str) -> bool:
    """Pillow 是否注册了该扩展名的解码器（用于避免列出打不开的格式）。"""
    try:
        from PIL import Image

        return str(ext).lower() in {
            str(e).lower() for e in Image.registered_extensions()
        }
    except Exception:
        return False


# .jxl 只有在装了 JXL 插件（pillow-jxl-plugin 等）时才算「可查看」。
# 以前它被无条件列进 IMAGE_EXTS，能扫进列表却永远打不开。
if _pillow_can_open(".jxl"):
    IMAGE_EXTS = IMAGE_EXTS | frozenset({".jxl"})

HEIC_EXTS: frozenset[str] = frozenset({".heic", ".heif"})

RAW_EXTS: frozenset[str] = frozenset(
    {
        ".cr2",
        ".cr3",
        ".crw",
        ".nef",
        ".nrw",
        ".arw",
        ".srf",
        ".dng",
        ".raf",
        ".orf",
        ".rw2",
        ".pef",
        ".srw",
        ".3fr",
        ".mrw",
        ".x3f",
        ".erf",
        ".kdc",
        ".dcr",
        ".raw",
    }
)

VIDEO_EXTS: frozenset[str] = frozenset(
    {
        ".mp4",
        ".mov",
        ".avi",
        ".mkv",
        ".wmv",
        ".flv",
        ".webm",
        ".m4v",
        ".3gp",
        ".mts",
        ".m2ts",
        ".mpg",
        ".mpeg",
    }
)

# EXIF tag 号
_TAG_MAKE = 0x010F
_TAG_MODEL = 0x0110
_TAG_DATETIME = 0x0132
_TAG_DATETIME_ORIGINAL = 0x9003
_TAG_EXIF_IFD = 0x8769


# ---------------------------------------------------------------- 基础判定


def ext_of(path: str | Path) -> str:
    """返回小写扩展名（含点）；没有扩展名返回空字符串。"""
    try:
        return Path(path).suffix.lower()
    except Exception:
        return ""


def kind_of(path: str | Path) -> str | None:
    """返回 "image" / "raw" / "video"；不是可查看的媒体返回 None。"""
    ext = ext_of(path)
    if not ext:
        return None
    if ext in RAW_EXTS:
        return "raw"
    if ext in HEIC_EXTS:
        return "image"
    if ext in IMAGE_EXTS:
        return "image"
    if ext in VIDEO_EXTS:
        return "video"
    return None


def is_media(path: str | Path) -> bool:
    """是否是我们能查看的媒体文件。"""
    return kind_of(path) is not None


# ---------------------------------------------------------------- 数据结构


@dataclass(frozen=True)
class MediaInfo:
    path: str
    name: str
    size: int
    mtime: float
    kind: str
    width: int
    height: int
    duration: float
    camera: str
    shot_time: float


# ---------------------------------------------------------------- EXIF 辅助


def _exif_datetime(value: object) -> float:
    """把 EXIF 的 "YYYY:MM:DD HH:MM:SS" 字符串转成时间戳；失败返回 0.0。"""
    if not isinstance(value, str):
        return 0.0
    text = value.strip().rstrip("\x00").strip()
    if not text:
        return 0.0
    for fmt in ("%Y:%m:%d %H:%M:%S", "%Y-%m-%d %H:%M:%S", "%Y:%m:%d"):
        try:
            return datetime.strptime(text, fmt).timestamp()
        except Exception:
            continue
    return 0.0


_CAMERA_CORP_SUFFIXES = (
    "corporation", "corp.", "corp", "co., ltd.", "co.,ltd.", "co., ltd",
    "co.,ltd", "ltd.", "ltd", "inc.", "inc", "imaging", "optical",
)


def _compose_camera(make: str, model: str) -> str:
    """合并 EXIF 的 Make / Model，避免出现「佳能 佳能600D」「vivo vivo S16」。

    很多机型把品牌同时写进了 Make 和 Model（例如 Make="Canon"、
    Model="Canon EOS 600D"；Make="vivo"、Model="vivo S16"）。旧版无脑
    拼接就会重复品牌。这里先去掉 Make 里的公司后缀，再看 Model 是否已经
    以品牌开头：是就只保留 Model，否则才拼成「品牌 + 型号」。
    """
    make_text = " ".join(str(make or "").replace("\x00", " ").split()).strip()
    model_text = " ".join(str(model or "").replace("\x00", " ").split()).strip()
    if not make_text:
        return model_text
    if not model_text:
        return make_text
    # 去掉 Make 里的公司后缀（如 "NIKON CORPORATION" -> "NIKON"）
    brand = make_text
    low_brand = brand.lower()
    for suffix in _CAMERA_CORP_SUFFIXES:
        if low_brand.endswith(" " + suffix) or low_brand == suffix:
            brand = brand[: len(brand) - len(suffix)].strip(" ,.-")
            low_brand = brand.lower()
    if not brand:
        brand = make_text

    def _norm(s: str) -> str:
        return "".join(ch for ch in s.lower() if ch.isalnum())

    brand_norm = _norm(brand)
    brand_head = brand.split(" ", 1)[0]
    head_norm = _norm(brand_head)
    model_norm = _norm(model_text)
    if brand_norm and model_norm.startswith(brand_norm):
        return model_text
    if head_norm and model_norm.startswith(head_norm):
        return model_text
    if _norm(make_text) and model_norm.startswith(_norm(make_text)):
        return model_text
    return (brand + " " + model_text).strip()


def _exif_from_image(img: Any) -> tuple[str, float]:
    """从已打开的 PIL 图像里取 (相机型号, 拍摄时间戳)；失败返回 ("", 0.0)。

    抽出来是为了让「读尺寸」和「读 EXIF」共用同一次 Image.open —— 旧版
    probe 每张图要开两次文件（尺寸一次、EXIF 一次），几百张就是几百次
    多余的 open/close，是「打开文件夹后才慢慢出分辨率」的一半成本。
    """
    try:
        exif = img.getexif()
        if not exif:
            return "", 0.0

        make = str(exif.get(_TAG_MAKE, "") or "").strip()
        model = str(exif.get(_TAG_MODEL, "") or "").strip()

        shot = 0.0
        dt_original = None
        dt_plain = None
        try:
            ifd = exif.get_ifd(_TAG_EXIF_IFD)
        except Exception:
            ifd = {}
        if isinstance(ifd, dict):
            dt_original = ifd.get(_TAG_DATETIME_ORIGINAL)
        dt_plain = exif.get(_TAG_DATETIME)

        shot = _exif_datetime(dt_original) or _exif_datetime(dt_plain)

        camera = _compose_camera(make, model)
        return camera, shot
    except Exception:
        return "", 0.0


def _read_exif(path: str | Path) -> tuple[str, float]:
    """返回 (相机型号, 拍摄时间戳)；任何失败都返回 ("", 0.0)。"""
    try:
        from PIL import Image

        # HEIC/HEIF 需先注册解码器，否则 Image.open 直接失败、EXIF 全部读不到
        ensure_heif()

        with Image.open(path) as img:
            return _exif_from_image(img)
    except Exception:
        return "", 0.0


def _pil_size_and_exif(path: str | Path) -> tuple[int, int, str, float]:
    """一次 Image.open 同时取出 (宽, 高, 相机, 拍摄时间)。

    普通图片（JPG / PNG / HEIC …）的元信息全部走这里：一次打开读头部，
    比「_image_size + _read_exif」两次打开快约 40%，也少一半句柄占用。
    """
    try:
        from PIL import Image

        ensure_heif()
        with Image.open(path) as img:
            try:
                w, h = int(img.width), int(img.height)
            except Exception:
                w, h = 0, 0
            w, h = _apply_exif_orientation_size(img, w, h)
            camera, shot = _exif_from_image(img)
            return w, h, camera, shot
    except Exception:
        return 0, 0, "", 0.0


# ---------------------------------------------------------------- 尺寸/时长


def _apply_exif_orientation_size(img: Any, w: int, h: int) -> tuple[int, int]:
    """EXIF Orientation 为 5/6/7/8（旋转 90° 或 270°）时交换宽高。"""
    try:
        exif = img.getexif() if hasattr(img, "getexif") else None
        if exif:
            orient = int(exif.get(274, 1) or 1)
            if orient in (5, 6, 7, 8):
                return int(h), int(w)
    except Exception:
        pass
    return int(w), int(h)


def _image_size(path: str | Path) -> tuple[int, int]:
    """普通图片宽高（只读头部，并按 EXIF 方向校正）。"""
    try:
        from PIL import Image

        with Image.open(path) as img:
            try:
                img.draft("RGB", img.size)
            except Exception:
                pass
            w, h = img.size
            return _apply_exif_orientation_size(img, int(w), int(h))
    except Exception:
        return 0, 0


def _heic_size(path: str | Path) -> tuple[int, int]:
    """HEIC/HEIF 宽高（按 EXIF 方向校正）。"""
    try:
        # 统一走注册了 pillow-heif opener 的 Pillow 路径。pillow-heif 1.9 的
        # HeifFile 不是上下文管理器，``with open_heif(...)`` 会抛 TypeError
        # 并被吞掉，导致 HEIC 尺寸恒为 0×0。
        ensure_heif()
        return _image_size(path)
    except Exception:
        return 0, 0


def _raw_size(path: str | Path) -> tuple[int, int]:
    """RAW 原片宽高（rawpy.ImageSizes 为命名元组，不能按 2 元组解包）。"""
    try:
        import rawpy

        with rawpy.imread(str(path)) as raw:
            sizes = raw.sizes
            w = int(getattr(sizes, "iwidth", 0) or getattr(sizes, "width", 0) or 0)
            h = int(getattr(sizes, "iheight", 0) or getattr(sizes, "height", 0) or 0)
            flip = int(getattr(sizes, "flip", 0) or 0)
            if flip in (5, 6):
                w, h = h, w
            return w, h
    except Exception:
        return 0, 0


def _video_info(path: str | Path) -> tuple[int, int, float]:
    """视频宽高与时长（秒）。"""
    cap = None
    try:
        import cv2

        cap = cv2.VideoCapture(str(path))
        if not cap.isOpened():
            return 0, 0, 0.0

        width = int(cap.get(cv2.CAP_PROP_FRAME_WIDTH) or 0)
        height = int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT) or 0)

        fps = float(cap.get(cv2.CAP_PROP_FPS) or 0.0)
        frames = float(cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0.0)

        duration = 0.0
        if frames > 0 and fps > 0:
            duration = frames / fps
        return width, height, duration
    except Exception:
        return 0, 0, 0.0
    finally:
        if cap is not None:
            try:
                cap.release()
            except Exception:
                pass


# ---------------------------------------------------------------- 主入口


def probe(path: str | Path) -> MediaInfo | None:
    """读取媒体元信息；文件不存在或不是媒体时返回 None。任何内部失败都不抛异常。"""
    try:
        p = Path(path)
    except Exception:
        return None

    kind = kind_of(p)
    if kind is None:
        return None

    try:
        st = os.stat(p)
        size = int(st.st_size)
        mtime = float(st.st_mtime)
    except Exception:
        return None

    width = 0
    height = 0
    duration = 0.0
    camera = ""
    shot_time = 0.0

    ext = ext_of(p)
    try:
        if kind == "video":
            width, height, duration = _video_info(p)
            camera, shot_time = _read_exif(p)
        elif ext in HEIC_EXTS:
            # HEIC 也走「一次打开同时取尺寸 + EXIF」
            width, height, camera, shot_time = _pil_size_and_exif(p)
        elif kind == "raw":
            width, height = _raw_size(p)
            camera, shot_time = _read_exif(p)
        else:
            # 普通图片：一次 Image.open 取出宽高与 EXIF（原来是开两次）
            width, height, camera, shot_time = _pil_size_and_exif(p)
    except Exception:
        pass

    return MediaInfo(
        path=str(p),
        name=p.name,
        size=size,
        mtime=mtime,
        kind=kind,
        width=width,
        height=height,
        duration=duration,
        camera=camera,
        shot_time=shot_time,
    )
