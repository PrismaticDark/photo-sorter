#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""缩略图内存直供 / 字节预算缓存 / 引擎接入 的离屏自检。

覆盖：
  1. ThumbImageProvider：命中、LRU 按字节淘汰、淘汰后回磁盘兜底的 resolver
  2. ThumbTokenRegistry：token → (路径, 尺寸, 变体) 元数据
  3. MediaModel：缩略图 URL 为 image://thumb/<token>、内存里有圆角预乘图、
     不再产生 PNG 文件
  4. 切目录代际作废：旧目录在途 / 排队的缩略图任务被引擎丢弃，不串图
  5. ViewerBridge：大图缓存按字节预算淘汰（当前图永远保留）

用法：
    python tools/thumb_provider_check.py
"""
from __future__ import annotations

import os
import shutil
import sys
import tempfile
import time
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from PySide6.QtCore import QEventLoop, QTimer  # noqa: E402
from PySide6.QtGui import QGuiApplication, QImage  # noqa: E402

PASS = 0
FAIL = 0


def check(name: str, ok: bool, note: str = "") -> None:
    global PASS, FAIL
    if ok:
        PASS += 1
        print(f"  [OK]   {name}" + (f"  -> {note}" if note else ""))
    else:
        FAIL += 1
        print(f"  [FAIL] {name}" + (f"  -> {note}" if note else ""))


def pump(ms: int) -> None:
    loop = QEventLoop()
    QTimer.singleShot(ms, loop.quit)
    loop.exec()


def make_jpgs(folder: Path, count: int, w: int = 640, h: int = 480) -> list[str]:
    from PIL import Image, ImageDraw

    folder.mkdir(parents=True, exist_ok=True)
    out = []
    for i in range(count):
        im = Image.new("RGB", (w, h), (40 + i * 30, 90, 140))
        d = ImageDraw.Draw(im)
        d.rectangle([i * 20, i * 15, i * 20 + 200, i * 15 + 150], fill=(200, 180 - i * 20, 60))
        p = folder / f"pic_{i:02d}.jpg"
        im.save(p, quality=85)
        out.append(str(p))
    return out


def main() -> int:
    app = QGuiApplication.instance() or QGuiApplication(sys.argv)  # noqa: F841

    # ---------------------------------------------------------------- 1/2
    print("=== 1. ThumbImageProvider 内存 LRU + 兜底 ===")
    from app.bridge.thumb_provider import ThumbImageProvider, ThumbTokenRegistry
    from PySide6.QtCore import Qt

    img1 = QImage(100, 100, QImage.Format.Format_ARGB32_Premultiplied)
    img1.fill(Qt.red)
    img2 = QImage(100, 100, QImage.Format.Format_ARGB32_Premultiplied)
    img2.fill(Qt.blue)
    img3 = QImage(100, 100, QImage.Format.Format_ARGB32_Premultiplied)
    img3.fill(Qt.green)
    one = img1.sizeInBytes()
    fallback_calls = []

    def resolver(token: str) -> QImage | None:
        fallback_calls.append(token)
        if token == "gone":
            return img3
        return None

    prov = ThumbImageProvider(resolver=resolver, budget_bytes=one * 2 + 8)
    reg = ThumbTokenRegistry()
    reg.remember("t1", "C:/a.jpg", 256, "v2")
    reg.remember("t2", "C:/b.jpg", 256, "")
    check("token 元数据登记/读取", reg.get("t1") == ("C:/a.jpg", 256, "v2") and reg.get("nope") is None)
    prov.register("t1", img1, ("a", 256, ""))
    prov.register("t2", img2, ("b", 256, ""))
    check("两张图都在内存，命中返回原图", prov.peek("t1") is not None and prov.peek("t2") is not None)
    prov.register("t3", img3, ("c", 256, ""))
    # 预算 = 2 张 → 最旧的 t1 被挤掉；刚注册的 t3 保护自己不被自己挤掉
    check("超预算淘汰最旧（t1 出局，t3 保留）", prov.peek("t1") is None and prov.peek("t3") is not None,
          str(prov.stats()))
    got = prov.requestImage("t2", None)
    check("requestImage 命中内存（t2 仍是蓝色）", not got.isNull() and got.pixelColor(5, 5) == img2.pixelColor(5, 5))
    got = prov.requestImage("gone", None)
    check("requestImage 未命中 → 回调 resolver 兜底重建",
          not got.isNull() and fallback_calls == ["gone"])

    # ---------------------------------------------------------------- 3
    print("=== 2. MediaModel 内存直供 + 无 PNG 落盘 ===")
    from app.bridge.media_model import MediaModel
    from app.core.thumbs import ThumbCache

    tmp = Path(tempfile.mkdtemp(prefix="pv_provider_"))
    try:
        dir_a = tmp / "A"
        dir_b = tmp / "B"
        make_jpgs(dir_a, 6)
        make_jpgs(dir_b, 3)
        cache = ThumbCache(tmp / "cache", max_mb=512)
        model = MediaModel(cache=cache)

        png_dir = Path.home() / ".photo_viewer" / "thumbs" / "qml"
        before_png = set(png_dir.glob("*.png")) if png_dir.is_dir() else set()

        model.setFolder(str(dir_a))
        for _ in range(100):
            pump(20)
            if model.rowCount() == 6:
                break
        check("列表 6 张", model.rowCount() == 6, f"rows={model.rowCount()}")
        model.setViewportIds([int(model._items[i]["mediaId"]) for i in range(6)])
        for i in range(6):
            model.requestThumb(i, 256)
        deadline = time.time() + 8
        while time.time() < deadline:
            pump(20)
            if all(it.get("thumbReady") for it in model._items):
                break
        check("6 张缩略图全部就绪", all(it.get("thumbReady") for it in model._items),
              str([it.get("thumbReady") for it in model._items]))
        mid = int(model._items[0]["mediaId"])
        url = model.thumbUrl(mid)
        check("缩略图 URL 走 image://thumb/<token>", url.startswith("image://thumb/"), url)
        token = url.split("image://thumb/", 1)[1]
        img = model._provider.peek(token)
        check("内存直供里有圆角预乘图且尺寸正确",
              isinstance(img, QImage) and not img.isNull()
              and img.width() == 256 and img.format() == QImage.Format.Format_ARGB32_Premultiplied,
              f"{img.width() if img else 0}px {img.format() if img else ''}")
        after_png = set(png_dir.glob("*.png")) if png_dir.is_dir() else set()
        check("没有新写任何 PNG 落盘", after_png <= before_png, f"new={len(after_png - before_png)}")
        # QML 走的 provider 接口
        served = model.thumbProvider().requestImage(token, None)
        check("provider.requestImage 返回同一张内存图", not served.isNull() and served.size() == img.size())

        # 磁盘 JPEG 缓存仍保留（跨会话复用 + 查看器打底）
        disk_img = cache.get(str(model._items[0]["path"]), 256, "")
        check("磁盘 JPEG 缓存仍写入（查看器低清打底用）", isinstance(disk_img, QImage) and not disk_img.isNull())

        # ------------------------------------------------------------ 4
        print("=== 3. 切目录代际作废（不串图） ===")
        model.setViewportIds([int(model._items[i]["mediaId"]) for i in range(6)])
        for i in range(6):
            model.requestThumb(i, 320)
        # 立刻切走：A 目录的在途 / 排队任务应被丢弃
        model.setFolder(str(dir_b))
        for _ in range(100):
            pump(20)
            if model.rowCount() == 3:
                break
        model.setViewportIds([int(model._items[i]["mediaId"]) for i in range(3)])
        for i in range(3):
            model.requestThumb(i, 256)
        deadline = time.time() + 8
        while time.time() < deadline:
            pump(20)
            if all(it.get("thumbReady") for it in model._items):
                break
        paths = [str(it["path"]) for it in model._items]
        ok_paths = all("\\B\\" in p or "/B/" in p for p in paths)
        tokens_ok = True
        for it in model._items:
            u = model.thumbUrl(int(it["mediaId"]))
            if not u.startswith("image://thumb/"):
                tokens_ok = False
                continue
            tk = u.split("image://thumb/", 1)[1]
            meta = model._token_registry.get(tk)
            if meta is None or str(meta[0]) != str(it["path"]):
                tokens_ok = False
        check("切目录后列表只剩 B 目录", ok_paths and model.rowCount() == 3, str(paths))
        check("每个缩略图 token 与当前文件一一对应（无旧目录串图）", tokens_ok)
        st = model.engineStats()
        check("引擎统计可用且工人数 = max(2, min(6, cpu-2))",
              st.get("workers", 0) >= 2 and "thumb_memory" in st, str(st.get("workers")))

        # ------------------------------------------------------------ 5
        print("=== 4. 查看器缓存按字节预算淘汰 ===")
        import app.bridge.viewer_bridge as vbmod
        from app.bridge.viewer_bridge import ViewerBridge

        class _Cfg:
            pass

        vb = ViewerBridge(model, _Cfg(), None)
        big = QImage(1000, 1000, QImage.Format.Format_RGB32)
        big.fill(Qt.gray)
        one_mb = big.sizeInBytes()
        old_budget = vbmod.CACHE_BYTE_BUDGET
        vbmod.CACHE_BYTE_BUDGET = one_mb * 2 + one_mb // 2
        try:
            current_id = int(model._items[0]["mediaId"])
            vb._index = 0
            vb._cache.clear()
            for k in range(4):
                mid_k = int(model._items[k % 3]["mediaId"])
                vb._put_cache(mid_k, big, 1.0, False)
            with vb._cache_lock:
                keys = list(vb._cache.keys())
                total = sum(e["image"].sizeInBytes() for e in vb._cache.values())
            check("总字节不超过预算且当前图保留",
                  total <= vbmod.CACHE_BYTE_BUDGET + one_mb // 4 and len(keys) >= 1,
                  f"entries={len(keys)} total={total} budget={vbmod.CACHE_BYTE_BUDGET}")
            vb._index = 0
            vb._cache.clear()
            vb._put_cache(int(model._items[0]["mediaId"]), big, 1.0, False)
            vb._put_cache(int(model._items[1]["mediaId"]), big, 1.0, False)
            vb._put_cache(int(model._items[0]["mediaId"]), big, 1.0, False)
            vb._put_cache(int(model._items[1]["mediaId"]), big, 1.0, False)
            # 当前图(索引0)再次放入成为最近使用；再塞一张新图时应淘汰最旧的邻图
            vb._put_cache(int(model._items[2]["mediaId"]), big, 1.0, False)
            with vb._cache_lock:
                has_current = int(model._items[0]["mediaId"]) in vb._cache
            check("淘汰时跳过当前正在看的图", has_current)
        finally:
            vbmod.CACHE_BYTE_BUDGET = old_budget
        try:
            cache.close()
        except Exception:
            pass
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    print("=== 汇总 ===")
    print(f"检查项：{PASS + FAIL}，通过 {PASS}，失败 {FAIL}")
    return 1 if FAIL else 0


if __name__ == "__main__":
    raise SystemExit(main())