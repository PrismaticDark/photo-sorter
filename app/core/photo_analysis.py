"""本地影像预分析：硬伤初筛 + 连拍聚类 + RAW/JPG 原子配对。

设计目标（在送云端 VLM 之前先做本地廉价判断，省 token、提速）：
* RAW 只抽内嵌预览图，绝不做全量解码。
* 直方图识别死黑 / 死白。
* 拉普拉斯局部清晰度：有人脸时只算人脸 / 眼部区域，避免大光圈虚化被误杀；
  无人脸时取中央主体区域。
* 人脸 / 闭眼：优先 MediaPipe FaceMesh（可选依赖，未安装则降级为 OpenCV Haar
  人脸检测，闭眼判断在降级模式下不启用）。
* dHash + 8×8 网格签名 + EXIF 拍摄时间做连拍聚类，每组按客观分只保留 Top K
  进 VLM。

所有函数失败都返回安全默认值，绝不抛异常影响审片主流程。
"""

from __future__ import annotations

import os
import threading as _threading
from pathlib import Path
from typing import Any

import numpy as np

from app.core.media import RAW_EXTS, ext_of

# ---------------------------------------------------------------- 可选依赖

try:
    import cv2

    _HAS_CV2 = True
except Exception:  # pragma: no cover
    cv2 = None  # type: ignore[assignment]
    _HAS_CV2 = False

try:
    import mediapipe as mp

    _mp_face = mp.solutions.face_mesh
    _HAS_MP = True
except Exception:  # pragma: no cover
    mp = None  # type: ignore[assignment]
    _mp_face = None
    _HAS_MP = False

#: MediaPipe 的 FaceMesh 内部带状态（图结构 + 缓存），**不是线程安全的**。
#: 本地审片现在是多线程并发跑，所有线程共用一个实例会随机崩 / 出脏结果，
#: 所以每个线程各建一个（线程本地），用完即随线程回收。
_MP_LOCAL = _threading.local()
#: 仅为兼容旧引用保留（真正的实例在线程本地）
_face_mesh = None


def _get_face_mesh():
    """取当前线程的 FaceMesh 实例（没有就建一个）；不可用时返回 None。"""
    if not _HAS_MP or _mp_face is None:
        return None
    mesh = getattr(_MP_LOCAL, "mesh", None)
    if mesh is None:
        try:
            mesh = _mp_face.FaceMesh(
                static_image_mode=True, max_num_faces=4, refine_landmarks=True,
                min_detection_confidence=0.5,
            )
        except Exception:
            return None
        _MP_LOCAL.mesh = mesh
    return mesh

_FACE_CASCADE = None
_EYE_CASCADE = None
if _HAS_CV2:
    try:
        _FACE_CASCADE = cv2.CascadeClassifier(
            cv2.data.haarcascades + "haarcascade_frontalface_default.xml")
        _EYE_CASCADE = cv2.CascadeClassifier(
            cv2.data.haarcascades + "haarcascade_eye.xml")
    except Exception:
        _FACE_CASCADE = _EYE_CASCADE = None


# ---------------------------------------------------------------- 预览抽取


def load_preview(path: str | Path, max_edge: int = 800) -> np.ndarray | None:
    """读取一张图的低清 RGB 预览（RAW 走内嵌预览，不做全量解码）。"""
    try:
        p = Path(path)
        if not p.exists():
            return None
        ext = ext_of(p)
        if ext in RAW_EXTS:
            arr = _raw_embedded_array(p, max_edge)
            if arr is not None:
                return arr
        return _pillow_preview(p, max_edge)
    except Exception:
        return None


def _raw_embedded_array(path: Path, max_edge: int) -> np.ndarray | None:
    """抽 RAW 内嵌 JPEG / 位图预览。"""
    try:
        import rawpy
        from PIL import Image, ImageOps

        with rawpy.imread(str(path)) as raw:
            thumb = raw.extract_thumb()
        fmt = getattr(thumb, "format", None)
        data = getattr(thumb, "data", None)
        if data is None:
            return None
        if fmt == getattr(rawpy.ThumbFormat, "JPEG", None):
            import io

            im = Image.open(io.BytesIO(data))
            # 竖拍原片的预览也带方向标记：不转正的话送审图是侧着的
            try:
                im = ImageOps.exif_transpose(im)
            except Exception:
                pass
            im = im.convert("RGB")
        elif fmt == getattr(rawpy.ThumbFormat, "BITMAP", None):
            arr = np.asarray(data)
            if arr.ndim != 3 or arr.shape[2] != 3:
                return None
            return np.ascontiguousarray(arr)
        else:
            return None
        return _resize_rgb(im, max_edge)
    except Exception:
        return None


