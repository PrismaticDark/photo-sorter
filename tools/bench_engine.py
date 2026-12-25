#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""性能基准：照片墙缩略图冷启动吞吐 / 热切目录耗时 / 查看器解码延迟。

用法：
    python tools/bench_engine.py [--images N] [--size 4000x3000]

结果只做本机前后对比用；测试图片生成在系统临时目录，不碰用户数据。
"""
from __future__ import annotations

import argparse
import os
import shutil
import statistics
import sys
import tempfile
import time
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from PySide6.QtCore import QEventLoop, QTimer  # noqa: E402
from PySide6.QtGui import QGuiApplication  # noqa: E402


def _ensure_images(folder: Path, count: int, width: int, height: int) -> list[str]:
    from PIL import Image, ImageDraw

    folder.mkdir(parents=True, exist_ok=True)
    existing = sorted(folder.glob("*.jpg"))
    if len(existing) >= count:
        return [str(p) for p in existing[:count]]
    for i in range(len(existing), count):
        # 每张图内容略有差异，避免解码器/缓存走捷径
        im = Image.new("RGB", (width, height), (30 + (i * 7) % 200, 60 + (i * 13) % 180, 90 + (i * 29) % 150))
        d = ImageDraw.Draw(im)
        for k in range(6):
            x0 = (i * 37 + k * 211) % width
            y0 = (i * 53 + k * 149) % height
            d.rectangle([x0, y0, x0 + 700, y0 + 500], fill=((i * 11 + k * 40) % 255, (i * 17 + k * 70) % 255, (i * 23 + k * 90) % 255))
        im.save(folder / f"bench_{i:04d}.jpg", quality=82, subsampling=1)
    return [str(p) for p in sorted(folder.glob("*.jpg"))[:count]]


def _pump(ms: int) -> None:
    loop = QEventLoop()
    QTimer.singleShot(ms, loop.quit)
    loop.exec()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--images", type=int, default=160)
    ap.add_argument("--size", default="4000x3000")
    ap.add_argument("--keep-cache", action="store_true")
    args = ap.parse_args()
    width, height = (int(x) for x in args.size.lower().split("x"))

    app = QGuiApplication.instance() or QGuiApplication(sys.argv)  # noqa: F841

    work = Path(tempfile.gettempdir()) / "pv_bench"
    img_a = work / "dir_a"
    img_b = work / "dir_b"
    files_a = _ensure_images(img_a, args.images, width, height)
    files_b = _ensure_images(img_b, args.images // 2, width, height)
    cache_dir = work / ("cache_keep" if args.keep_cache else "cache_run")
    if not args.keep_cache and cache_dir.exists():
        shutil.rmtree(cache_dir, ignore_errors=True)

    from app.bridge.media_model import MediaModel
    from app.core.thumbs import ThumbCache

    cache = ThumbCache(cache_dir, max_mb=4096)
    model = MediaModel(cache=cache)

    # ---------- 1. 冷缓存：整页缩略图吞吐（模拟逐屏请求） ----------
    t0 = time.perf_counter()
    model.setFolder(str(img_a))
    # 等列表出来
    deadline = t0 + 15
    while model.rowCount() == 0 and time.perf_counter() < deadline:
        _pump(10)
    t_list = time.perf_counter() - t0
    n = model.rowCount()
    ids = [int(model._items[i]["mediaId"]) for i in range(n)]
    model.setViewportIds(ids[:36])

    size = 336
    t_thumb0 = time.perf_counter()
    page = 36
    first_ready = None
    done = 0
    for base in range(0, n, page):
        page_ids = ids[base:base + page]
        model.setViewportIds(page_ids)
        for i in range(base, min(n, base + page)):
            model.requestThumb(i, size)
        deadline = t_thumb0 + 120
        while time.perf_counter() < deadline:
            _pump(3)
            if first_ready is None and any(it.get("thumbReady") for it in model._items):
                first_ready = time.perf_counter() - t_thumb0
            done = sum(1 for it in model._items if it.get("thumbReady"))
            if done >= min(n, base + page):
                break
    t_all = time.perf_counter() - t_thumb0
    ready = sum(1 for it in model._items if it.get("thumbReady"))
    print(f"[冷启动] 列表 {t_list * 1000:.1f} ms | {n} 张缩略图全部就绪 {t_all:.3f} s "
          f"({ready / max(t_all, 1e-6):.1f} 张/秒) | 首张 {((first_ready or 0) * 1000):.1f} ms | ready={ready}/{n}")

    # ---------- 2. 热缓存：再来一次（应命中磁盘缓存） ----------
    model.setFolder("")
    model.setFolder(str(img_a))
    t0 = time.perf_counter()
    while model.rowCount() == 0 and time.perf_counter() < t0 + 5:
        _pump(5)
    ids = [int(model._items[i]["mediaId"]) for i in range(model.rowCount())]
    m = model.rowCount()
    t_warm0 = time.perf_counter()
    for base in range(0, m, page):
        model.setViewportIds(ids[base:base + page])
        for i in range(base, min(m, base + page)):
            model.requestThumb(i, size)
        deadline = t_warm0 + 60
        while time.perf_counter() < deadline:
            _pump(2)
            got = sum(1 for it in model._items if it.get("thumbReady"))
            if got >= min(m, base + page):
                break
    t_warm = time.perf_counter() - t_warm0
    got = sum(1 for it in model._items if it.get("thumbReady"))
    print(f"[热缓存] {m} 张缩略图全部就绪 {t_warm:.3f} s | ready={got}/{m}")

    # ---------- 3. 快速切换目录：setFolder 同步耗时 + 快照 JSON ----------
    model.setFolder(str(img_b))
    t0 = time.perf_counter()
    while model.rowCount() == 0 and time.perf_counter() < t0 + 15:
        _pump(10)
    _pump(300)  # 让探测任务跑一会

    switch_times = []
    json_times = []
    for k in range(20):
        target = str(img_a if k % 2 == 0 else img_b)
        t = time.perf_counter()
        model.setFolder(target)
        switch_times.append(time.perf_counter() - t)
        _pump(16)
        t = time.perf_counter()
        model.snapshotJson()
        json_times.append(time.perf_counter() - t)
        _pump(16)
    print(f"[切目录] setFolder 同步耗时 中位 {statistics.median(switch_times) * 1000:.2f} ms / "
          f"最大 {max(switch_times) * 1000:.2f} ms；snapshotJson 中位 {statistics.median(json_times) * 1000:.2f} ms "
          f"(rows={model.rowCount()})")

    # ---------- 4. 查看器大图解码延迟（4000x3000 -> 视口 2560）----------
    from app.bridge.viewer_bridge import ViewerBridge

    class _Cfg:
        pass

    try:
        vb = ViewerBridge(model, _Cfg(), None)
        model.setFolder(str(img_a))
        t0 = time.perf_counter()
        while model.rowCount() == 0 and time.perf_counter() < t0 + 10:
            _pump(10)
        # 模拟查看器打开第 0 张（视口 1500x900 @1x → 目标长边约 1500）
        mid0 = int(model._items[0]["mediaId"])
        vb.requestImage(1500, 900, 1.0)
        vb.openIndex(0)
        t_open = time.perf_counter()
        deadline = t_open + 15
        while time.perf_counter() < deadline:
            _pump(5)
            img = vb.cachedImage(mid0)
            if img is not None and max(img.width(), img.height()) > 700:
                break
        t_first = time.perf_counter() - t_open
        print(f"[查看器] 首张高清就绪 {t_first * 1000:.1f} ms")
    except Exception as exc:  # noqa: BLE001
        print(f"[查看器] 基准跳过：{exc}")

    try:
        model.setFolder("")
    except Exception:
        pass
    _pump(200)
    try:
        cache.close()
    except Exception:
        pass
    print("BENCH_DONE")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())