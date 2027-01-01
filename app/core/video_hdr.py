"""只读探测视频的 HDR 色彩特性（PQ / HLG / Dolby Vision）。

只在查看器「当前项是视频」时按需调用：ffprobe 只读容器元数据，不写任何文件；
结果按 (路径, mtime_ns, size) 做小容量内存缓存。全目录扫描刻意不调用本模块，
避免几千个视频逐个起 ffprobe 拖慢加载。没有 ffprobe 时退化为扫描 MP4/MOV
头尾的 ``nclx``（colr）与 Dolby Vision 样本条目，仍能识别常见 HDR 视频。
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from collections import OrderedDict
from typing import Any

#: (规范化路径, mtime_ns, size) -> 标签；标签 "" 表示 SDR（或确认无 HDR 信息）
_CACHE: "OrderedDict[tuple[str, int, int], str]" = OrderedDict()
_CACHE_LIMIT = 512

#: ISO/IEC 23001-8 transfer_characteristics → 项目内统一的 HDR 标签
_NCLX_TRANSFER = {16: "PQ", 18: "HLG"}

#: Dolby Vision 在 MP4 中的样本条目 FourCC（dvh1 / dvhe / dav1）
_DV_TAGS = ("dvhe", "dvh1", "dav1")

#: ffprobe 只需要这几个字段；side data 用于识别较新 ffprobe 的 DOVI 记录
_FFPROBE_ENTRIES = (
    "stream=codec_tag_string,color_transfer,color_primaries,pix_fmt"
    ":stream_side_data=side_data_type"
)


def _key(path: str) -> tuple[str, int, int] | None:
    try:
        st = os.stat(path)
        return (os.path.normcase(os.path.abspath(path)),
                int(st.st_mtime_ns), int(st.st_size))
    except OSError:
        return None


def cached(path: str) -> str | None:
    """返回已缓存的标签（"" 表示已确认 SDR）；未探测过返回 None。"""
    key = _key(path)
    if key is None:
        return None
    value = _CACHE.get(key)
    if value is not None:
        _CACHE.move_to_end(key)
    return value


def _remember(path: str, value: str) -> str:
    key = _key(path)
    if key is not None:
        _CACHE[key] = value
        _CACHE.move_to_end(key)
        while len(_CACHE) > _CACHE_LIMIT:
            _CACHE.popitem(last=False)
    return value


def _side_data_types(stream: dict) -> str:
    parts: list[str] = []
    for name in ("side_data_list", "stream_side_data"):
        items = stream.get(name)
        if isinstance(items, list):
            for item in items:
                if isinstance(item, dict):
                    parts.append(str(item.get("side_data_type", "")))
    return " ".join(parts).upper()


def classify_stream(stream: dict[str, Any]) -> str:
    """根据 ffprobe 的 v:0 流信息判断 HDR 类型；SDR 返回空串。"""
    if not isinstance(stream, dict):
        return ""
    tag = str(stream.get("codec_tag_string") or "").strip().lower()
    side = _side_data_types(stream)
    if tag in _DV_TAGS or "DOVI" in side:
        return "Dolby Vision"
    transfer = str(stream.get("color_transfer") or "").strip().lower()
    if transfer == "smpte2084":
        return "PQ"
    if transfer == "arib-std-b67":
        return "HLG"
    return ""


def _probe_ffprobe(path: str) -> str:
    exe = shutil.which("ffprobe")
    if not exe:
        raise FileNotFoundError("ffprobe")
    raw = subprocess.check_output(
        [exe, "-v", "error", "-select_streams", "v:0",
         "-show_entries", _FFPROBE_ENTRIES, "-of", "json", str(path)],
        timeout=6,
        stderr=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    data = json.loads(raw.decode("utf-8", "replace") or "{}")
    streams = data.get("streams") or []
    if not streams:
        return ""
    return classify_stream(streams[0])


def _scan_mp4(path: str) -> tuple[str, bool]:
    """无 ffprobe 时的退路：扫描 MP4/MOV 头尾 1MiB 找 colr/nclx 与 DV 条目。

    返回 (标签, 是否成功读取文件)。普通 SDR MP4 会得到 ("", True) 并正常缓存。
    """
    chunks: list[bytes] = []
    try:
        size = os.path.getsize(path)
        window = 1024 * 1024
        with open(path, "rb") as src:
            chunks.append(src.read(window))
            if size > window * 2:
                src.seek(-window, os.SEEK_END)
                chunks.append(src.read(window))
    except OSError:
        return "", False
    for buf in chunks:
        if any(tag in buf for tag in (b"dvh1", b"dvhe", b"dav1")):
            return "Dolby Vision", True
    # colr 盒 nclx（ISO 14496-12，带 full-range 字节）与 nclc（QuickTime 传统）
    # 的 transfer 都位于 fourcc 之后第 6 字节（前 2 字节是 primaries）
    for buf in chunks:
        for fourcc, offset in ((b"nclx", 6), (b"nclc", 6)):
            pos = 0
            while True:
                n = buf.find(fourcc, pos)
                if n < 0:
                    break
                if n + offset + 2 <= len(buf):
                    transfer = int.from_bytes(buf[n + offset:n + offset + 2], "big")
                    label = _NCLX_TRANSFER.get(transfer)
                    if label:
                        return label, True
                pos = n + 4
    return "", True


def probe(path: str) -> str:
    """探测视频 HDR 类型：``"PQ"`` / ``"HLG"`` / ``"Dolby Vision"`` / ``""``（SDR）。"""
    hit = cached(path)
    if hit is not None:
        return hit
    text = str(path or "")
    if not text:
        return ""
    try:
        label = _probe_ffprobe(text)
        return _remember(text, label)
    except Exception:
        pass
    # ffprobe 不可用 / 超时 / 解析失败：退化为纯 Python 扫描，失败则不缓存
    try:
        label, ok = _scan_mp4(text)
    except Exception:
        label, ok = "", False
    return _remember(text, label) if ok else label