def _pillow_preview(path: Path, max_edge: int) -> np.ndarray | None:
    from PIL import Image, ImageOps

    with Image.open(str(path)) as im:
        # 关键提速：draft 让 libjpeg 在解码阶段就按 1/4（或 1/8）DCT 缩放输出，
        # 不用先解出整张 1800 万像素再缩。实测 5184×3456 的 JPEG：
        # 全尺寸解码 + 转 RGB + LANCZOS ≈ 290ms，走 draft 后 ≈ 95ms（3 倍）。
        if max_edge > 0:
            try:
                side = int(max_edge * 1.6)
                im.draft("RGB", (side, side))
            except Exception:
                pass
        # 与查看器保持一致：按 EXIF 方向转正，避免竖拍图侧着送审
        try:
            im = ImageOps.exif_transpose(im)
        except Exception:
            pass
        return _resize_rgb(im, max_edge)


def _resize_rgb(im, max_edge: int) -> np.ndarray:
    from PIL import Image

    w, h = im.size
    longest = max(w, h)
    if max_edge > 0 and longest > max_edge:
        if w >= h:
            nw, nh = max_edge, max(1, int(round(h * max_edge / w)))
        else:
            nh, nw = max_edge, max(1, int(round(w * max_edge / h)))
        # 走 draft 之后源图只比目标大一点（比例 ≤ 2 左右），BILINEAR 在视觉上
        # 和 LANCZOS 没有区别，但快 3~4 倍；只有真的大幅缩小时才用 LANCZOS。
        ratio = longest / float(max_edge)
        resample = (Image.Resampling.BILINEAR if ratio <= 2.2
                    else Image.Resampling.LANCZOS)
        im = im.resize((nw, nh), resample)
    return np.asarray(im.convert("RGB"))


# ---------------------------------------------------------------- 直方图


def histogram_stats(arr: np.ndarray) -> dict[str, float]:
    """死黑 / 死白 / 中间调比例。"""
    try:
        gray = arr
        if arr.ndim == 3:
            if not _HAS_CV2:
                gray = arr.mean(axis=2)
            else:
                gray = cv2.cvtColor(arr, cv2.COLOR_RGB2GRAY)
        gray = np.asarray(gray)
        total = max(1, gray.size)
        black = float(np.count_nonzero(gray < 10)) / total
        white = float(np.count_nonzero(gray > 245)) / total
        mid = float(np.count_nonzero((gray >= 60) & (gray <= 200))) / total
        return {
            "black": black,
            "white": white,
            "mid": mid,
            "mean": float(gray.mean()),
            "std": float(gray.std()),
        }
    except Exception:
        return {"black": 0.0, "white": 0.0, "mid": 0.0, "mean": 0.0, "std": 0.0}


# ---------------------------------------------------------------- 人脸 / 闭眼


def face_analysis(arr: np.ndarray) -> tuple[list[tuple[int, int, int, int]], bool]:
    """一次推断同时得到 (人脸框列表, 是否闭眼)。

    旧版 detect_faces 和 detect_closed_eyes 各自完整跑一遍 MediaPipe
    FaceMesh（还是 refine_landmarks=True 的高精度档），一张图等于付两遍钱。
    合并成单次 process() 后，本地审片的这部分开销直接砍半。
    """
    faces: list[tuple[int, int, int, int]] = []
    closed = False
    mesh = _get_face_mesh()
    if mesh is not None:
        try:
            rgb = np.ascontiguousarray(arr)
            res = mesh.process(rgb)
            h, w = rgb.shape[0], rgb.shape[1]
            if res.multi_face_landmarks:
                closed_count = 0
                eyes_total = 0
                for landmarks in res.multi_face_landmarks:
                    pts = landmarks.landmark
                    xs = [lm.x for lm in pts]
                    ys = [lm.y for lm in pts]
                    x0, x1 = int(min(xs) * w), int(max(xs) * w)
                    y0, y1 = int(min(ys) * h), int(max(ys) * h)
                    faces.append((max(0, x0), max(0, y0),
                                  max(1, x1 - x0), max(1, y1 - y0)))

                    def _ear(h_left: int, h_right: int, v_top: int,
                             v_bottom: int) -> float:
                        # 眼睛纵横比：垂直开合 / 水平宽度。闭眼时显著变小。
                        ew = abs(pts[h_left].x - pts[h_right].x)
                        eh = abs(pts[v_top].y - pts[v_bottom].y)
                        return (eh / ew) if ew > 1e-6 else 1.0

                    left = _ear(33, 133, 158, 159)
                    right = _ear(263, 362, 386, 387)
                    eyes_total += 2
                    if left < 0.20:
                        closed_count += 1
                    if right < 0.20:
                        closed_count += 1
                # 双眼都闭合才算闭眼，避免单眼瞬目误判
                if eyes_total > 0:
                    closed = closed_count >= 2
                if faces:
                    return faces, closed
        except Exception:
            faces, closed = [], False
    if _HAS_CV2 and _FACE_CASCADE is not None:
        try:
            gray = cv2.cvtColor(arr, cv2.COLOR_RGB2GRAY)
            found = _FACE_CASCADE.detectMultiScale(gray, 1.1, 4)
            faces = [(int(x), int(y), int(w), int(h)) for (x, y, w, h) in found]
        except Exception:
            faces = []
    return faces, closed


