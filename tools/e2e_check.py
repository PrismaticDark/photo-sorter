#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""端到端功能自检：offscreen 模式下走完统一模式与设置内 AI 配置的完整交互链路。

覆盖流程
--------
1. 加载 Main.qml（验证无 QML 错误与警告）
2. 扫描临时目录 → canvasModel 出节点 + 统一工作区加载
3. 从工作区进入查看器 → viewerBridge 自动打开第 0 张
4. 下一张 / 标记删除 / 收藏 / 撤销
5. 走完最后一张 → 自动进入核对清单
6. 打开独立设置弹窗 → 切换主题 / 外观模式 / 6 个分栏（含「AI 审片」）
7. 在设置「AI 审片」分栏内测试配置读写与磁盘持久化
8. 统一工作区 AI 原地筛选、排序、回收站复选框与列表视图渲染

用法：
    python tools/e2e_check.py
"""
from __future__ import annotations

import os
import shutil
import sys
import tempfile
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
    QPoint,
    QTimer,
    QUrl,
    Qt,
    QtMsgType,
    qInstallMessageHandler,
)
from PySide6.QtTest import QTest  # noqa: E402
from PySide6.QtGui import QGuiApplication  # noqa: E402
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


def pump(ms: int = 300) -> None:
    """跑一小段事件循环，让异步信号与绑定落地。"""
    loop = QEventLoop()
    QTimer.singleShot(ms, loop.quit)
    loop.exec()


def make_images(folder: Path, count: int = 4) -> list[str]:
    """生成若干张不同颜色的测试图。"""
    from PIL import Image

    folder.mkdir(parents=True, exist_ok=True)
    paths = []
    colors = [(200, 90, 90), (90, 180, 120), (80, 120, 220), (230, 200, 80)]
    for i in range(count):
        p = folder / ("test_%02d.jpg" % i)
        img = Image.new("RGB", (640, 480), colors[i % len(colors)])
        img.save(p, "JPEG", quality=90)
        paths.append(str(p))
    return paths


def find_child(root: QObject, keyword: str) -> QObject | None:
    for child in root.findChildren(QObject):
        try:
            name = child.metaObject().className()
        except Exception:
            continue
        if keyword in name:
            return child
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
    from app.bridge.viewer_bridge import ViewerBridge
    from app.core.config import DEFAULT_DOCK_BUTTONS

    _ai_tmp = Path(tempfile.mkdtemp(prefix="e2e_ai_"))
    _ab.CONFIGS_FILE = _ai_tmp / "ai_configs.json"
    _ab.RESULTS_FILE = _ai_tmp / "ai_review.json"
    _ab.REJECT_LOG_FILE = _ai_tmp / "ai_reject_log.json"

    app_bridge = AppBridge()
    config = app_bridge.config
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

    # ---------------------------------------------------------------- 1. 加载
    _PHASE[0] = "load"
    print("\n=== 1. 加载 Main.qml ===")
    try:
        engine.load(QUrl.fromLocalFile(str(QML_DIR / "Main.qml")))
    except Exception:
        traceback.print_exc()
        return 3
    roots = engine.rootObjects()
    check("Main.qml 加载成功", bool(roots))
    if not roots:
        return 4
    window = roots[0]
    app_bridge.attachWindow(window)
    settings_bridge.attachWindow(window)
    pump(400)

    main_content = find_child(window, "MainContent")
    check("找到 MainContent 实例", main_content is not None)
    if main_content is None:
        return 5

    # 确认旧的独立 AiReviewView 与 aiReview 工具坞入口已彻底移除
    check("已移除独立 AiReviewView（融合模式）", find_child(window, "AiReviewView") is None)
    dock_actions = [str(a.get("id")) for a in (settings_bridge.dockActions or [])]
    check("工具坞已移除冗余 aiReview 项", "aiReview" not in dock_actions, str(dock_actions))
    check("默认工具坞不含 aiReview", "aiReview" not in list(DEFAULT_DOCK_BUTTONS))

    # ---------------------------------------------------------------- 2. 扫描
    _PHASE[0] = "scan"
    print("\n=== 2. 扫描目录与工作区 ===")
    tmp = Path(tempfile.mkdtemp(prefix="e2e_imgs_"))
    files = make_images(tmp, 4)
    app_bridge.openWorkspace(str(tmp))
    QMetaObject.invokeMethod(main_content, "setScreen",
                             Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    for _ in range(40):
        pump(100)
        if app_bridge.canvas_model.count > 0 and app_bridge.media_model.count >= 4:
            break
    check("canvasModel 扫出节点", app_bridge.canvas_model.count > 0)
    check("mediaModel 加载 4 张图片", app_bridge.media_model.count == 4,
          "count=%d" % app_bridge.media_model.count)
    check("scanBusy 已复位", app_bridge.scanBusy is False)

    pump(450)
    ws = find_child(window, "WorkspaceView")
    grid = find_by_object_name(ws, "gridView")
    cw, ch = ws.property("cellW"), ws.property("cellH")

    def point(col):
        return grid.mapToScene(QPoint(int(cw * (col + 0.5)), int(ch / 2))).toPoint()

    def visual_items(item):
        for child in item.childItems():
            if child.isVisible():
                yield child
                yield from visual_items(child)

    def click_button(label):
        for obj in visual_items(window.contentItem()):
            if (obj.property("visible") and str(obj.property("text")).startswith(label)
                    and "GlassButton" in obj.metaObject().className()):
                pos = obj.mapToScene(QPoint(int(obj.width()/2), int(obj.height()/2)))
                QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, pos.toPoint())
                pump(80)
                return
        raise AssertionError("找不到按钮 " + label)

    def invoke(obj, method, *args):
        return QMetaObject.invokeMethod(obj, method, Qt.DirectConnection,
                                        *(Q_ARG("QVariant", arg) for arg in args))

    mm = app_bridge.media_model
    invoke(ws, "selectAll")
    search = find_by_object_name(ws, "workspaceSearch")
    search.setProperty("text", "test_01")
    pump(150)
    check("搜索只保留可见选项", ws.property("selectionCount") == 1)
    invoke(ws, "batchMark", "pending")
    check("搜索后批量标记不影响被隐藏的照片",
          [mm.markOf(i) for i in range(4)] == ["", "pending", "", ""])
    mm.setMarks(list(range(4)), "")
    search.setProperty("text", "")
    pump(150)
    invoke(ws, "selectOne", 1, False)
    invoke(ws, "applySortChoice", 0, 0)
    pump(150)
    invoke(ws, "selectRange", 3)
    check("降序排序后 Shift 仍以原照片为起点", ws.property("selectionCount") == 2)
    invoke(ws, "applySortChoice", 0, 1)
    pump(150)
    invoke(ws, "selectOne", 0, False)
    click_button("标记收藏")
    invoke(ws, "clearSelection")
    check("清除选择同时收起收藏分类", not ws.property("favPickerVisible"))
    ws.setProperty("favPickerVisible", False)
    invoke(ws, "selectOne", 0, False)
    invoke(ws, "selectOne", 1, True)
    mm.setMark(0, "pending")
    invoke(ws, "batchMark", "delete")
    QTest.keyClick(window, Qt.Key_Z, Qt.ControlModifier)
    pump(100)
    check("Ctrl+Z 一次撤销整批并恢复每张照片先前的状态",
          mm.markOf(0) == "pending" and mm.markOf(1) == "")
    mm.setMarks([0, 1], "")
    invoke(ws, "clearSelection")
    invoke(ws, "selectOne", 1, False)
    QTest.keyClick(window, Qt.Key_Escape)
    pump(100)
    check("Esc 优先清除选择", ws.property("selectionCount") == 0)
    invoke(ws, "clearSelection")

    invoke(ws, "applySortChoice", 1, 1)
    pump(100)
    original_size = mm.get(0)["size"]
    mm._on_meta(0, {"size": 10000000}, mm._generation)
    pump(450)
    check("后台补齐大小后自动按大小重排",
          ws.property("items").toVariant()[-1]["mediaId"] == mm.get(0)["mediaId"])
    mm._on_meta(0, {"size": original_size}, mm._generation)
    invoke(ws, "applySortChoice", 0, 1)
    pump(150)
    invoke(ws, "selectOne", 0, False)
    invoke(main_content, "openSettings", "appearance")
    pump(400)
    QTest.keyClick(window, Qt.Key_Delete)
    pump(100)
    check("设置弹窗拦截底层删除快捷键", not mm.markOf(0))
    invoke(main_content, "closeSettings")
    pump(350)
    invoke(ws, "clearSelection")
    mm.setMark(0, "")

    for start, stop, expected in [(point(0), point(2), 3),
                                  (grid.mapToScene(QPoint(1, int(ch / 2))).toPoint(), point(1), 2)]:
        QTest.mousePress(window, Qt.LeftButton, Qt.NoModifier, start)
        pump(850)
        QTest.mouseMove(window, stop, 20)
        pump(50)
        during = ws.property("selectionCount")
        QTest.mouseRelease(window, Qt.LeftButton, Qt.NoModifier, stop)
        pump(80)
        check("长按框选松手保留 %d 张" % expected,
              during == expected == ws.property("selectionCount"))

    category = settings_bridge.categoryList[0]
    for label, state in [("标记待删除", "delete"), ("待定", "pending"),
                         ("标记收藏", "fav:" + category["id"]), ("取消标记", "")]:
        click_button(label)
        if label == "标记收藏":
            click_button(category["name"])
        cells = [c for c in grid.property("contentItem").childItems() if c.property("isSelected")]
        check("工作区角标即时更新 " + label, len(cells) == 2 and all(
            c.property("markState") == state and
            find_by_object_name(c, "markBadge").isVisible() == bool(state) for c in cells))
    click_button("清除选择")
    QTest.mouseClick(window, Qt.LeftButton, Qt.NoModifier, point(0))
    QTest.mouseDClick(window, Qt.LeftButton, Qt.NoModifier, point(0))
    pump(350)
    check("网格双击仍可打开照片", main_content.property("screen") == "viewer")
    QMetaObject.invokeMethod(main_content, "setScreen", Qt.DirectConnection, Q_ARG("QVariant", "canvas"))
    pump(350)

    # ---------------------------------------------------------------- 3. 查看器
    _PHASE[0] = "viewer"
    print("\n=== 3. 进入查看器与标记交互 ===")
    QMetaObject.invokeMethod(main_content, "openFolderInViewer",
                             Qt.QueuedConnection,
                             Q_ARG("QVariant", str(tmp)))
    for _ in range(30):
        pump(100)
        if viewer_bridge.currentIndex >= 0:
            break
    check("自动打开第 0 张", viewer_bridge.currentIndex == 0)
    cur = viewer_bridge.current or {}
    check("current.name 正确", str(cur.get("name", "")) == "test_00.jpg")

    pump(450)
    viewer = find_child(window, "ViewerView")
    ring = find_by_object_name(viewer, "viewerRing")
    QMetaObject.invokeMethod(viewer, "startComparison", Qt.DirectConnection)
    pump(400)
    left = find_by_object_name(viewer, "referencePane")
    right = find_by_object_name(viewer, "zoomPane")
    ring.setProperty("zoomScale", 2.0)
    viewer_bridge.openIndex(2)
    pump(400)
    check("双图缩放换图时左右独立裁剪、圆环隐藏",
          left.isVisible() and right.isVisible() and not ring.isVisible()
          and left.clip() and right.clip() and left.x() + left.width() < right.x()
          and left.property("mid") == app_bridge.media_model.get(0)["mediaId"]
          and right.property("mid") == viewer_bridge.currentMediaId
          and left.property("zoom") == right.property("zoom") == 2.0)
    frame = window.grabWindow()
    a = frame.pixelColor(frame.width() // 4, frame.height() // 2)
    c = frame.pixelColor(3 * frame.width() // 4, frame.height() // 2)
    check("对比截图左侧为固定红图、右侧为当前蓝图",
          a.red() > a.blue() + 60 and c.blue() > c.red() + 60)
    QTest.keyClick(window, Qt.Key_Escape)
    pump(100)
    check("对比 Esc 先复位缩放", viewer.property("comparing") and ring.property("zoomScale") == 1)
    QTest.keyClick(window, Qt.Key_Escape)
    pump(100)
    check("第二次 Esc 退出对比并保留当前图", not viewer.property("comparing")
          and ring.isVisible() and viewer_bridge.currentIndex == 2)
    invoke(viewer, "action", "strip")
    pump(100)
    jump = find_by_object_name(window, "jumpToNumber")
    jump.forceActiveFocus()
    jump.setProperty("text", "1")
    QTest.keyClick(window, Qt.Key_Escape)
    pump(100)
    check("时间轴输入时 Esc 放弃跳转并恢复快捷键",
          not jump.hasActiveFocus() and jump.property("text") == "3"
          and viewer_bridge.currentIndex == 2)
    viewer.forceActiveFocus()
    invoke(viewer, "action", "strip")
    QMetaObject.invokeMethod(viewer, "action", Qt.DirectConnection, Q_ARG("QVariant", "ring"))
    viewer_bridge.openIndex(0)
    pump(500)
    QTest.keyClick(window, Qt.Key_P)
    pump(200)
    check("P 标记待定并自动前进",
          viewer_bridge.currentIndex == 1 and app_bridge.media_model.markOf(0) == "pending")
    viewer_bridge.undo()
    pump(200)
    viewer_bridge.openIndex(0)
    pump(200)
    viewer_bridge.next()
    pump(200)
    check("next() 前进到第 1 张", viewer_bridge.currentIndex == 1)

    viewer_bridge.markDelete()
    pump(150)
    check("markDelete 标记成功", app_bridge.media_model.markOf(1) == "delete")

    pump(350)
    check("删除 B 自动前进至 C", viewer_bridge.currentIndex == 2)
    for step, idx, pos in [(viewer_bridge.prev, 0, 0), (viewer_bridge.next, 2, 1),
                           (viewer_bridge.next, 3, 2)]:
        step()
        lag = abs(ring.property("centerPos") - ring.property("targetPos"))
        pump(450)
        check("相邻滑动到 " + "ABCD"[idx],
              viewer_bridge.currentIndex == idx and abs(lag - 1) < 0.01
              and abs(ring.property("centerPos") - pos) < 0.01, "lag=%.3f" % lag)

    viewer_bridge.openIndex(2)
    viewer_bridge.markPending()
    pump(400)
    viewer_bridge.prev()
    check("连续跳过 B、C 后 D 到 A 仍为相邻动画且 D 在解码范围内",
          viewer_bridge.currentIndex == 0 and ring.property("centerPos") > 0
          and viewer_bridge.should_decode(app_bridge.media_model.get(3)["mediaId"], force=True))
    viewer_bridge.undo()
    pump(300)

    invoke(main_content, "openReview", "viewer")
    pump(350)
    process_bridge.unmark(mm.get(1)["path"])
    invoke(main_content, "closeReview")
    pump(450)
    check("核对清单恢复 B 后 C 仍居中", viewer_bridge.currentIndex == 2
          and abs(ring.property("centerPos") - 2) < 0.01)
    mm.setMark(1, "delete")

    # markDelete 现在会自动前进到下一张；收藏用例先回到第 1 张再测
    viewer_bridge.openIndex(1)
    pump(80)
    viewer_bridge.favorite(1)
    pump(150)
    check("favorite(1) 标记成功", app_bridge.media_model.markOf(1) == "fav:legacy1")

    viewer_bridge.undo()
    pump(150)
    check("undo 回退到 delete", app_bridge.media_model.markOf(1) == "delete")

    viewer_bridge.openIndex(0)
    pump(150)
    viewer_bridge.favorite(0)
    pump(150)
    check("favorite(0) 标记成功", app_bridge.media_model.markOf(0) == "fav:legacy0")

    # ---------------------------------------------------------------- 4. 核对清单
    _PHASE[0] = "review"
    print("\n=== 4. 核对清单 ===")
    for _ in range(8):
        viewer_bridge.next()
        pump(80)
    pump(300)
    check("viewerBridge.finished 置位", viewer_bridge.finished is True)
    process_bridge.refresh()
    pump(200)
    plan = process_bridge.plan or {}
    check("清单含 1 个待删除项", int(plan.get("deleteCount", 0)) == 1)
    check("清单含 1 个待收藏项", int(plan.get("favoriteCount", 0)) == 1)
    check("未确认时不能开始处理", process_bridge.canStart is False)
    for _ in range(3):
        process_bridge.advanceConfirm()
    pump(120)
    check("三次确认后可开始处理", process_bridge.canStart is True)

    # ---------------------------------------------------------------- 5. 独立设置弹窗 & AI 审片配置
    _PHASE[0] = "settings"
    print("\n=== 5. 设置弹窗（6 分栏 + AI 审片配置链路） ===")
    QMetaObject.invokeMethod(main_content, "openSettings",
                             Qt.QueuedConnection,
                             Q_ARG("QVariant", "ai"))
    pump(350)
    check("设置弹窗已打开", bool(main_content.property("settingsDialogOpen")) is True)

    settings_view = find_child(window, "SettingsView")
    check("找到 SettingsView 实例", settings_view is not None)
    if settings_view is not None:
        check("openSettings('ai') 直接定位到 AI 审片分栏 (index=4)",
              int(settings_view.property("currentIndex")) == 4,
              "idx=%s" % settings_view.property("currentIndex"))
        # 逐个切换 6 个设置分栏验证无运行期错误
        for i in range(6):
            settings_view.setProperty("currentIndex", i)
            pump(180)
        check("设置页 6 个分栏全部无错渲染", True)

        # 切回 AI 审片分栏测试配置读写与落盘
        settings_view.setProperty("currentIndex", 4)
        pump(200)
        for field_name, prop in (
            ("aiApiKeyField", "apiKey"),
            ("aiBaseUrlField", "baseUrl"),
            ("aiModelField", "model"),
            ("aiProviderField", "provider"),
        ):
            field = find_by_object_name(settings_view, field_name)
            check("设置内找到 %s" % field_name, field is not None)
            if field is None:
                continue
            sample = "e2e-%s" % prop
            QMetaObject.invokeMethod(field, "setValue", Q_ARG("QVariant", sample))
            pump(100)
            check("%s 写回 aiBridge" % field_name, str(getattr(ai_bridge, prop, "")) == sample)

        pump(700)
        saved = _ab.CONFIGS_FILE.read_text(encoding="utf-8") if _ab.CONFIGS_FILE.exists() else ""
        # API Key 走 DPAPI 加密落盘，文件里查不到明文，要解密后再比对
        back_key = ""
        try:
            import json as _json

            blob = _json.loads(saved) if saved else {}
            for item in blob.get("configs", []):
                token = item.get("api_key_dpapi") or ""
                if token:
                    back_key = _ab._unprotect_key(str(token))
                    break
                if item.get("api_key"):
                    back_key = str(item.get("api_key"))
                    break
        except Exception:
            back_key = ""
        check("AI 配置已落盘（Key 可解密还原）", back_key == "e2e-apiKey",
              "key=%r" % back_key)

        ai_bridge.setApiKey("")
        pump(80)
        missing = ai_bridge._missing_config_fields()
        check("缺 API Key 时准确提示", "API Key" in missing and "模型名称" not in missing)

    # 主题与深浅色模式切换
    orig_theme = str(settings_bridge.theme)
    orig_mode = str(settings_bridge.appearanceMode)
    settings_bridge.setAppearanceMode("dark")
    pump(150)
    check("外观模式切到 dark", str(settings_bridge.appearanceMode) == "dark")
    settings_bridge.setAppearanceMode(orig_mode or "system")
    if orig_theme:
        settings_bridge.setTheme(orig_theme)
    pump(150)

    QMetaObject.invokeMethod(main_content, "closeSettings", Qt.QueuedConnection)
    pump(200)
    check("设置弹窗已关闭", bool(main_content.property("settingsDialogOpen")) is False)

    # ---------------------------------------------------------------- 6. 统一工作区 AI 融合测试
    _PHASE[0] = "unified"
    print("\n=== 6. 统一工作区 AI 融合（原地筛选 + 回收站开关 + 列表视图） ===")
    QMetaObject.invokeMethod(main_content, "setScreen",
                             Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    pump(250)
    ws = find_child(window, "WorkspaceView")
    check("找到 WorkspaceView 实例", ws is not None)
    if ws is not None:
        # 注入模拟 AI 结果验证原地筛选与列表 AI 列
        ai_bridge._results[files[0]] = {"path": files[0], "level": "blue", "reason": "光线通透", "stage": "vlm"}
        ai_bridge._results[files[1]] = {"path": files[1], "level": "green", "reason": "构图平稳", "stage": "vlm"}
        ai_bridge._results[files[2]] = {"path": files[2], "level": "red", "reason": "主体失焦", "stage": "local"}
        # 直接写 _results 绕过了正常写入路径，要手动让缓存失效（否则查表仍是空的）
        ai_bridge._invalidate_result_maps()
        ai_bridge.resultsChanged.emit()
        ai_bridge.statsChanged.emit()
        ws.setProperty("aiBarOpen", True)
        pump(200)

        invoke(ws, "selectAll")
        ws.setProperty("aiFilter", "blue")
        pump(150)
        check("AI 筛选「值得收藏」仅保留 1 张", len((ws.property("items").toVariant() if hasattr(ws.property("items"), "toVariant") else ws.property("items")) or []) == 1)

        check("AI 分级隐藏的照片不再参与批量选择", ws.property("selectionCount") == 1)
        invoke(ws, "clearSelection")
        ws.setProperty("aiFilter", "all")
        pump(150)
        check("AI 筛选「全部」恢复 4 张", len((ws.property("items").toVariant() if hasattr(ws.property("items"), "toVariant") else ws.property("items")) or []) == 4)

        # 测试回收站 GlassCheck 切换（验证不再赋 undefined）
        recycle_chk = find_by_object_name(ws, "aiRecycleCheck")
        check("找到回收站 GlassCheck", recycle_chk is not None)
        if recycle_chk is not None:
            recycle_chk.setProperty("checked", False)
            recycle_chk.toggled.emit()
            pump(100)
            check("回收站开关同步到 aiPreferRecycle=False",
                  ws.property("aiPreferRecycle") is False)
            recycle_chk.setProperty("checked", True)
            recycle_chk.toggled.emit()
            pump(100)
            check("回收站开关同步到 aiPreferRecycle=True",
                  ws.property("aiPreferRecycle") is True)

        # 切到列表视图验证 AI 结论列无警告渲染
        ws.setProperty("viewMode", 1)
        pump(250)
        check("列表视图（含 AI 结论列）渲染完成", int(ws.property("viewMode")) == 1)
        ws.setProperty("viewMode", 0)
        pump(150)

    mids = [mm.get(i)["mediaId"] for i in range(4)]
    viewer_bridge.openSequence(mids[:2], mids[0])
    viewer_bridge.markWorkspace(mids[2:], "pending")
    viewer_bridge.undoWorkspace()
    check("在查看器子集外也可撤销整批，不跳图", mm.markOf(2) == mm.markOf(3) == ""
          and viewer_bridge.currentMediaId == mids[0])
    viewer_bridge.markWorkspace(mids[2:], "pending")
    mm.setMark(3, "delete")
    viewer_bridge.undoWorkspace()
    check("撤销遇到后续变更不会覆盖或只回滚半批", mm.markOf(2) == "pending"
          and mm.markOf(3) == "delete")
    mm.setMarks([2, 3], "")

    invoke(main_content, "openDroppedPath", QUrl.fromLocalFile(files[2]).toString())
    pump(450)
    check("拖入已缓存目录的文件直接打开目标照片",
          main_content.property("screen") == "viewer" and viewer_bridge.currentIndex == 2)
    invoke(main_content, "openReview", "viewer")
    pump(300)
    invoke(main_content, "openDroppedPath", QUrl.fromLocalFile(files[0]).toString())
    check("核对清单打开期间拖放不会替换当前批次",
          main_content.property("screen") == "review" and viewer_bridge.currentIndex == 2)
    invoke(main_content, "closeReview")
    pump(300)
    invoke(main_content, "openDroppedPath", QUrl.fromLocalFile(str(tmp)).toString())
    pump(400)
    check("拖入文件夹回工作区", main_content.property("screen") == "canvas")
    # 切换目录时，旧目录标记不得被新目录的清空操作删除。
    mm.setMark(0, "pending")
    previous_path = mm.get(0)["path"]
    # ---------------------------------------------------------------- 7. 文件夹与图片统一卡片 + 可滚动
    _PHASE[0] = "folders"
    print("\n=== 7. 子文件夹统一卡片 + 纯文件夹页可滚动 ===")
    folders_root = Path(tempfile.mkdtemp(prefix="e2e_folders_"))
    # 24 个文件夹在宽屏上只有三行，无法覆盖滚动路径。
    folder_count = 96
    for i in range(folder_count):
        (folders_root / ("folder_%02d" % i)).mkdir(parents=True, exist_ok=True)
    app_bridge.openWorkspace(str(folders_root))
    QMetaObject.invokeMethod(main_content, "setScreen",
                             Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    for _ in range(40):
        pump(100)
        if app_bridge.canvas_model.count > 0:
            break
    app_bridge.openFolder(str(folders_root), True)
    pump(400)
    ws = find_child(window, "WorkspaceView")
    if ws is not None:
        disp = ws.property("displayItems")
        if hasattr(disp, "toVariant"):
            disp = disp.toVariant()
        disp = disp or []
        check("纯文件夹目录 displayItems 列出所有文件夹",
              len(disp) == folder_count and all(isinstance(d, dict) and d.get("isFolder") for d in disp),
              "len=%d" % len(disp))
        grid_view = find_by_object_name(ws, "gridView")
        check("找到网格 GridView", grid_view is not None)
        if grid_view is not None:
            ch = float(grid_view.property("contentHeight") or 0)
            gh = float(grid_view.property("height") or 0)
            check("纯文件夹页内容高度超出视口（可上下滚动）", ch > gh > 0,
                  "contentHeight=%.0f height=%.0f" % (ch, gh))
            invoke(ws, "focusFolder", disp[0]["path"])
            QTest.keyClick(window, Qt.Key_Delete)
            pump(300)
            dialog = next((o for o in visual_items(ws) if o.property("title") == "移入回收站"), None)
            check("文件夹 Delete 仅打开确认框", dialog is not None)
            QTest.keyClick(window, Qt.Key_Escape)
            pump(350)
            check("Esc 取消文件夹操作且原目录保留",
                  not ws.property("pendingTrashFolder") and Path(disp[0]["path"]).is_dir()
                  and (dialog is None or not dialog.isVisible()))
            if dialog is not None and dialog.isVisible():
                click_button("取消")
                pump(350)
            grid_view.setProperty("contentY", 240)
            pump(150)
            check("纯文件夹页 contentY 可滚动", float(grid_view.property("contentY") or 0) > 0,
                  "contentY=%.0f" % float(grid_view.property("contentY") or 0))
        ws.setProperty("viewMode", 1)
        pump(250)
        check("纯文件夹目录列表视图渲染完成", int(ws.property("viewMode")) == 1)
        ws.setProperty("viewMode", 0)
        pump(150)
    mm.clearMarks()
    check("清空当前目录标记不影响其他目录", mm.session.restore(previous_path) == "pending")
    shutil.rmtree(folders_root, ignore_errors=True)

    # 原地标记（marksChanged → 重建模型）后滚动位置不能被弹回顶部
    imgs_root = Path(tempfile.mkdtemp(prefix="e2e_scroll_"))
    make_images(imgs_root, 48)
    app_bridge.openWorkspace(str(imgs_root))
    QMetaObject.invokeMethod(main_content, "setScreen",
                             Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    for _ in range(40):
        pump(100)
        if app_bridge.canvas_model.count > 0 and app_bridge.media_model.count >= 48:
            break
    app_bridge.openFolder(str(imgs_root), True)
    pump(500)
    ws = find_child(window, "WorkspaceView")
    if ws is not None:
        grid_view = find_by_object_name(ws, "gridView")
        if grid_view is not None:
            grid_view.setProperty("contentY", 300)
            pump(150)
            before = float(grid_view.property("contentY") or 0)
            app_bridge.media_model.setMark(0, "fav:cat1")
            pump(350)
            after = float(grid_view.property("contentY") or 0)
            check("标记后滚动位置保持（不弹回顶部）",
                  before > 200 and abs(after - before) < 40,
                  "before=%.0f after=%.0f" % (before, after))

        # ---- 排序悬停菜单：可展开并快速切换字段与升降序
        if ws is not None:
            QMetaObject.invokeMethod(ws, "openSortMenu", Qt.DirectConnection)
            pump(80)
            check("排序菜单可展开（悬停 / 点击入口）",
                  bool(ws.property("sortMenuOpen")) is True)
            QMetaObject.invokeMethod(ws, "applySortChoice", Qt.DirectConnection,
                                     Q_ARG("QVariant", 1), Q_ARG("QVariant", 0))
            pump(120)
            check("排序菜单可直接切换为「大小 + 降序」",
                  int(ws.property("sortMode")) == 1
                  and bool(ws.property("sortAsc")) is False,
                  "mode=%s asc=%s" % (ws.property("sortMode"), ws.property("sortAsc")))
            QMetaObject.invokeMethod(ws, "applySortChoice", Qt.DirectConnection,
                                     Q_ARG("QVariant", 0), Q_ARG("QVariant", 1))
            ws.setProperty("sortMenuOpen", False)
            pump(120)

        # ---- 框选自动滚屏
        if ws is not None and grid_view is not None:
            gh2 = float(grid_view.property("height") or 0)
            gw2 = float(grid_view.property("width") or 0)
            grid_view.setProperty("contentY", 0)
            ws.setProperty("bandActive", True)
            ws.setProperty("bandLastX", gw2 * 0.5)
            ws.setProperty("bandLastY", gh2 - 6)
            ws.setProperty("bandX0", gw2 * 0.5)
            ws.setProperty("bandY0", 0.0)
            QMetaObject.invokeMethod(ws, "updateBandAutoSpeed", Qt.DirectConnection,
                                     Q_ARG("QVariant", gw2 * 0.5),
                                     Q_ARG("QVariant", gh2 - 6))
            pump(260)
            auto_y = float(grid_view.property("contentY") or 0)
            speed_down = float(ws.property("bandAutoSpeed") or 0)
            ws.setProperty("bandActive", False)
            ws.setProperty("bandAutoSpeed", 0)
            check("框选拖到网格底部自动向下滚动",
                  speed_down > 10 and auto_y > 20,
                  "speed=%.0f contentY=%.0f" % (speed_down, auto_y))
    shutil.rmtree(imgs_root, ignore_errors=True)

    # ---------------------------------------------------------------- 8. 删除完成后界面可恢复
    # 回归用例：删除成功后「完成」必须能关掉弹窗并回到工作区。
    # 历史缺陷：MediaModel.setFolder 丢了 @Slot 装饰器，QML 调用报 TypeError，
    # 把 closeReview() 打断在中间，screen 永远停在 "review"，
    # 工作区 enabled=false —— 所有按钮点不动、列表也滑不动（看起来就是卡死）。
    _PHASE[0] = "delete"
    print("\n=== 8. 删除完成后界面恢复（卡死回归） ===")
    del_root = Path(tempfile.mkdtemp(prefix="e2e_del_"))
    del_files = make_images(del_root, 3)
    app_bridge.openWorkspace(str(del_root))
    QMetaObject.invokeMethod(main_content, "setScreen",
                             Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    for _ in range(40):
        pump(100)
        if app_bridge.media_model.count >= 3:
            break
    app_bridge.openFolder(str(del_root), True)
    pump(400)

    app_bridge.media_model.setMark(0, "delete")
    pump(200)
    QMetaObject.invokeMethod(main_content, "openReview", Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    pump(300)
    review = find_child(window, "ReviewDialog")
    check("找到 ReviewDialog 实例", review is not None)
    process_bridge.refresh()
    pump(150)
    process_bridge.confirmAt(1)
    pump(150)
    click_button("取消")
    check("点击确认层外不触发背后清单的取消按钮",
          main_content.property("screen") == "review" and process_bridge.confirmStep == 1)
    QTest.keyClick(window, Qt.Key_Escape)
    pump(150)
    check("确认第一步按 Esc 返回清单", main_content.property("screen") == "review"
          and process_bridge.confirmStep == 0)
    for _ in range(3):
        process_bridge.advanceConfirm()
    pump(120)
    check("待删 1 项且可开始处理",
          int((process_bridge.plan or {}).get("deleteCount", 0)) == 1
          and process_bridge.canStart is True)

    process_bridge.startProcessing()
    stage_seen = ""
    saw_processing_true = False
    for _ in range(200):
        pump(100)
        stage_seen = str(process_bridge.stage)
        if process_bridge.processing:
            saw_processing_true = True
        if stage_seen == "await_delete_confirm":
            process_bridge.confirmDelete()
        if stage_seen in ("done", "cancelled", "failed"):
            break
    check("删除流程走到 done", stage_seen == "done", "stage=%s" % stage_seen)
    check("目标文件已删除", not os.path.exists(del_files[0]))
    check("处理中 processing 为真（心跳生效）", saw_processing_true)
    pump(600)
    check("处理结束后 processing 复位（弹窗可关闭）",
          process_bridge.processing is False,
          "processing=%s" % process_bridge.processing)
    check("QML 侧 processing 同样复位",
          bool(review.property("processing")) is False if review is not None else False)

    if review is not None:
        QMetaObject.invokeMethod(review, "close")
        pump(500)
    check("关闭弹窗后回到工作区",
          str(main_content.property("screen")) == "canvas",
          "screen=%s" % main_content.property("screen"))
    check("收尾刷新没有 QML 调用错误",
          not any("is not a function" in str(w) for w in list(_WARNINGS) + list(_ERRORS)),
          "; ".join(str(w) for w in list(_WARNINGS) + list(_ERRORS)
                    if "is not a function" in str(w))[:200])
    for _ in range(30):
        pump(100)
        if app_bridge.media_model.count == 2:
            break
    check("删除后目录已重载（列表剩 2 张）",
          app_bridge.media_model.count == 2,
          "count=%d" % app_bridge.media_model.count)
    canvas_layer = find_by_object_name(window, "canvasLayer")
    check("工作区恢复可交互（不再是 disabled）",
          bool(canvas_layer.property("enabled")) is True
          if canvas_layer is not None else False)
    ws2 = find_child(window, "WorkspaceView")
    grid2 = find_by_object_name(ws2, "gridView") if ws2 is not None else None
    if grid2 is not None:
        grid2.setProperty("contentY", 240)
        pump(200)
        check("工作区列表可滚动",
              float(grid2.property("contentY") or 0) > 0,
              "contentY=%.0f" % float(grid2.property("contentY") or 0))

    # ---- 8b. 从查看器进入核对清单再退回：应回到查看器而不是卡在弹窗态
    QMetaObject.invokeMethod(main_content, "setScreen", Qt.QueuedConnection,
                             Q_ARG("QVariant", "viewer"))
    pump(300)
    check("已切到查看器", str(main_content.property("screen")) == "viewer",
          "screen=%s" % main_content.property("screen"))
    # 传空串：让 openReview 走「按当前屏幕自动判断回到哪儿」的分支
    QMetaObject.invokeMethod(main_content, "openReview", Qt.QueuedConnection,
                             Q_ARG("QVariant", ""))
    pump(300)
    review2 = find_child(window, "ReviewDialog")
    check("重复打开核对清单时弹窗可见",
          review2 is not None and bool(review2.property("visible")))
    if review2 is not None:
        QMetaObject.invokeMethod(review2, "close")
        pump(400)
    check("查看器里打开的核对清单关闭后回到查看器",
          str(main_content.property("screen")) == "viewer",
          "screen=%s" % main_content.property("screen"))

    # ---- 8c. 取消路径：取消后同样必须能关闭弹窗并回到工作区
    app_bridge.media_model.setMark(0, "delete")
    pump(200)
    QMetaObject.invokeMethod(main_content, "openReview", Qt.QueuedConnection,
                             Q_ARG("QVariant", "canvas"))
    pump(300)
    process_bridge.refresh()
    pump(150)
    for _ in range(3):
        process_bridge.advanceConfirm()
    pump(120)
    process_bridge.startProcessing()
    for _ in range(100):
        pump(100)
        if str(process_bridge.stage) == "await_delete_confirm":
            break
    process_bridge.cancel()
    for _ in range(100):
        pump(100)
        if str(process_bridge.stage) in ("cancelled", "done", "failed"):
            break
    check("取消后 stage=cancelled", str(process_bridge.stage) == "cancelled",
          "stage=%s" % process_bridge.stage)
    pump(500)
    check("取消后 processing 复位", process_bridge.processing is False)
    review3 = find_child(window, "ReviewDialog")
    start_button = find_by_object_name(window, "startProcessingButton")
    check("取消后不能沿用确认步骤再次执行",
          not process_bridge.canStart and start_button is not None
          and not start_button.property("visible"))
    if review3 is not None:
        QMetaObject.invokeMethod(review3, "close")
        pump(500)
    check("取消后关闭弹窗回到工作区",
          str(main_content.property("screen")) == "canvas",
          "screen=%s" % main_content.property("screen"))
    # 冷切换时旧目录的行会保留到 listResult 到达，期间打开清单不能带入旧标记。
    app_bridge.media_model.setMark(0, "delete")
    new_folder = del_root / "new_folder"
    new_image = make_images(new_folder, 1)[0]
    with open(new_image, "ab") as stream:
        stream.truncate(1024 * 1024 + 1)
    app_bridge.openFolder(str(new_folder), True)
    main_content.openReview("canvas")
    check("切换加载期间核对清单不包含旧文件",
          app_bridge.media_model.loading and not process_bridge.plan["delete"])
    for _ in range(40):
        pump(100)
        if not app_bridge.media_model.loading:
            break
    pump(250)
    check("新目录加载完成后旧标记不可执行",
          app_bridge.media_model.count == 1 and not process_bridge.plan["delete"]
          and not process_bridge.canStart)
    # 只检查界面授权，不执行删除。
    for _ in range(40):
        if app_bridge.media_model.get(0).get("size", 0) > 1024 * 1024:
            break
        pump(50)
    previous_limit = config.large_file_mb
    previous_categories = config.favorite_categories
    config.large_file_mb = 1
    config.favorite_categories = [dict(id="test_move", name="移动测试", mode="move")]
    app_bridge.media_model.setMark(0, "fav:test_move")
    process_bridge.refresh()
    process_bridge.confirmAt(1)
    process_bridge.confirmAt(2)
    process_bridge.setLargeApproved(True)
    process_bridge.confirmAt(3)
    pump(150)
    field = find_by_object_name(window, "deleteConfirmInput")
    check("大文件移动收藏需要输入 DELETE", field is not None and field.property("visible")
          and start_button is not None and not start_button.property("enabled"))
    if field is not None and start_button is not None:
        field.setProperty("text", "DELETE")
        pump(50)
        check("输入正确后允许执行", bool(start_button.property("enabled")))
        process_bridge.confirmTo(2)
        process_bridge.confirmAt(3)
        pump(50)
        check("返回上一步后必须重新输入", not field.property("text")
              and not start_button.property("enabled"))
    config.large_file_mb = previous_limit
    config.favorite_categories = previous_categories
    if review3 is not None:
        QMetaObject.invokeMethod(review3, "close")
        pump(300)
    shutil.rmtree(del_root, ignore_errors=True)

    # ---------------------------------------------------------------- 汇总
    _PHASE[0] = "teardown"
    print("\n=== 汇总 ===")
    failed = [c for c in checks if not c[1]]
    print("检查项：%d，通过 %d，失败 %d"
          % (len(checks), len(checks) - len(failed), len(failed)))
    for name, _ok, detail in failed:
        print("  [FAIL] %s  %s" % (name, detail))
    print("QML error=%d warning=%d" % (len(_ERRORS), len(_WARNINGS)))
    for w in _WARNINGS[:10]:
        print("  [warn]", w)

    del engine
    ai_bridge.shutdown()
    app_bridge.shutdown()
    shutil.rmtree(tmp, ignore_errors=True)
    shutil.rmtree(_ai_tmp, ignore_errors=True)

    return 1 if (failed or _ERRORS or _WARNINGS) else 0


if __name__ == "__main__":
    # 设置和选片进度均写入临时目录，不使用日常配置或最近目录。
    with tempfile.TemporaryDirectory(prefix="e2e_home_", ignore_cleanup_errors=True) as home:
        os.environ["USERPROFILE"] = os.environ["HOME"] = home
        sys.exit(main())
