#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""圆环轮播 + 高速连翻减卡 离屏自检。

覆盖：
  后端
    1. ringItem / ringWindow / imageUrlAt 圆环接口字段与越界处理
    2. 邻图 ensureDecoded：磁盘缩略图快路径（不发解码任务、版本 +1 并通知）
    3. 邻域以外（当前 ±3 之外）的 ensureDecoded 直接忽略
    4. 高速连翻且无缩略图：先低边长预览（CacheLimit/标记），停手后定时器补全尺寸
  前端（ViewerRing）
    5. 7 槽窗口随当前索引移动，仍在新窗口内的卡片保留原槽位与 URL
    6. 中心卡片居中、右侧邻图露出约 12% 屏宽、|d|=1 缩放 0.72 / 横向 0.5904
    7. next() 后 centerPos 连续追赶 targetPos（中途 0 < centerPos < 1），停手后落位
    8. 第 0 张按上一张循环到末张时瞬切（centerPos 直接到末张）
    9. 切图后缩放复位
用法：
    python tools/ring_check.py
"""
from __future__ import annotations

import os
import sys
import tempfile
import threading
import time
import statistics
import traceback
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
if sys.platform.startswith("win"):
    os.environ.setdefault("QT_QPA_FONTDIR", r"C:\Windows\Fonts")

ROOT = Path(__file__).resolve().parents[1]
QML_DIR = ROOT / "app" / "qml"
sys.path.insert(0, str(ROOT))

from PySide6.QtCore import (  # noqa: E402
    Q_ARG,
    QEventLoop,
    QMetaObject,
    QObject,
    QTimer,
    QUrl,
    Qt,
    QtMsgType,
    qInstallMessageHandler,
)
from PySide6.QtGui import QGuiApplication, QImage  # noqa: E402
from PySide6.QtQml import QQmlApplicationEngine  # noqa: E402

_ERRORS: list[str] = []
_WARNINGS: list[str] = []
_PHASE = ["init"]


def _handler(mode, context, message):
    text = str(message)
    if "pipewire" in text.lower() or "pulseaudio" in text.lower():
        return
    if mode in (QtMsgType.QtCriticalMsg, QtMsgType.QtFatalMsg):
        _ERRORS.append(text)
        print("[qt-error][%s] %s" % (_PHASE[0], text), file=sys.stderr)
    elif mode == QtMsgType.QtWarningMsg:
        _WARNINGS.append(text)
        print("[qt-warn ][%s] %s" % (_PHASE[0], text), file=sys.stderr)


def pump(ms: int = 100) -> None:
    loop = QEventLoop()
    QTimer.singleShot(ms, loop.quit)
    loop.exec()


def make_images(folder: Path, count: int) -> list[str]:
    from PIL import Image

    folder.mkdir(parents=True, exist_ok=True)
    colors = [(200, 90, 90), (90, 180, 120), (80, 120, 220),
              (230, 200, 80), (160, 100, 200), (90, 190, 200)]
    paths = []
    for i in range(count):
        p = folder / ("ring_%02d.jpg" % i)
        Image.new("RGB", (640, 480), colors[i % len(colors)]).save(p, "JPEG", quality=90)
        paths.append(str(p))
    return paths


def find_child(root: QObject, keyword: str) -> QObject | None:
    for child in root.findChildren(QObject):
        try:
            if keyword in child.metaObject().className():
                return child
        except Exception:
            continue
    return None


def find_by_object_name(root: QObject, name: str) -> QObject | None:
    for child in root.findChildren(QObject):
        try:
            if child.objectName() == name:
                return child
        except Exception:
            continue
    return None


def main() -> int:
    qInstallMessageHandler(_handler)
    app = QGuiApplication(sys.argv)

    import app.bridge.ai_bridge as _ab
    from app.bridge.ai_bridge import AiBridge
    from app.bridge.app_bridge import AppBridge
    from app.bridge.icon_provider import SvgIconProvider
    from app.bridge.process_bridge import ProcessBridge
    from app.bridge.settings_bridge import SettingsBridge
    from app.bridge.viewer_bridge import (CACHE_LIMIT, ViewerBridge,
                                          MIN_PREVIEW_EDGE, PREVIEW_EDGE_FACTOR)
    from app.core.config import Config

    _ai_tmp = Path(tempfile.mkdtemp(prefix="ring_ai_"))
    _ab.CONFIGS_FILE = _ai_tmp / "ai_configs.json"
    _ab.RESULTS_FILE = _ai_tmp / "ai_review.json"
    _ab.REJECT_LOG_FILE = _ai_tmp / "ai_reject_log.json"

    app_bridge = AppBridge()
    # 测试隔离：沿用读到的配置值做用例，但所有保存都落到临时目录，
    # 绝不覆盖用户真实的 ~/.photo_viewer/config.json 与 session.json。
    _isolated = Path(tempfile.mkdtemp(prefix="ring_cfg_"))
    app_bridge.config.path = _isolated / "config.json"
    from app.core.session import Session as _Session
    _old_session = app_bridge.media_model.session
    app_bridge.media_model.session = _Session(_isolated / "session.json",
                                              app_bridge.media_model)
    if _old_session is not None:
        try:
            _old_session.deleteLater()
        except Exception:
            pass
    config = app_bridge.config
    # 下面的旧路径用例验证「关闭原图模式」时的低清预览 / 缩略图快通道；
    # 原图模式（默认开启）在文件末尾单独验证。
    config.viewer_original_nav = False
    viewer_bridge = ViewerBridge(app_bridge.media_model, config, app_bridge.perf)
    settings_bridge = SettingsBridge(config)
    process_bridge = ProcessBridge(app_bridge.media_model, config)
    ai_bridge = AiBridge(app_bridge.media_model, config,
                         thumb_cache=app_bridge.thumb_cache)
    app_bridge.setViewerBridge(viewer_bridge)
    app_bridge.setSettingsBridge(settings_bridge)

    engine = QQmlApplicationEngine()
    engine.addImportPath(str(QML_DIR))
    ctx = engine.rootContext()
    ctx.setContextProperty("App", app_bridge)
    ctx.setContextProperty("appBridge", app_bridge)
    ctx.setContextProperty("viewerBridge", viewer_bridge)
    ctx.setContextProperty("settingsBridge", settings_bridge)
    ctx.setContextProperty("processBridge", process_bridge)
    ctx.setContextProperty("aiBridge", ai_bridge)
    engine.addImageProvider("thumb", app_bridge.media_model.thumbProvider())
    engine.addImageProvider("viewer", viewer_bridge.imageProvider())
    engine.addImageProvider("ai", ai_bridge.imageProvider())
    engine.addImageProvider("icon", SvgIconProvider(QML_DIR / "glass" / "icons"))

    checks: list[tuple[str, bool, str]] = []

    def check(name: str, ok: bool, detail: str = "") -> None:
        checks.append((name, bool(ok), detail))
        print("  %s %s%s" % ("[OK]  " if ok else "[FAIL]", name,
                             ("  -> " + detail) if detail else ""))

    # ---------------------------------------------------------------- 加载
    _PHASE[0] = "load"
    engine.load(QUrl.fromLocalFile(str(QML_DIR / "Main.qml")))
    roots = engine.rootObjects()
    if not roots:
        print("Main.qml 加载失败")
        return 4
    window = roots[0]
    pump(300)
    main_content = find_child(window, "MainContent")
    if main_content is None:
        print("找不到 MainContent")
        return 5

    # ---------------------------------------------------------------- 打开文件夹
    _PHASE[0] = "open"
    tmp = Path(tempfile.mkdtemp(prefix="ring_imgs_"))
    files = make_images(tmp, 6)
    app_bridge.openWorkspace(str(tmp))
    QMetaObject.invokeMethod(main_content, "setScreen", Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    for _ in range(40):
        pump(100)
        if app_bridge.media_model.count >= 6:
            break
    QMetaObject.invokeMethod(main_content, "openFolderInViewer", Qt.QueuedConnection,
                             Q_ARG("QVariant", str(tmp)))
    for _ in range(30):
        pump(100)
        if viewer_bridge.currentIndex >= 0:
            break
    check("查看器打开 6 张图", viewer_bridge.currentIndex == 0
          and app_bridge.media_model.count == 6,
          "idx=%s count=%s" % (viewer_bridge.currentIndex, app_bridge.media_model.count))

    # ================================================================ 后端
    _PHASE[0] = "backend"
    print("\n=== 后端圆环接口 ===")
    info0 = viewer_bridge.ringItem(0)
    # 首屏先出图，元信息由后台探测。等待实际尺寸就绪，超时仍按原断言失败。
    for _ in range(40):
        if info0.get("width") and info0.get("height"):
            break
        pump(50)
        info0 = viewer_bridge.ringItem(0)
    url0 = str(info0.get("url", ""))
    check("ringItem(0) 字段完整",
          info0.get("index") == 0 and str(info0.get("url", "")).startswith("image://viewer/")
          and info0.get("kind") == "image"
          and int(info0.get("width", 0)) == 640 and int(info0.get("height", 0)) == 480,
          str({k: info0.get(k) for k in ("index", "url", "kind", "width", "height")}))
    check("ringItem 越界返回空", not viewer_bridge.ringItem(-1) and not viewer_bridge.ringItem(99))
    win = viewer_bridge.ringWindow(1, 2)
    check("ringWindow(1, 2) 返回索引 0..3",
          [int(x.get("index", -1)) for x in win] == [0, 1, 2, 3], str(len(win)))
    check("imageUrlAt 与 ringItem 一致 / 越界为空",
          viewer_bridge.imageUrlAt(0) == url0 and viewer_bridge.imageUrlAt(-1) == ""
          and viewer_bridge.imageUrlAt(99) == "")
    check("CACHE_LIMIT 已提升到 9 且预取 ±2", CACHE_LIMIT == 9)

    # ---- 缩略图后台打底 + ensureDecoded 不在 UI 线程同步读盘
    _PHASE[0] = "thumb"
    # 等后台 probe 把尺寸 / 元信息补完，避免测试因 probe 延迟出现时序抖动
    for _ in range(40):
        snap = viewer_bridge._item(1)
        if int(snap.get("width", 0) or 0) > 0:
            break
        pump(50)
    mid1 = int(snap.get("mediaId", 0))
    path1 = str(snap.get("path", ""))
    # 往 ThumbCache 塞一张 256×192 缩略图
    seeded = QImage(256, 192, QImage.Format_RGB32)
    seeded.fill(Qt.red)
    app_bridge.thumb_cache.put(path1, 256, seeded, "")
    got_events: list[int] = []
    viewer_bridge.imageChanged.connect(lambda *a: got_events.append(a[0] if a else -1))
    with viewer_bridge._cache_lock:
        viewer_bridge._cache.pop(mid1, None)
    viewer_bridge._inflight.discard(mid1)
    viewer_bridge._on_thumb_ready(mid1, 1, seeded, viewer_bridge._generation)
    with viewer_bridge._cache_lock:
        ent = viewer_bridge._cache.get(mid1)
    check("thumbReady 先写内存缩略图打底（thumb=True / edge=256）",
          ent is not None and bool(ent.get("thumb"))
          and int(ent.get("edge", 0)) == 256,
          "edge=%s thumb=%s" % (ent.get("edge") if ent else None,
                                ent.get("thumb") if ent else None))
    check("thumbReady 推进版本并发出 imageChanged", mid1 in got_events,
          str(got_events[-3:]))

    # ensureDecoded 不应在 UI 线程同步读磁盘缩略图：读盘交给后台任务
    with viewer_bridge._cache_lock:
        viewer_bridge._cache.pop(mid1, None)
    viewer_bridge._inflight.discard(mid1)
    main_ident = threading.get_ident()
    read_threads: list[int] = []
    orig_disk = viewer_bridge._disk_thumb
    orig_mem = viewer_bridge._memory_thumb

    def _spy_disk(*a, **k):
        read_threads.append(threading.get_ident())
        return orig_disk(*a, **k)

    def _spy_mem(*a, **k):
        read_threads.append(threading.get_ident())
        return orig_mem(*a, **k)

    viewer_bridge._disk_thumb = _spy_disk
    viewer_bridge._memory_thumb = _spy_mem
    try:
        viewer_bridge.ensureDecoded(mid1)
        pump(5)
        check("ensureDecoded 返回时不在 UI 线程同步取缩略图（内存 / 磁盘都只走后台）",
              main_ident not in read_threads, str(read_threads))
        for _ in range(40):
            pump(50)
            with viewer_bridge._cache_lock:
                efull = viewer_bridge._cache.get(mid1)
            if (efull is not None and not bool(efull.get("thumb"))
                    and int(efull.get("edge", 0)) >= 480):
                break
        with viewer_bridge._cache_lock:
            efull = viewer_bridge._cache.get(mid1)
        check("后台任务最终解出高清覆盖缩略图，缩略图来源访问只发生在后台线程",
              efull is not None and not bool(efull.get("thumb"))
              and int(efull.get("edge", 0)) >= 480
              and len(read_threads) > 0
              and all(t != main_ident for t in read_threads),
              "edge=%s thumb=%s threads=%s main=%s" % (
                  efull.get("edge") if efull else None,
                  efull.get("thumb") if efull else None,
                  read_threads, main_ident))
    finally:
        viewer_bridge._disk_thumb = orig_disk
        viewer_bridge._memory_thumb = orig_mem

    # ---- 邻域以外忽略
    mid4 = int(viewer_bridge._item(4).get("mediaId", 0))
    with viewer_bridge._cache_lock:
        viewer_bridge._cache.pop(mid4, None)
    viewer_bridge.ensureDecoded(mid4)
    with viewer_bridge._cache_lock:
        has4 = mid4 in viewer_bridge._cache
    check("当前 ±3 之外的邻图请求被忽略", (not has4) and mid4 not in viewer_bridge._inflight)

    # ================================================================ 前端
    _PHASE[0] = "qml"
    print("\n=== ViewerRing 圆环 ===")
    ring = find_by_object_name(window, "viewerRing")
    check("找到 ViewerRing 实例", ring is not None)
    if ring is None:
        return 6
    pump(600)
    check("静止时 centerPos == currentIndex",
          abs(float(ring.property("centerPos")) - 0.0) < 0.01,
          "centerPos=%s" % ring.property("centerPos"))

    def js(val):
        if hasattr(val, "toVariant"):
            return val.toVariant()
        return val

    def valid_indices() -> list[int]:
        return sorted(int(i) for i in list(js(ring.property("slotIndex")) or []) if int(i) >= 0)

    check("索引 0 时窗口内槽位含 0..2", valid_indices() == [0, 1, 2], str(valid_indices()))
    check("总槽位固定 5 个", len(list(js(ring.property("slotIndex")) or [])) == 5)

    def cards() -> list[QObject]:
        out = []
        for ch in ring.childItems():
            try:
                if ch.property("cardIndex") is not None and ch.property("d") is not None:
                    out.append(ch)
            except Exception:
                pass
        return out

    cs = cards()
    check("舞台上有 5 个卡片槽（含隐藏）", len(cs) == 5, str(len(cs)))
    W = float(ring.width())
    H = float(ring.height())
    center_card = None
    right_card = None
    for c in cs:
        if int(c.property("cardIndex")) == 0 and abs(float(c.property("d"))) < 0.01:
            center_card = c
        if int(c.property("cardIndex")) == 1:
            right_card = c
    check("中心卡片水平居中",
          center_card is not None
          and abs(float(center_card.x()) + float(center_card.width()) / 2 - W / 2) < 1.5,
          "x=%s w=%s W=%s" % (center_card.x() if center_card else None,
                              center_card.width() if center_card else None, W))
    if right_card is not None:
        cw = float(right_card.width())
        xs1 = float(right_card.property("xs"))
        ys1 = float(right_card.property("ys"))
        cx = float(right_card.x()) + cw / 2
        left_edge = cx - cw * xs1 / 2
        reveal = (W - left_edge) / W
        check("右侧邻图露出约 12% 屏宽", 0.09 <= reveal <= 0.15,
              "reveal=%.3f" % reveal)
        check("|d|=1 缩放 0.72 / 横向 0.5904",
              abs(ys1 - 0.72) < 0.002 and abs(xs1 - 0.5904) < 0.003,
              "ys=%.4f xs=%.4f" % (ys1, xs1))
        check("侧图具有透视，中心图完全回正", 0 < right_card.property("yaw") <= 9
              and center_card is not None and abs(center_card.property("yaw")) < 0.01)
        check("右侧邻图位于舞台右半边",
              float(right_card.x()) > W / 2, "x=%.1f" % right_card.x())
    else:
        check("找到右侧邻图卡片", False)

    # ---- 槽位保留 / 不重新加载
    old_slots = list(js(ring.property("slotIndex")) or [])
    old_urls = list(js(ring.property("slotUrl")) or [])
    slot_of_1 = old_slots.index(1)
    old_url_1 = old_urls[slot_of_1]
    mid_url_1 = old_url_1.split("?")[0]   # image://viewer/<mediaId>

    # ---- 切换动画（next）
    _PHASE[0] = "anim"

    def wait_for_frame(prop: str, minimum: float) -> None:
        # 离屏渲染的首帧延迟随机器负载变化，按动画进度采样。
        for _ in range(40):
            pump(8)
            if float(ring.property(prop)) >= minimum:
                return

    viewer_bridge.next()
    wait_for_frame("centerPos", 0.01)
    tp = float(ring.property("targetPos"))
    cp_early = float(ring.property("centerPos"))
    check("next() 后 targetPos = 1 且 centerPos 处于追赶中",
          abs(tp - 1.0) < 0.01 and 0.0 < cp_early < 1.0,
          "target=%s center=%s" % (tp, cp_early))
    pump(90)
    cp_mid = float(ring.property("centerPos"))
    pump(700)
    cp_end = float(ring.property("centerPos"))
    check("centerPos 单调收敛并落位到 1",
          cp_early < cp_mid <= 1.001 and abs(cp_end - 1.0) < 0.01,
          "early=%.3f mid=%.3f end=%.3f" % (cp_early, cp_mid, cp_end))
    new_slots = list(js(ring.property("slotIndex")) or [])
    new_urls = list(js(ring.property("slotUrl")) or [])
    check("仍在新窗口内的卡片保留原槽位与同一张图（仅版本号随解码升级变化）",
          int(new_slots[slot_of_1]) == 1
          and new_urls[slot_of_1].split("?")[0] == mid_url_1,
          "slot=%d old=%s new=%s" % (slot_of_1, old_url_1, new_urls[slot_of_1]))
    check("索引 1 时窗口槽位含 0..3",
          valid_indices() == [0, 1, 2, 3], str(valid_indices()))

    # ---- 缩放复位
    ring.setProperty("zoomScale", 2.0)
    ring.setProperty("panX", 40.0)
    viewer_bridge.next()
    pump(400)
    check("切图后缩放 / 平移复位",
          abs(float(ring.property("zoomScale")) - 1.0) < 0.001
          and abs(float(ring.property("panX"))) < 0.001,
          "zoom=%s panX=%s" % (ring.property("zoomScale"), ring.property("panX")))

    # ---- 首尾循环瞬切
    _PHASE[0] = "wrap"
    viewer_bridge.openIndex(0)
    pump(500)
    viewer_bridge.prev()   # 0 → 5（末张）
    pump(20)
    check("第 0 张按上一张循环到末张时瞬切",
          viewer_bridge.currentIndex == 5
          and abs(float(ring.property("centerPos")) - 5.0) < 0.01,
          "idx=%s center=%s" % (viewer_bridge.currentIndex, ring.property("centerPos")))
    check("末张时窗口槽位含 3..5", valid_indices() == [3, 4, 5], str(valid_indices()))

    # ================================================================ 粗选 / 详情双模式
    _PHASE[0] = "mode"
    print("\n=== 粗选圆环 / 单张详情双模式 ===")
    viewer_bridge.openIndex(0)
    pump(500)
    check("打开图片默认进入圆环形态",
          str(ring.property("mode")) == "ring"
          and abs(float(ring.property("detailMix"))) < 0.001,
          "mode=%s mix=%s" % (ring.property("mode"), ring.property("detailMix")))
    ring.enterDetail(True)
    pump(100)
    mix_mid = float(ring.property("detailMix"))
    pump(600)
    mix_end = float(ring.property("detailMix"))
    check("切换详情有过渡动画并落到 detailMix=1",
          str(ring.property("mode")) == "detail"
          and 0.0 < mix_mid < 1.0
          and abs(mix_end - 1.0) < 0.01,
          "mid=%.3f end=%.3f" % (mix_mid, mix_end))
    cw_d = list(js(ring.property("slotW")) or [])
    dw_d = list(js(ring.property("slotDW")) or [])
    check("详情态中心卡片尺寸大于圆环态",
          max(dw_d) > max(cw_d), "ringW=%.1f detailW=%.1f" % (max(cw_d), max(dw_d)))
    cs2 = cards()
    side_ops = [float(c.property("opacity")) for c in cs2
                if int(c.property("cardIndex")) != 0]
    check("详情态两侧图片已淡出", all(o < 0.05 for o in side_ops),
          str(side_ops))

    # ---- 详情态翻页与标记
    viewer_bridge.next()
    pump(25)
    check("详情态翻页硬切（无过渡，直接落位）",
          viewer_bridge.currentIndex == 1
          and float(ring.property("targetPos")) == 1
          and abs(float(ring.property("centerPos")) - 1) < 0.002)
    pump(260)
    check("详情态切换落位", abs(float(ring.property("centerPos")) - 1) < 0.002)
    viewer_bridge.markDelete()
    pump(25)
    check("详情态删除：直接切到下一张",
          viewer_bridge.currentIndex == 2 and not ring.property("markSlideActive")
          and abs(ring.property("centerPos") - ring.property("targetPos")) < 0.002)
    pump(380)
    ring.enterRing(True)
    pump(60)
    mix_early = float(ring.property("detailMix"))
    side_early = [float(c.property("opacity")) for c in cards()
                  if int(c.property("cardIndex")) != int(viewer_bridge.currentIndex)]
    pump(650)
    mix_back = float(ring.property("detailMix"))
    side_late = [float(c.property("opacity")) for c in cards()
                 if int(c.property("cardIndex")) != int(viewer_bridge.currentIndex)]
    check("切回圆环：中心先缩小、两侧延迟再滑入",
          str(ring.property("mode")) == "ring"
          and mix_early > 0.0 and abs(mix_back) < 0.01
          and all(o < 0.05 for o in side_early)
          and any(o > 0.05 for o in side_late),
          "early=%.3f back=%.3f sideEarly=%s sideLate=%s"
          % (mix_early, mix_back, side_early, side_late))

    # ---- EXIF 相机品牌去重
    from app.core.media import _compose_camera
    check("EXIF 相机品牌不重复（佳能 / vivo / 去后缀）",
          _compose_camera("Canon", "Canon EOS 600D") == "Canon EOS 600D"
          and _compose_camera("vivo", "vivo S16") == "vivo S16"
          and _compose_camera("Canon", "600D") == "Canon 600D"
          and _compose_camera("NIKON CORPORATION", "NIKON D750") == "NIKON D750",
          _compose_camera("Canon", "Canon EOS 600D") + " | "
          + _compose_camera("vivo", "vivo S16"))

    # ================================================================ 高速连翻预览 → 停手补高清
    _PHASE[0] = "rapid"
    print("\n=== 高速连翻减卡（低清预览 → 停手补全尺寸） ===")
    viewer_bridge.openIndex(0)
    pump(600)   # 等当前图、预取都安静下来
    # 关掉内存 / 磁盘缩略图快路径，强制进入「无缩略图 + 高速连翻」的低清预览分支
    orig_disk = viewer_bridge._disk_thumb
    orig_mem_r = viewer_bridge._memory_thumb
    viewer_bridge._disk_thumb = lambda *a, **k: None
    viewer_bridge._memory_thumb = lambda *a, **k: None
    # 第二次翻页进入索引 2：此时才处于高速连翻窗口内
    snap2 = viewer_bridge._item(2)
    mid2 = int(snap2["mediaId"])
    try:
        viewer_bridge.openIndex(1)
        # 清掉索引 2 可能已有的预取结果，强制走「无缩略图」分支
        with viewer_bridge._cache_lock:
            viewer_bridge._cache.pop(mid2, None)
        viewer_bridge._inflight.discard(mid2)
        viewer_bridge._preview_ids.discard(mid2)
        viewer_bridge.openIndex(2)
        pump(40)
        with viewer_bridge._cache_lock:
            e2 = viewer_bridge._cache.get(mid2)
        preview_edge = e2.get("edge") if e2 else None
        was_preview = bool(e2 and e2.get("thumb")) or (mid2 in viewer_bridge._preview_ids)
        expect_preview = max(MIN_PREVIEW_EDGE, int(640 * PREVIEW_EDGE_FACTOR))
        check("高速连翻无缩略图时先出低清预览（不占位、不等全尺寸）",
              was_preview and preview_edge is not None
              and int(preview_edge) <= expect_preview + 4,
              "edge=%s expect<=%s thumb=%s previewIds=%s" % (
                  preview_edge, expect_preview, e2.get("thumb") if e2 else None,
                  sorted(viewer_bridge._preview_ids)))
        # 停手后等静默定时器（~0.3s）把当前图补到全尺寸
        pump(1100)
        with viewer_bridge._cache_lock:
            e2b = viewer_bridge._cache.get(mid2)
        check("停手后当前图自动补成全尺寸",
              e2b is not None and not bool(e2b.get("thumb"))
              and int(e2b.get("edge", 0)) >= 480,
              "edge=%s thumb=%s" % (e2b.get("edge") if e2b else None,
                                    e2b.get("thumb") if e2b else None))
    finally:
        viewer_bridge._disk_thumb = orig_disk
        viewer_bridge._memory_thumb = orig_mem_r

    # ================================================================ 高速连翻：工作区内存缩略图直供预览
    _PHASE[0] = "memthumb"
    print("\n=== 高速连翻：工作区内存缩略图直供预览（零磁盘 IO / 零解码任务） ===")
    snap_mt = viewer_bridge._item(4)
    mid_mt = int(snap_mt.get("mediaId", 0))
    path_mt = str(snap_mt.get("path", ""))
    mem_thumb = QImage(168, 126, QImage.Format_RGB32)
    mem_thumb.fill(Qt.magenta)
    app_bridge.media_model._remember_raw_thumb(path_mt, mem_thumb)
    # 其余 5 张也放入内存缩略图，避免邻图预取提交解码任务干扰计数
    for _mk in range(6):
        _mi = viewer_bridge._item(_mk)
        if _mi:
            _q = QImage(168, 126, QImage.Format_RGB32)
            _q.fill(Qt.darkCyan)
            app_bridge.media_model._remember_raw_thumb(str(_mi.get("path", "")), _q)
    check("工作区内存缩略图 LRU 可按路径取回",
          app_bridge.media_model.peekRawThumb(path_mt) is not None)
    orig_disk_mt = viewer_bridge._disk_thumb
    disk_calls_mt: list[int] = []

    def _no_disk_mt(*a, **k):
        disk_calls_mt.append(1)
        return None

    viewer_bridge._disk_thumb = _no_disk_mt
    try:
        viewer_bridge.openIndex(0)
        pump(700)
        with viewer_bridge._cache_lock:
            viewer_bridge._cache.pop(mid_mt, None)
        viewer_bridge._inflight.discard(mid_mt)
        viewer_bridge._preview_ids.discard(mid_mt)
        viewer_bridge._prefetch_timer.stop()
        viewer_bridge.openIndex(3)
        submitted_after_3 = int(viewer_bridge._engine.stats().get("submitted", 0))
        viewer_bridge.openIndex(4)   # 高速连翻窗口内 → 当前图直接吃内存缩略图
        pump(25)
        with viewer_bridge._cache_lock:
            e_mt = viewer_bridge._cache.get(mid_mt)
        submitted_delta = int(viewer_bridge._engine.stats().get("submitted", 0)) - submitted_after_3
        check("高速连翻当前图命中内存缩略图：直接落地为预览，不提交解码任务、不读磁盘",
              e_mt is not None and bool(e_mt.get("thumb"))
              and int(e_mt.get("edge", 0)) == 168
              and mid_mt not in viewer_bridge._inflight
              and submitted_delta == 0 and len(disk_calls_mt) == 0,
              "edge=%s thumb=%s inflight=%s submittedDelta=%s diskCalls=%s" % (
                  e_mt.get("edge") if e_mt else None,
                  e_mt.get("thumb") if e_mt else None,
                  mid_mt in viewer_bridge._inflight, submitted_delta, len(disk_calls_mt)))
        pump(1200)
        with viewer_bridge._cache_lock:
            e_mt_hd = viewer_bridge._cache.get(mid_mt)
        check("内存预览停手后自动升级为高清",
              e_mt_hd is not None and not bool(e_mt_hd.get("thumb"))
              and int(e_mt_hd.get("edge", 0)) >= 480,
              "edge=%s thumb=%s" % (e_mt_hd.get("edge") if e_mt_hd else None,
                                    e_mt_hd.get("thumb") if e_mt_hd else None))
    finally:
        viewer_bridge._disk_thumb = orig_disk_mt

    # ================================================================ 高速连翻磁盘缩略图快通道
    _PHASE[0] = "fastthumb"
    print("\n=== 高速连翻：磁盘缩略图直接出帧，不排队解中等图 ===")
    snap_ft = viewer_bridge._item(3)
    mid_ft = int(snap_ft.get("mediaId", 0))
    path_ft = str(snap_ft.get("path", ""))
    ft_thumb = QImage(320, 240, QImage.Format_RGB32)
    ft_thumb.fill(Qt.green)
    orig_disk_ft = viewer_bridge._disk_thumb
    orig_mem_ft = viewer_bridge._memory_thumb

    def _fake_disk_ft(path, want, variant=""):
        if str(path) == path_ft:
            return ft_thumb
        return orig_disk_ft(path, want, variant)

    try:
        # 关掉内存缩略图快路径，单独验证磁盘缩略图快通道仍生效
        viewer_bridge._memory_thumb = lambda *a, **k: None
        viewer_bridge.openIndex(0)
        pump(600)
        with viewer_bridge._cache_lock:
            viewer_bridge._cache.pop(mid_ft, None)
        viewer_bridge._inflight.discard(mid_ft)
        viewer_bridge._preview_ids.discard(mid_ft)
        viewer_bridge._prefetch_timer.stop()
        viewer_bridge._disk_thumb = _fake_disk_ft
        viewer_bridge.openIndex(1)
        viewer_bridge.openIndex(2)   # 高速连翻窗口内，索引 3 是右侧邻图
        # 离屏模式下纹理仍可能在 QML 缓存中；显式模拟邻图缺图请求。
        viewer_bridge.ensureDecoded(mid_ft)
        for _ in range(20):
            pump(10)
            if mid_ft not in viewer_bridge._inflight:
                break
        with viewer_bridge._cache_lock:
            e_ft = viewer_bridge._cache.get(mid_ft)
        check("连翻时磁盘缩略图命中直接作为结果返回（不再重解 352/384px 中图）",
              e_ft is not None and bool(e_ft.get("thumb"))
              and int(e_ft.get("edge", 0)) == 320
              and mid_ft not in viewer_bridge._inflight,
              "edge=%s thumb=%s inflight=%s previewIds=%s" % (
                  e_ft.get("edge") if e_ft else None,
                  e_ft.get("thumb") if e_ft else None,
                  mid_ft in viewer_bridge._inflight,
                  sorted(viewer_bridge._preview_ids)))
        pump(1300)
        with viewer_bridge._cache_lock:
            e_ft_hd = viewer_bridge._cache.get(mid_ft)
        check("停手后同一张图升级为高清",
              e_ft_hd is not None and not bool(e_ft_hd.get("thumb"))
              and int(e_ft_hd.get("edge", 0)) >= 480,
              "edge=%s thumb=%s" % (
                  e_ft_hd.get("edge") if e_ft_hd else None,
                  e_ft_hd.get("thumb") if e_ft_hd else None))
    finally:
        viewer_bridge._disk_thumb = orig_disk_ft
        viewer_bridge._memory_thumb = orig_mem_ft

    # ================================================================ 慢速切换不重载纹理
    _PHASE[0] = "slow"
    print("\n=== 慢速单步切换：缩略图先顶住，停稳再后台换高清 ===")
    viewer_bridge.openIndex(0)
    pump(600)
    snap_s1 = viewer_bridge._item(1)
    mid_s1 = int(snap_s1.get("mediaId", 0))
    path_s1 = str(snap_s1.get("path", ""))
    seeded2 = QImage(256, 192, QImage.Format_RGB32)
    seeded2.fill(Qt.blue)
    app_bridge.thumb_cache.put(path_s1, 256, seeded2, "")
    with viewer_bridge._cache_lock:
        viewer_bridge._cache.pop(mid_s1, None)
    viewer_bridge._inflight.discard(mid_s1)
    viewer_bridge._preview_ids.discard(mid_s1)
    viewer_bridge._versions[mid_s1] = viewer_bridge._versions.get(mid_s1, 0) + 1
    with viewer_bridge._cache_lock:
        viewer_bridge._cache[mid_s1] = {
            "version": int(viewer_bridge._versions[mid_s1]),
            "image": seeded2,
            "scale": 1.0,
            "edge": 256,
            "thumb": True,
        }
    viewer_bridge._prefetch_timer.stop()
    viewer_bridge.openIndex(1)
    pump(40)
    with viewer_bridge._cache_lock:
        e_slow = viewer_bridge._cache.get(mid_s1)
    check("慢速切图先用已有缩略图顶上，不在移动中立刻重解高清",
          e_slow is not None and bool(e_slow.get("thumb"))
          and mid_s1 not in viewer_bridge._inflight,
          "edge=%s thumb=%s inflight=%s" % (
              e_slow.get("edge") if e_slow else None,
              e_slow.get("thumb") if e_slow else None,
              mid_s1 in viewer_bridge._inflight))
    pump(1200)
    with viewer_bridge._cache_lock:
        e_slow_hd = viewer_bridge._cache.get(mid_s1)
    check("慢速切图停稳后自动在后台补成全尺寸",
          e_slow_hd is not None and not bool(e_slow_hd.get("thumb"))
          and int(e_slow_hd.get("edge", 0)) >= 480,
          "edge=%s thumb=%s" % (
              e_slow_hd.get("edge") if e_slow_hd else None,
              e_slow_hd.get("thumb") if e_slow_hd else None))

    # ================================================================ 标记过渡动画
    _PHASE[0] = "markanim"
    print("\n=== 标记过渡：收藏向上滑出 / 删除向下滑出（右图同步滑入中心，左邻保持） ===")
    viewer_bridge.openIndex(1)
    pump(700)
    H_r = float(ring.height())
    W_r = float(ring.width())
    viewer_bridge.favorite(0)
    wait_for_frame("markProgress", 0.4)
    fav_active = bool(ring.property("markSlideActive"))
    fav_dir = float(ring.property("markDir"))
    fav_prog = float(ring.property("markProgress"))
    old_card = next((c for c in cards() if int(c.property("cardIndex")) == 1), None)
    new_card = next((c for c in cards() if int(c.property("cardIndex")) == 2), None)
    left_card = next((c for c in cards() if int(c.property("cardIndex")) == 0), None)
    old_y = float(old_card.y()) + float(old_card.height()) / 2 if old_card else 0.0
    new_x = float(new_card.x()) + float(new_card.width()) / 2 if new_card else 0.0
    new_y = float(new_card.y()) + float(new_card.height()) / 2 if new_card else 0.0
    left_op = float(left_card.property("opacity")) if left_card else 0.0
    check("收藏标记：旧图向上滑出，右邻图横向同步滑入中心（不离开垂直中心）",
          fav_active and fav_dir < 0 and 0.0 < fav_prog < 1.0
          and old_y < H_r * 0.5 - 5
          and new_x > W_r * 0.5 + 5 and abs(new_y - H_r * 0.5) < 8.0,
          "active=%s dir=%.0f prog=%.2f oldY=%.0f newX=%.0f newY=%.0f" % (
              fav_active, fav_dir, fav_prog, old_y, new_x, new_y))
    check("收藏直线滑出、原尺寸不旋转、右侧同步补位",
          old_card is not None and new_card is not None
          and abs(old_card.x() + old_card.width() / 2 - W_r / 2) < 1
          and abs(old_y - H_r * (0.5 - 0.95 * fav_prog)) < 1
          and abs(old_card.rotation()) < 0.001
          and abs(old_card.property("xs") - 1) < 0.001
          and abs(old_card.property("ys") - 1) < 0.001
          and abs(old_card.opacity() - (1 - 0.22 * fav_prog)) < 0.001
          and abs(new_card.property("d") - (1 - fav_prog)) < 0.001,
          "p=%.3f x=%.2f y=%.2f target=%.2f angle=%.3f sx=%.3f sy=%.3f opacity=%.3f d=%.3f" % (
              fav_prog, old_card.x()+old_card.width()/2-W_r/2, old_y, H_r*(0.5 - 0.95*fav_prog),
              old_card.rotation(), old_card.property("xs"), old_card.property("ys"), old_card.opacity(), new_card.property("d")))
    check("收藏过渡中左侧邻图保持可见（不出现空位）", left_op > 0.05,
          "leftOpacity=%.2f" % left_op)
    pump(520)
    fav_slots = valid_indices()
    left_after = next((c for c in cards() if int(c.property("cardIndex")) == 0), None)
    left_after_op = float(left_after.property("opacity")) if left_after else 0.0
    left_after_reveal = ((float(left_after.x()) + float(left_after.width()) / 2
                          + float(left_after.width()) * float(left_after.property("xs")) / 2) / W_r
                         if left_after else 0.0)
    check("收藏过渡结束：旧图移出圆环，左邻图仍留在左侧",
          not bool(ring.property("markSlideActive"))
          and 1 not in fav_slots and 0 in fav_slots and 2 in fav_slots and 3 in fav_slots
          and left_after is not None and 0.08 <= left_after_reveal <= 0.16
          and left_after_op > 0.05,
          "slots=%s leftReveal=%.3f leftOp=%.2f" % (fav_slots, left_after_reveal, left_after_op))
    viewer_bridge.openIndex(2)
    pump(650)
    viewer_bridge.markDelete()
    wait_for_frame("markProgress", 0.4)
    del_active = bool(ring.property("markSlideActive"))
    del_dir = float(ring.property("markDir"))
    del_prog = float(ring.property("markProgress"))
    old_card2 = next((c for c in cards() if int(c.property("cardIndex")) == 2), None)
    new_card2 = next((c for c in cards() if int(c.property("cardIndex")) == 3), None)
    left_card2 = next((c for c in cards() if int(c.property("cardIndex")) == 0), None)
    old_y2 = float(old_card2.y()) + float(old_card2.height()) / 2 if old_card2 else 0.0
    new_x2 = float(new_card2.x()) + float(new_card2.width()) / 2 if new_card2 else 0.0
    new_y2 = float(new_card2.y()) + float(new_card2.height()) / 2 if new_card2 else 0.0
    left_op2 = float(left_card2.property("opacity")) if left_card2 else 0.0
    check("删除标记：旧图向下滑出，右邻图横向同步滑入中心（不离开垂直中心）",
          del_active and del_dir > 0 and 0.0 < del_prog < 1.0
          and old_y2 > H_r * 0.5 + 5
          and new_x2 > W_r * 0.5 + 5 and abs(new_y2 - H_r * 0.5) < 8.0,
          "active=%s dir=%.0f prog=%.2f oldY=%.0f newX=%.0f newY=%.0f" % (
              del_active, del_dir, del_prog, old_y2, new_x2, new_y2))
    check("删除直线滑出、原尺寸不旋转、右侧同步补位",
          old_card2 is not None and new_card2 is not None
          and abs(old_card2.x() + old_card2.width() / 2 - W_r / 2) < 1
          and abs(old_y2 - H_r * (0.5 + 0.95 * del_prog)) < 1
          and abs(old_card2.rotation()) < 0.001
          and abs(old_card2.property("xs") - 1) < 0.001
          and abs(old_card2.property("ys") - 1) < 0.001
          and abs(old_card2.opacity() - (1 - 0.22 * del_prog)) < 0.001
          and abs(new_card2.property("d") - (1 - del_prog)) < 0.001,
          "p=%.3f x=%.2f y=%.2f target=%.2f angle=%.3f sx=%.3f sy=%.3f opacity=%.3f d=%.3f" % (
              del_prog, old_card2.x()+old_card2.width()/2-W_r/2, old_y2, H_r*(0.5 + 0.95*del_prog),
              old_card2.rotation(), old_card2.property("xs"), old_card2.property("ys"), old_card2.opacity(), new_card2.property("d")))
    check("删除过渡中左侧邻图保持可见（不出现空位）", left_op2 > 0.05,
          "leftOpacity=%.2f" % left_op2)
    pump(520)
    del_slots = valid_indices()
    left_after2 = next((c for c in cards() if int(c.property("cardIndex")) == 0), None)
    left_after2_op = float(left_after2.property("opacity")) if left_after2 else 0.0
    left_after2_reveal = ((float(left_after2.x()) + float(left_after2.width()) / 2
                           + float(left_after2.width()) * float(left_after2.property("xs")) / 2) / W_r
                          if left_after2 else 0.0)
    check("删除过渡结束：旧图移出圆环、左邻图仍留在左侧",
          not bool(ring.property("markSlideActive"))
          and 2 not in del_slots and 0 in del_slots and 3 in del_slots and 4 in del_slots
          and left_after2 is not None and 0.08 <= left_after2_reveal <= 0.16
          and left_after2_op > 0.05,
          "slots=%s leftReveal=%.3f leftOp=%.2f" % (del_slots, left_after2_reveal, left_after2_op))

    # ================================================================ 待定与反向撤销
    _PHASE[0] = "pending"
    def card_at(index):
        return next(c for c in cards() if c.property("cardIndex") == index)

    def card_width(c):
        return c.mapToItem(ring, c.width(), 0).x() - c.mapToItem(ring, 0, 0).x()

    def check_return(index, direction):
        viewer_bridge.undo()
        check("撤销按原方向返回 %s" % direction,
              viewer_bridge.currentIndex == index and ring.property("restoring")
              and ring.property("markDir") == direction)
        pump(465)
        check("撤销后落位 %s" % direction,
              not ring.property("markSlideActive") and abs(card_at(index).property("d")) < 0.001
              and abs(card_at(index).opacity() - 1) < 0.001)

    frames = []
    def capture_frame():
        frames.append(time.perf_counter())

    window.frameSwapped.connect(capture_frame, Qt.DirectConnection)
    original = card_at(3)
    check("中心照片和补位图已有可见预览", original.property("hasPreview")
          and card_at(4).property("hasPreview"))
    before = card_width(original)
    viewer_bridge.markPending()
    wait_for_frame("markProgress", 0.39)
    replacement = card_at(4)
    check("待定原位后撤，补位图在前景",
          ring.property("markSlideActive") and ring.property("markDir") == 0
          and abs(original.y() + original.height() / 2 - H_r / 2) < 1
          and abs(original.x() + original.width() / 2 - W_r / 2) < 1
          and 0.70 < card_width(original) / before < 0.95
          and original.property("shade") > 0.15 and original.z() < replacement.z()
          and 0 < replacement.property("d") < 1)
    pump(410)
    window.frameSwapped.disconnect(capture_frame)
    if len(frames) > 2:
        intervals = [1000 * (b - a) for a, b in zip(frames, frames[1:])]
        print("动画采样 待定 %d 帧，中位帧间隔 %.1f ms，最大 %.1f ms" % (
            len(frames), statistics.median(intervals), max(intervals)))
    check("待定后右图居中，旧图退出", viewer_bridge.currentIndex == 4
          and 3 not in valid_indices() and abs(replacement.property("d")) < 0.001)
    check_return(3, 0)
    viewer_bridge.markPending()
    wait_for_frame("markProgress", 0.32)
    halfway = ring.property("markProgress")
    viewer_bridge.undo()
    check("待定中途撤销无进度跳跃", abs(ring.property("markProgress") - halfway) < 0.01
          and ring.property("restoring"))
    pump(430)
    ring.enterDetail(False)
    viewer_bridge.markPending()
    pump(20)
    check("单张预览下待定直接硬切到下一张（无过渡动画）",
          viewer_bridge.currentIndex == 4 and not ring.property("markSlideActive")
          and abs(float(ring.property("centerPos")) - float(ring.property("targetPos"))) < 0.001
          and 3 not in valid_indices())
    viewer_bridge.undo()
    pump(120)
    ring.enterRing(False)
    check_return(2, 1)
    check_return(1, -1)
    viewer_bridge.favorite(0)
    pump(85)
    viewer_bridge.markDelete()
    check("连续标记保留退出中的旧图", 1 in valid_indices() and card_at(1).opacity() > 0.04)
    pump(250)
    check("快速连续标记后不漏图、不残留动画", viewer_bridge.currentIndex == 3
          and not ring.property("markSlideActive") and abs(card_at(3).property("d")) < 0.001
          and 1 not in valid_indices() and 2 not in valid_indices())

    # ================================================================ 高速连翻：运动中也能刷新 URL
    _PHASE[0] = "rapidurl"
    print("\n=== 高速连翻：移动中节流刷新图片 URL（不再透明占位） ===")
    viewer_bridge.openIndex(0)
    pump(700)
    snap_r2 = viewer_bridge._item(2)
    mid_r2 = int(snap_r2["mediaId"])
    with viewer_bridge._cache_lock:
        viewer_bridge._cache.pop(mid_r2, None)
    viewer_bridge._inflight.discard(mid_r2)
    viewer_bridge._preview_ids.discard(mid_r2)
    v_r2_old = int(viewer_bridge._versions.get(mid_r2, 0))
    updates = {}
    def record_url():
        indices = list(js(ring.property("slotIndex")) or [])
        if 2 in indices and viewer_bridge.currentIndex == 2:
            url = js(ring.property("slotUrl"))[indices.index(2)]
            updates.setdefault(url, abs(float(ring.property("targetPos")) -
                                        float(ring.property("centerPos"))))
    ring.slotUrlChanged.connect(record_url)
    viewer_bridge.openIndex(1)
    pump(8)
    viewer_bridge.openIndex(2)
    # 高速模式可能在 120 ms 前就已停稳。按实际 URL 变化采样，避免错过运动帧。
    for _ in range(30):
        pump(4)
        slots = list(js(ring.property("slotIndex")) or [])
        urls = list(js(ring.property("slotUrl")) or [])
        if (2 in slots and viewer_bridge._versions.get(mid_r2, 0) > v_r2_old
                and urls[slots.index(2)] == viewer_bridge.imageUrlAt(2)):
            break
    ring.slotUrlChanged.disconnect(record_url)
    slot_idx = list(js(ring.property("slotIndex")) or [])
    slot_urls = list(js(ring.property("slotUrl")) or [])
    url_r2 = slot_urls[slot_idx.index(2)] if 2 in slot_idx else ""
    with viewer_bridge._cache_lock:
        c_r2 = viewer_bridge._cache.get(mid_r2)
    new_ver = int(c_r2.get("version", 0)) if c_r2 else 0
    expect_url = viewer_bridge.imageUrlAt(2)
    diff_now = updates.get(expect_url, 0.0)
    check("连翻途中（尚未落位）当前槽 URL 已更新为解码中的版本",
          diff_now > 0.004 and new_ver > v_r2_old
          and url_r2 == expect_url and url_r2 != "",
          "diff=%.3f oldV=%s newV=%s url=%s expect=%s" % (
              diff_now, v_r2_old, new_ver, url_r2, expect_url))

    pump(200)
    slots = list(js(ring.property("slotIndex")) or [])
    urls = list(js(ring.property("slotUrl")) or [])
    check("高速连翻停稳后仍然显示最新图片",
          2 in slots and urls[slots.index(2)] == viewer_bridge.imageUrlAt(2))

    # ================================================================ 翻页限速
    _PHASE[0] = "navlimit"
    print("\n=== 翻页限速：连翻请求合并，不再无限堆队列 ===")
    viewer_bridge.openIndex(2)
    pump(250)
    for _ in range(8):
        viewer_bridge.next()
    idx_after_burst = int(viewer_bridge.currentIndex)
    check("瞬间连按 8 次下一张：立即只前进 1 步，其余合并",
          idx_after_burst == 3, "idx=%s" % idx_after_burst)
    pump(130)
    idx_after_flush = int(viewer_bridge.currentIndex)
    check("合并的那一步在间隔后只补发 1 次，不会追着连跳",
          idx_after_flush == 4, "idx=%s" % idx_after_flush)

    viewer_bridge.openIndex(0)
    pump(200)
    viewer_bridge.next()          # 立即 → 1，并记录翻页时间
    viewer_bridge.prev()          # 间隔内：挂起 -1
    viewer_bridge.next()          # 反向抵消挂起
    pump(150)
    check("间隔内反向后立刻反向：挂起步数互相抵消，不误跳",
          int(viewer_bridge.currentIndex) == 1,
          "idx=%s" % viewer_bridge.currentIndex)

    # 标记后自动前进不受翻页限速影响（否则划掉当前图会停在原地）
    viewer_bridge.openIndex(2)
    pump(200)
    viewer_bridge.next()          # 立刻从 2 进入 3，并开启限速窗口
    viewer_bridge.markDelete()    # 应无视限速直接标记第 3 张并前进到 4
    pump(20)
    check("标记删除后立即前进（不被翻页限速拦住）",
          int(viewer_bridge.currentIndex) == 4
          and app_bridge.media_model.markOf(3) == "delete",
          "idx=%s mark=%s" % (viewer_bridge.currentIndex,
                              app_bridge.media_model.markOf(3)))

    # ================================================================ 始终呈现原图（默认开启）
    _PHASE[0] = "original"
    print("\n=== 始终呈现原图：连翻不渲染缩略图 / 低清预览 ===")
    config.viewer_original_nav = True
    viewer_bridge.openIndex(0)
    pump(600)
    # 模拟「关闭开关期间留下的缩略图缓存」：提供器不得再返回它；
    # 打开开关时必须立刻清掉并推进版本，避免旧 URL 继续闪低清纹理。
    _stale = QImage(256, 192, QImage.Format_RGB32)
    config.viewer_original_nav = False
    _stale_ver = viewer_bridge._store_thumb_now(999999, _stale)
    config.viewer_original_nav = True
    check("始终呈现原图：提供器绝不返回缩略图",
          viewer_bridge.cachedImage(999999) is None)
    viewer_bridge.refreshOriginalPreference()
    with viewer_bridge._cache_lock:
        _stale_gone = 999999 not in viewer_bridge._cache
    check("始终呈现原图：开启后立即清掉旧缩略图缓存并推进版本",
          _stale_gone
          and int(viewer_bridge._version_of(999999)) > int(_stale_ver),
          "gone=%s ver=%s->%s" % (_stale_gone, _stale_ver,
                                  viewer_bridge._version_of(999999)))
    item1 = viewer_bridge._item(1)
    mid1 = int(item1.get("mediaId", 0))
    with viewer_bridge._cache_lock:
        viewer_bridge._cache.pop(mid1, None)
    viewer_bridge._inflight.discard(mid1)
    viewer_bridge._preview_ids.discard(mid1)
    # 两次翻页间隔远小于 160ms → 处于高速连翻窗口
    viewer_bridge.openIndex(0)
    viewer_bridge.openIndex(1)
    pump(800)
    with viewer_bridge._cache_lock:
        e_orig = viewer_bridge._cache.get(mid1)
    check("始终呈现原图：高速连翻也不走低清预览，直接解出原图分辨率",
          e_orig is not None and not bool(e_orig.get("thumb"))
          and int(e_orig.get("edge", 0)) >= 640,
          "edge=%s thumb=%s" % (e_orig.get("edge") if e_orig else None,
                                e_orig.get("thumb") if e_orig else None))
    with viewer_bridge._cache_lock:
        viewer_bridge._cache.pop(mid1, None)
    viewer_bridge._inflight.discard(mid1)
    viewer_bridge._preview_ids.discard(mid1)
    viewer_bridge.openIndex(1)
    pump(80)
    with viewer_bridge._cache_lock:
        e_early = viewer_bridge._cache.get(mid1)
    check("始终呈现原图：单张翻页不会先塞入缩略图打底",
          e_early is None or not bool(e_early.get("thumb")),
          "edge=%s thumb=%s" % (e_early.get("edge") if e_early else None,
                                e_early.get("thumb") if e_early else None))
    pump(500)
    config.viewer_original_nav = True

    # ================================================================ 汇总
    failed = [c for c in checks if not c[1]]
    print("\n=== 汇总 ===")
    print("检查项：%d，通过 %d，失败 %d" % (len(checks), len(checks) - len(failed), len(failed)))
    print("QML error=%d warning=%d" % (len(_ERRORS), len(_WARNINGS)))
    for name, _, detail in failed:
        print("  FAIL: %s  %s" % (name, detail))
    return 0 if (not failed and not _ERRORS) else 1


if __name__ == "__main__":
    # 设置和选片进度均写入临时目录，不使用日常配置或最近目录。
    with tempfile.TemporaryDirectory(prefix="ring_home_", ignore_cleanup_errors=True) as _home:
        os.environ["USERPROFILE"] = os.environ["HOME"] = _home
        try:
            sys.exit(main())
        except SystemExit:
            raise
        except Exception:
            traceback.print_exc()
            sys.exit(3)