def detect_faces(arr: np.ndarray) -> list[tuple[int, int, int, int]]:
    """返回人脸框 (x, y, w, h)。MediaPipe 优先，OpenCV Haar 降级。"""
    return face_analysis(arr)[0]


def detect_closed_eyes(arr: np.ndarray,
                       faces: list[tuple[int, int, int, int]]) -> bool:
    """是否检测到闭眼。仅 MediaPipe 可用时判断；降级模式返回 False（不误杀）。"""
    return face_analysis(arr)[1]


# ---------------------------------------------------------------- 清晰度


def local_sharpness(arr: np.ndarray,
                    faces: list[tuple[int, int, int, int]]) -> float:
    """局部拉普拉斯方差：有人脸只看人脸区域，无人脸看中心主体区域。"""
    if not _HAS_CV2:
        return 0.0
    try:
        gray = cv2.cvtColor(arr, cv2.COLOR_RGB2GRAY)
        lap = cv2.Laplacian(gray, cv2.CV_64F)
        if faces:
            vals: list[float] = []
            for (x, y, w, h) in faces:
                roi = lap[max(0, y):y + h, max(0, x):x + w]
                if roi.size:
                    vals.append(float(roi.var()))
            if vals:
                return float(np.mean(vals))
        h, w = gray.shape
        # 中心 60% 主体区域
        cy0, cy1 = int(h * 0.2), int(h * 0.8)
        cx0, cx1 = int(w * 0.2), int(w * 0.8)
        roi = lap[cy0:cy1, cx0:cx1]
        return float(roi.var()) if roi.size else 0.0
    except Exception:
        return 0.0


# ---------------------------------------------------------------- 曝光硬伤


def exposure_profile(arr: np.ndarray) -> dict[str, float]:
    """高光 / 纯白 / 暗部区域的占比，以及这些区域内部还剩多少细节。

    返回 {white, white_detail, clipped, clipped_detail, black, black_detail,
    rest, rest_detail}：

    * ``white``    灰度 ≥ 240 的占比（亮部）；
    * ``clipped``  灰度 ≥ 254 的占比（**真正被打爆**、信息已丢的像素）；
    * ``rest``     非亮部（灰度 < 240）的占比，即「画面里还剩多少不是白的」；
    * ``*_detail`` 该区域内 |Laplacian| 的**中位数**（不是均值：平均会被亮暗
      交界处那些高梯度像素拉高，把「一片纯白」误判成「有细节」）。

    为什么要 ``rest``：白底商品图 / 证件照 / 白墙人像的白色区域本来就该是
    一片纯白，只看白区细节会把它们全判成过曝。真正过曝的特征是「连非白
    区域都没剩多少、也没细节」，所以判红必须同时看 rest。

    实测正常照片 ``clipped`` 在 0~1.7%，而整体过曝 1.8 档时是 13.6%、
    过曝 2.2 档时 29.6%，区分度非常干脆。没有 OpenCV 时 detail 返回 -1。
    """
    out = {"white": 0.0, "white_detail": -1.0, "clipped": 0.0,
           "clipped_detail": -1.0, "black": 0.0, "black_detail": -1.0,
           "rest": 1.0, "rest_detail": -1.0, "center_white": 1.0}
    try:
        gray = arr if arr.ndim == 2 else (
            cv2.cvtColor(arr, cv2.COLOR_RGB2GRAY) if _HAS_CV2
            else arr.mean(axis=2))
        gray = np.asarray(gray)
        if gray.size == 0:
            return out
        total = float(gray.size)
        white_mask = gray >= 240
        clip_mask = gray >= 254
        black_mask = gray <= 12
        rest_mask = ~white_mask
        out["white"] = float(np.count_nonzero(white_mask)) / total
        out["clipped"] = float(np.count_nonzero(clip_mask)) / total
        out["black"] = float(np.count_nonzero(black_mask)) / total
        out["rest"] = float(np.count_nonzero(rest_mask)) / total
        # 中心区域的白占比：白底商品图 / 白墙人像的白色是「背景」，
        # 画面中心通常是主体（不白）；而过曝照片连中心也是一片死白。
        h, w = gray.shape[:2]
        if h >= 8 and w >= 8:
            cy0, cy1 = int(h * 0.25), max(int(h * 0.75), int(h * 0.25) + 1)
            cx0, cx1 = int(w * 0.25), max(int(w * 0.75), int(w * 0.25) + 1)
            center = white_mask[cy0:cy1, cx0:cx1]
            if center.size:
                out["center_white"] = float(np.count_nonzero(center)) / float(center.size)
        if _HAS_CV2:
            lap = np.abs(cv2.Laplacian(np.asarray(gray, dtype=np.uint8), cv2.CV_64F))
            if white_mask.any():
                out["white_detail"] = float(np.median(lap[white_mask]))
            if clip_mask.any():
                out["clipped_detail"] = float(np.median(lap[clip_mask]))
            if black_mask.any():
                out["black_detail"] = float(np.median(lap[black_mask]))
            if rest_mask.any():
                out["rest_detail"] = float(np.median(lap[rest_mask]))
        return out
    except Exception:
        return out


def objective_score(arr: np.ndarray, faces: list[tuple[int, int, int, int]],
                    closed_eyes: bool) -> dict[str, Any]:
    """本地客观分与硬伤判定。

    返回 {score, hard_defect, reasons, stats}。hard_defect 为 True 时
    直接判红，不再送 VLM。
    """
    stats = histogram_stats(arr)
    sharp = local_sharpness(arr, faces)
    expo = exposure_profile(arr)
    reasons: list[str] = []
    hard = False

    # 过曝 / 死黑：看「亮部（暗部）区域内部还有没有细节」，而不是整图清晰度。
    # 旧逻辑是 white > 60% 且整图 sharp < 40 才判死白，几乎永远不成立：
    # 一张明显过曝的照片，只要画面里有一条清晰的边（跑道线、人影），
    # 整图拉普拉斯方差就有几百上千，于是「明显过曝」被一路放行。
    white_ratio = max(stats["white"], expo["white"])
    clipped = expo["clipped"]
    white_detail = expo["white_detail"]
    clipped_detail = expo["clipped_detail"]
    rest = expo["rest"]
    rest_detail = expo["rest_detail"]
    center_white = expo["center_white"]
    # 「白是背景」而不是「画面被打爆」：白色几乎不在画面中心，中心还有主体。
    # 白底商品图 / 证件照 / 白墙人像都长这样，不能判红（否则一键清理会误删）。
    white_is_backdrop = center_white < 0.15 and rest >= 0.08
    rest_empty = rest_detail < 6.0 if rest_detail >= 0 else False
    rest_gone = rest < 0.12 or rest_empty

    if clipped_detail >= 0:
        # 主判据：真正被打爆（≥254）的像素占比 + 白区细节 + 白是不是背景
        if clipped >= 0.20 and clipped_detail < 8.0 and not white_is_backdrop:
            hard = True
            reasons.append("严重过曝（%.0f%% 的像素打满成纯白，亮部细节全丢）"
                           % (clipped * 100))
        elif clipped >= 0.08 and clipped_detail < 4.0 and not white_is_backdrop:
            hard = True
            reasons.append("明显过曝（纯白占 %.0f%%，高光被截断）"
                           % (clipped * 100))
        elif clipped >= 0.04:
            reasons.append("高光轻微截断（纯白占 %.0f%%），建议留意" % (clipped * 100))
        elif white_ratio >= 0.40 and white_detail < 1.5:
            # 大片发白但白区没纹理：白墙 / 白幕布 / 阴天雪景都可能长这样，
            # 只有「中心也一片白、几乎没别的细节」才是真的死白。
            if not white_is_backdrop and rest_gone:
                hard = True
                reasons.append("大片高光无细节（亮部占 %.0f%%，几乎没有纹理）"
                               % (white_ratio * 100))
            else:
                reasons.append("背景大片纯白（%.0f%%），主体正常，未判为过曝"
                               % (white_ratio * 100))
    elif white_ratio > 0.60 and sharp < 40.0:
        # 没有 OpenCV 测不了亮部细节：退回旧的保守规则
        hard = True
        reasons.append("严重死白（高光占比 %.0f%%）" % (white_ratio * 100))

    black_ratio = max(stats["black"], expo["black"])
    black_detail = expo["black_detail"]
    if black_detail >= 0:
        if black_ratio >= 0.55 and black_detail < 3.0:
            hard = True
            reasons.append("严重欠曝（暗部占 %.0f%%，阴影完全没有细节）"
                           % (black_ratio * 100))
    elif black_ratio > 0.60 and sharp < 40.0:
        hard = True
        reasons.append("严重死黑（暗部占比 %.0f%%）" % (black_ratio * 100))

    if stats["std"] < 5 and sharp < 40.0:
        hard = True
        reasons.append("画面几乎没有层次（对比度极低）")

    # 真正糊到没法看才判红；「无人脸」不能等同于「无主体」——
    # 以前无人脸 + 清晰度 < 25 就硬判失焦，雾景、极简构图、远景都会被误杀。
    if sharp < 8.0:
        hard = True
        reasons.append("整体严重失焦（清晰度 %.1f）" % sharp)
    elif not faces and sharp < 25.0:
        reasons.append("画面偏软（清晰度 %.1f，建议人工确认）" % sharp)

    if closed_eyes:
        reasons.append("检测到人物闭眼")

    score = 100.0
    score -= min(45.0, black_ratio * 45 + clipped * 90 + max(0.0, white_ratio - 0.2) * 20)
    score -= max(0.0, (60.0 - sharp) * 0.5)
    score -= 20.0 if closed_eyes else 0.0
    score = max(0.0, min(100.0, score))
    return {
        "score": round(score, 1),
        "hard_defect": hard,
        "reasons": reasons,
        "sharpness": round(sharp, 1),
        "stats": stats,
        "faces": len(faces),
    }


# ---------------------------------------------------------------- dHash / 聚类


def dhash(arr: np.ndarray) -> int:
    """64 位差值哈希（缩到 9x8 灰度）。"""
    if not _HAS_CV2:
        return 0
    try:
        gray = cv2.cvtColor(arr, cv2.COLOR_RGB2GRAY)
        small = cv2.resize(gray, (9, 8), interpolation=cv2.INTER_AREA)
        diff = small[:, 1:] > small[:, :-1]
        value = 0
        for bit in diff.flatten():
            value = (value << 1) | int(bit)
        return value
    except Exception:
        return 0


def _hash_distance(a: int, b: int) -> int:
    return bin(a ^ b).count("1")


def _pool_rgb(arr: np.ndarray, n: int) -> np.ndarray:
    """把 RGB 图缩到 n×n 的块均值网格（没有 OpenCV 时用 numpy 分块平均）。"""
    if arr.ndim == 2:
        arr = np.dstack([arr, arr, arr])
    if _HAS_CV2:
        return cv2.resize(arr, (n, n), interpolation=cv2.INTER_AREA).astype(np.float32)
    h, w = arr.shape[:2]
    ys = np.linspace(0, h, n + 1).astype(int)
    xs = np.linspace(0, w, n + 1).astype(int)
    out = np.zeros((n, n, 3), dtype=np.float32)
    for i in range(n):
        y0, y1 = ys[i], max(ys[i] + 1, ys[i + 1])
        for j in range(n):
            x0, x1 = xs[j], max(xs[j] + 1, xs[j + 1])
            block = arr[y0:y1, x0:x1].reshape(-1, arr.shape[2])
            out[i, j] = block.mean(axis=0)[:3]
    return out


def grid_signature(arr: np.ndarray, n: int = 8) -> list[float]:
    """n×n 彩色网格签名（零均值 + 单位长度），用于「同一场景」的余弦相似度。

    为什么不用 dHash 单打独斗：64 位 dHash 对手持抖动、主体移动极其敏感，
    同一场景连拍的两张测出来常常相差 30 位以上（实测 28~40 位），而阈值只有
    10 位，于是整段连拍被拆成一张张孤图。8×8 彩色网格保留了「上天空、中草地、
    下跑道」这种大幅面布局，对主体移动却不敏感，实测同场景相似度中位 0.62、
    不同场景中位 0.33，区分度足够。
    """
    try:
        if arr is None or arr.size == 0:
            return []
        small = _pool_rgb(np.asarray(arr), int(n))
        v = small.ravel().astype(np.float32)
        v = v - float(v.mean())
        nrm = float(np.linalg.norm(v))
        if nrm <= 1e-6:
            return []
        return [round(float(x), 5) for x in (v / nrm)]
    except Exception:
        return []


def hist_signature(arr: np.ndarray, bins: int = 6) -> list[float]:
    """RGB 三通道归一化直方图（3×bins 个 0~1 的值）。

    用作「相近照片」的第二判据：同一场景连拍的颜色分布几乎一致，
    而同一秒里换了个场景（镜头扫过去）分布会差很多。
    """
    try:
        if arr is None or arr.size == 0:
            return []
        small = arr
        h, w = arr.shape[:2]
        step = max(1, int(max(h, w) / 96))
        if step > 1:
            small = arr[::step, ::step]
        small = small.reshape(-1, 3) if small.ndim == 3 else None
        if small is None:
            return []
        out: list[float] = []
        for c in range(3):
            hist, _edges = np.histogram(small[:, c], bins=int(bins), range=(0, 256))
            total = float(hist.sum()) or 1.0
            out.extend([float(v) / total for v in hist])
        return [round(v, 5) for v in out]
    except Exception:
        return []


def hist_distance(a, b) -> float:
    """两个直方图签名的距离（0 = 完全一样，1 = 完全不同）。"""
    if not a or not b or len(a) != len(b):
        return 1.0
    diff = 0.0
    for x, y in zip(a, b):
        diff += abs(float(x) - float(y))
    return min(1.0, diff / (2.0 * 3.0))


#: 直方图距离的归一化尺度：0.30 以上视为「颜色分布明显不同」
_HIST_SCALE = 0.30


def scene_similarity(a: dict, b: dict) -> float | None:
    """两张图的场景相似度（0~1，越大越像）；所有信号都缺时返回 None。

    判据 = 颜色分布（直方图，权重 0.45）+ 画面布局（8×8 网格，权重 0.55）。
    两者都缺时退回 64 位 dHash；仍然缺就返回 None，表示「无法判断」——
    调用方对 None 一律按「不同」处理，宁可不合并也不误合并。
    """
    parts: list[tuple[float, float]] = []

    hist_a, hist_b = a.get("hist"), b.get("hist")
    if _valid_sig(hist_a) and _valid_sig(hist_b) and len(hist_a) == len(hist_b):
        dist = hist_distance(hist_a, hist_b)
        parts.append((0.45, max(0.0, min(1.0, 1.0 - dist / _HIST_SCALE))))

    grid_a, grid_b = a.get("grid"), b.get("grid")
    if _valid_sig(grid_a) and _valid_sig(grid_b) and len(grid_a) == len(grid_b):
        cos = float(np.dot(np.asarray(grid_a, dtype=np.float32),
                           np.asarray(grid_b, dtype=np.float32)))
        parts.append((0.55, max(0.0, min(1.0, cos))))

    if parts:
        weight = sum(w for w, _ in parts)
        return sum(w * v for w, v in parts) / weight if weight > 0 else None

    # 只有 dHash 可用：把汉明距离线性映射到 0~1（45 位以上视为完全不像）
    ha, hb = _hash_of(a), _hash_of(b)
    if ha and hb:
        return max(0.0, min(1.0, 1.0 - _hash_distance(ha, hb) / 45.0))
    return None


def _valid_sig(value) -> bool:
    return isinstance(value, (list, tuple)) and len(value) > 0


def _hash_of(item: dict) -> int:
    try:
        return int(item.get("dhash", 0) or 0)
    except Exception:
        return 0


def _time_of(item: dict) -> float:
    try:
        value = float(item.get("shot_time", 0.0) or 0.0)
    except Exception:
        return 0.0
    return value if value > 0 else 0.0


def raw_twin_of(path: str) -> str:
    """若同一目录下存在同名 RAW，返回它的路径，否则返回空串。

    照片墙会把「同名 JPG + RAW」当成一张照片显示，RAW 那一行被隐藏；
    但清理 / 归档时仍要把 RAW 一起带走，所以需要能按 JPG 找回 RAW。
    直接按扩展名拼路径 + ``isfile`` 判断，比扫整个目录便宜得多。
    """
    try:
        p = Path(path)
        ext = ext_of(p)
        if ext in RAW_EXTS:
            return ""
        stem = p.with_suffix("")
        for raw_ext in RAW_EXTS:
            candidate = str(stem) + raw_ext
            if os.path.isfile(candidate):
                return candidate
            upper = str(stem) + raw_ext.upper()
            if os.path.isfile(upper):
                return upper
    except Exception:
        return ""
    return ""


def drop_raw_duplicates(paths: list[str]) -> list[str]:
    """去掉「同目录已有同名 JPG」的 RAW，避免照片墙一张照片显示两格。

    RAW 只作为 JPG 的副本存在：显示用 JPG（解码快、颜色准），清理时由
    ``pair_raw_jpg`` / ``raw_twin_of`` 把 RAW 一并带走。只有「没有同名 JPG」
    的 RAW（纯 RAW 拍摄）才单独占一格。
    """
    try:
        jpg_keys = set()
        for path in paths:
            p = Path(path)
            ext = ext_of(p)
            if ext in (".jpg", ".jpeg"):
                jpg_keys.add((os.path.normcase(os.path.abspath(str(p.parent))),
                              p.stem.lower()))
        if not jpg_keys:
            return list(paths)
        out = []
        for path in paths:
            p = Path(path)
            if ext_of(p) in RAW_EXTS:
                key = (os.path.normcase(os.path.abspath(str(p.parent))), p.stem.lower())
                if key in jpg_keys:
                    continue
            out.append(path)
        return out
    except Exception:
        return list(paths)


def pair_raw_jpg(paths: list[str], probe_disk: bool = False
                 ) -> tuple[list[tuple[str, str]], list[str]]:
    """同名 RAW+JPG 原子配对。返回 (pairs, singles)。

    配对键必须带父目录：不同文件夹里的同名 ``IMG_0001`` 不能被配成一对。
    且只有真正的 JPEG 参与配对（以前 .png/.psd 也会被当成 JPG）。

    ``probe_disk=True`` 时，对没配上的 JPG 再去同目录找一次同名 RAW。
    照片墙会把 RAW 行隐藏，列表里就只剩 JPG；这样清理时仍然能带上 RAW。
    """
    by_key: dict[tuple[str, str], dict[str, str]] = {}
    for path in paths:
        p = Path(path)
        try:
            parent = os.path.normcase(os.path.abspath(str(p.parent)))
        except Exception:
            parent = ""
        key = (parent, p.stem.lower())
        ext = ext_of(p)
        bucket = by_key.setdefault(key, {})
        if ext in RAW_EXTS:
            bucket["raw"] = path
        elif ext in (".jpg", ".jpeg"):
            # 优先 jpg，其次 jpeg
            if "jpg" not in bucket or ext == ".jpg":
                bucket["jpg"] = path
    pairs: list[tuple[str, str]] = []
    used: set[str] = set()
    for bucket in by_key.values():
        raw = bucket.get("raw")
        jpg = bucket.get("jpg")
        if raw and jpg:
            pairs.append((raw, jpg))
            used.add(os.path.normcase(raw))
            used.add(os.path.normcase(jpg))
    if probe_disk:
        # 列表里只有 JPG（RAW 行被照片墙隐藏）时，去磁盘把同名 RAW 找回来。
        # 每个目录只 scandir 一次，不能对每张图都试 20 多个扩展名。
        raw_index: dict[tuple[str, str], str] = {}
        dirs: set[str] = set()
        for path in paths:
            if os.path.normcase(path) in used:
                continue
            if ext_of(Path(path)) in (".jpg", ".jpeg"):
                try:
                    dirs.add(os.path.normcase(os.path.abspath(
                        str(Path(path).parent))))
                except Exception:
                    pass
        for dir_path in dirs:
            try:
                with os.scandir(dir_path) as it:
                    for entry in it:
                        try:
                            if not entry.is_file():
                                continue
                        except OSError:
                            continue
                        stem, ext = os.path.splitext(entry.name)
                        if ext.lower() in RAW_EXTS:
                            raw_index[(os.path.normcase(dir_path), stem.lower())] = entry.path
            except Exception:
                continue
        if raw_index:
            for path in paths:
                if os.path.normcase(path) in used:
                    continue
                p = Path(path)
                if ext_of(p) not in (".jpg", ".jpeg"):
                    continue
                try:
                    key = (os.path.normcase(os.path.abspath(str(p.parent))),
                           p.stem.lower())
                except Exception:
                    continue
                twin = raw_index.get(key)
                if twin:
                    pairs.append((twin, path))
                    # RAW 不在 paths 里也要算「已配对」，否则 singles 会多出它
                    used.add(os.path.normcase(path))
    singles = [p for p in paths if os.path.normcase(p) not in used]
    return pairs, singles


#: 时间分档 → 最低场景相似度。间隔越近越宽松：1 秒内连按快门基本必然是
#: 同一段连拍；间隔越远越要靠「画面确实像同一场景」来兜底。
DEFAULT_SIM_TIERS: tuple[tuple[float, float], ...] = (
    (2.0, 0.30),
    (10.0, 0.45),
    (180.0, 0.55),
)


def cluster_bursts(items: list[dict], max_gap: float = 180.0,
                   max_group: int = 16,
                   tiers: tuple[tuple[float, float], ...] | None = None,
                   anchor_min: float = 0.30,
                   min_group: int = 5) -> list[list[dict]]:
    """把连拍 / 相近照片按「拍摄时间 + 场景相似度」分组。

    item 需含 path / shot_time，强烈建议带 hist（``hist_signature``）与
    grid（``grid_signature``）；dhash 仅作兜底。

    判定思路（旧版最大的问题在这里）：
    * 旧版要求「时间近 **且** dHash 距离 ≤ 10 **且** 直方图 ≤ 0.45」三条同时
      成立，只要一条不满足就断组。实测同一段连拍的 dHash 距离常常 28~40 位，
      于是 90% 的真实连拍都被拆散——这就是「明明相邻拍摄却分不了组」的根因。
    * 现在改成「时间为主 + 相似度否决」：先按时间间隔分档给出最低相似度
      （``tiers``），满足就合并，只有明显不像同一场景时才断开。
    * 拍摄时间未知（无 EXIF）时不再当 0 点比较，而是要求相似度 ≥ 0.75 才合并。
    * ``max_group`` 限制单组张数，避免一场活动几百张被并成一组。
    * ``anchor_min``：组内第三张起还要和组首保持最低相似度，防止逐张漂移
      把画面完全换掉的场景一路串进同一组。
    * ``min_group``：只有张数达到该值的组才算「连拍 / 相近组」；不足的
      （比如只有 2~3 张相似）会被拆回单张，不再归成一类，避免把普通
      相邻照片误当成连拍压缩掉。
    """
    if not items:
        return []

    tier_list = tuple(tiers) if tiers else DEFAULT_SIM_TIERS

    def _threshold(gap: float) -> float:
        for limit, thr in tier_list:
            if gap <= limit:
                return thr
        return tier_list[-1][1] if tier_list else 0.55

    # 有拍摄时间的按时间排；没有时间的保持原顺序排在最后（不与有时间的混排）
    timed = [it for it in items if _time_of(it) > 0]
    untimed = [it for it in items if _time_of(it) <= 0]
    timed.sort(key=_time_of)
    ordered = timed + untimed

    groups: list[list[dict]] = []
    # 与 groups 一一对应：该组是不是上一组「超出 max_group 后被切出来的延续段」
    # （用于把超长连拍的尾巴并回主组，而不是因为不足 min_group 被拆散）
    continuations: list[bool] = []
    current: list[dict] = []
    head: dict | None = None
    is_cont = False
    limit = max(1, int(max_group))
    for item in ordered:
        if not current:
            current = [item]
            head = item
            continue
        prev = current[-1]
        t1, t2 = _time_of(prev), _time_of(item)
        sim = scene_similarity(prev, item)

        if t1 > 0 and t2 > 0:
            gap = abs(t2 - t1)
            if gap > max_gap:
                join = False
            else:
                join = sim is not None and sim >= _threshold(gap)
        else:
            # 时间缺失：只信画面本身，阈值拉到很高
            join = sim is not None and sim >= 0.75

        if join and len(current) >= 3:
            head_sim = scene_similarity(head or current[0], item)
            if head_sim is None or head_sim < anchor_min:
                join = False

        if join and len(current) >= limit:
            # 超过单组上限：切成新的一段继续收集，但它仍是同一段连拍的延续
            groups.append(current)
            continuations.append(is_cont)
            current = [item]
            is_cont = True
            continue

        if join:
            current.append(item)
        else:
            groups.append(current)
            continuations.append(is_cont)
            current = [item]
            head = item
            is_cont = False
    if current:
        groups.append(current)
        continuations.append(is_cont)

    # 不足 min_group 张的小组拆回单张：2~4 张相似不算连拍，不归类。
    # 例外：超长连拍被 max_group 切出来的尾巴属于同一段连拍，并回前一组。
    min_size = max(2, int(min_group or 2))
    if min_size > 2:
        merged: list[list[dict]] = []
        for group, cont in zip(groups, continuations):
            if len(group) >= min_size:
                merged.append(group)
            elif cont and merged and len(merged[-1]) >= min_size:
                merged[-1].extend(group)
            else:
                merged.extend([it] for it in group)
        groups = merged
    return groups


def pick_topk(groups: list[list[dict]], k: int = 3) -> tuple[list[dict], list[dict]]:
    """每组按客观分保留 Top K。返回 (候选, 被合并丢弃的)。"""
    candidates: list[dict] = []
    dropped: list[dict] = []
    for group in groups:
        ranked = sorted(group, key=lambda it: float(it.get("score", 0.0) or 0.0),
                        reverse=True)
        candidates.extend(ranked[:max(1, int(k))])
        dropped.extend(ranked[max(1, int(k)):])
    return candidates, dropped


def exif_shot_time(path: str | Path) -> float:
    """读 EXIF 拍摄时间（Exif 子 IFD 的 DateTimeOriginal / 顶层 DateTime）。"""
    try:
        from PIL import Image

        with Image.open(str(path)) as im:
            exif = im.getexif()
            if not exif:
                return 0.0
            value = None
            # DateTimeOriginal 在 Exif 子 IFD(0x8769) 里，顶层取不到；
            # 以前只查顶层，导致几乎所有照片都没拍摄时间、聚不了连拍。
            try:
                ifd = exif.get_ifd(0x8769)
            except Exception:
                ifd = {}
            if isinstance(ifd, dict):
                value = ifd.get(0x9003)
            if not value:
                value = exif.get(0x9003) or exif.get(0x0132)
            if not value:
                return 0.0
            text = str(value).strip().rstrip("\x00")
            from datetime import datetime

            for fmt in ("%Y:%m:%d %H:%M:%S", "%Y-%m-%d %H:%M:%S"):
                try:
                    return datetime.strptime(text, fmt).timestamp()
                except Exception:
                    continue
    except Exception:
        return 0.0
    return 0.0
