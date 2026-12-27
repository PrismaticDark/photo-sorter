"""启动入口：创建 QApplication、注册桥接对象、加载 app/qml/Main.qml。

用法：
    python main.py [要扫描的目录]

接线关系
--------
    Config / PerfMonitor / ThumbCache / CanvasModel / MediaModel
        └─ AppBridge（同时作为 QML 上下文属性 App / appBridge）
    ViewerBridge(media_model, config, perf)   -> viewerBridge
    SettingsBridge(config)                    -> settingsBridge
    ProcessBridge(media_model, config)        -> processBridge

    Main.qml 里三个视图的公开属性都叫 ``bridge``，会遮蔽同名上下文属性，
    因此上下文属性统一使用 ``appBridge`` / ``viewerBridge`` /
    ``settingsBridge`` / ``processBridge`` 四个名字。
"""

from __future__ import annotations

import os
import sys
from pathlib import Path
from typing import Any

from PySide6.QtCore import Q_ARG, QMetaObject, QObject, QUrl, Qt
from PySide6.QtGui import QColor
from PySide6.QtQml import QQmlApplicationEngine
from PySide6.QtQuick import QQuickWindow
from PySide6.QtWidgets import QApplication

ROOT = Path(__file__).resolve().parent
QML_DIR = ROOT / "app" / "qml"


def _setup_paths() -> None:
    for path in (str(ROOT), str(QML_DIR)):
        if path not in sys.path:
            sys.path.insert(0, path)


class Runtime:
    """持有全部桥接对象，负责创建顺序、信号接线与退出清理。"""

    def __init__(self) -> None:
        # 退出清理只执行一次：正常退出时 aboutToQuit 与 main() 末尾都会调用 shutdown
        self._shutdown_done = False

        from app.bridge.app_bridge import AppBridge
        from app.bridge.ai_bridge import AiBridge
        from app.bridge.process_bridge import ProcessBridge
        from app.bridge.settings_bridge import SettingsBridge
        from app.bridge.viewer_bridge import ViewerBridge

        # AppBridge 内部已经持有 Config / ThumbCache / PerfMonitor /
        # CanvasModel / MediaModel，这里直接复用，不再重复创建。
        self.app_bridge = AppBridge()

        self.config = self.app_bridge.config
        self.perf = self.app_bridge.perf
        self.thumb_cache = self.app_bridge.thumb_cache
        self.canvas_model = self.app_bridge.canvas_model
        self.media_model = self.app_bridge.media_model

        self.viewer_bridge = ViewerBridge(self.media_model, self.config,
                                           self.perf)
        self.settings_bridge = SettingsBridge(self.config)
        self.process_bridge = ProcessBridge(self.media_model, self.config)
        self.ai_bridge = AiBridge(self.media_model, self.config,
                                  thumb_cache=self.thumb_cache)

        # 快捷键分发：把查看器 / 设置桥接交给 AppBridge
        self.app_bridge.setViewerBridge(self.viewer_bridge)
        self.app_bridge.setSettingsBridge(self.settings_bridge)

        # 信号接线
        self.settings_bridge.shortcutsChanged.connect(self._on_shortcuts_changed)
        self.settings_bridge.categoriesChanged.connect(self._on_shortcuts_changed)
        self.settings_bridge.themeChanged.connect(self._on_theme_changed)
        self.settings_bridge.settingsChanged.connect(self._on_settings_changed)
        self.settings_bridge.qualityModeChanged.connect(self._on_quality_changed)
        self.settings_bridge.viewerOriginalNavChanged.connect(
            self._on_viewer_original_nav_changed)
        self.settings_bridge.thumbCacheMbChanged.connect(self._on_thumb_cache_changed)

        # 启动时让上次保存的画质模式立即生效
        try:
            self.perf.set_quality_mode(
                getattr(self.config, "quality_mode", "auto"))
        except Exception:
            pass

        # 收藏根目录兜底
        self._fix_favorite_root()

    # ------------------------------------------------------------------ 接线

    def install_context(self, engine: QQmlApplicationEngine) -> None:
        ctx = engine.rootContext()
        ctx.setContextProperty("App", self.app_bridge)
        ctx.setContextProperty("appBridge", self.app_bridge)
        ctx.setContextProperty("viewerBridge", self.viewer_bridge)
        ctx.setContextProperty("settingsBridge", self.settings_bridge)
        ctx.setContextProperty("processBridge", self.process_bridge)
        ctx.setContextProperty("aiBridge", self.ai_bridge)

    def attach(self, window: Any) -> None:
        """把窗口交给各个桥接对象（快捷键过滤器 / 捕获过滤器 / 原生对话框父窗口）。"""
        self.app_bridge.attachWindow(window)
        self.settings_bridge.attachWindow(window)

    # ------------------------------------------------------------------ 信号

    def _on_shortcuts_changed(self) -> None:
        """设置界面改了快捷键：立刻让按键过滤器生效，并刷新查看器提示。"""
        self.app_bridge.reloadShortcuts()
        try:
            self.viewer_bridge.reloadShortcuts()
        except Exception:
            pass

    def _on_theme_changed(self, name: str) -> None:
        """主题切换：写回配置并广播（QML 侧同步 Tokens.themeName）。"""
        theme = str(name or "")
        if not theme:
            return
        self.app_bridge.setTheme(theme)

    def _on_settings_changed(self) -> None:
        """设置项整体变化：把画质模式 / 缓存上限同步到底层组件。"""
        self._on_quality_changed()
        self._on_thumb_cache_changed()

    def _on_quality_changed(self) -> None:
        """画质模式变化 → 通知 PerfMonitor。

        PerfMonitor.set_quality_mode 会把该模式写入，quality_scale 随即按模式
        区间夹取，从而立即改变实际解码清晰度。
        """
        if self.perf is None:
            return
        setter = getattr(self.perf, "set_quality_mode", None)
        if callable(setter):
            try:
                setter(str(getattr(self.config, "quality_mode", "auto")))
            except Exception:
                pass

    def _on_viewer_original_nav_changed(self, enabled: bool = True) -> None:
        """「始终呈现原图」切换 → 让查看器立即按新策略刷新当前图。"""
        bridge = getattr(self, "viewer_bridge", None)
        if bridge is None:
            return
        refresh = getattr(bridge, "refreshOriginalPreference", None)
        if callable(refresh):
            try:
                refresh()
            except Exception:
                pass

    def _on_thumb_cache_changed(self) -> None:
        """缩略图缓存上限变化 → 通知 ThumbCache。

        ThumbCache 只有构造参数 max_mb，没有公开 setter，这里同步其内部的
        上限字段（_max_bytes）；拿不到就跳过。
        """
        if self.thumb_cache is None or self.config is None:
            return
        try:
            mb = int(getattr(self.config, "thumb_cache_mb", 2048))
        except Exception:
            return
        setter = getattr(self.thumb_cache, "set_max_mb", None)
        if callable(setter):
            try:
                setter(mb)
                return
            except Exception:
                pass
        try:
            self.thumb_cache._max_bytes = max(1, mb) * 1024 * 1024
        except Exception:
            pass

    # ------------------------------------------------------------------ 兜底

    def _fix_favorite_root(self) -> None:
        """收藏根目录兜底。

        如果配置里的 favorite_root 为空、指向不存在的目录，或是已知的错误
        默认值（用户主目录 / 用户主目录\\Desktop），则替换为系统真实的桌面目录。
        用户显式改过的其它路径不动。
        """
        if self.config is None:
            return
        raw = str(getattr(self.config, "favorite_root", "") or "").strip()
        home = Path.home()
        bad_defaults = {str(home), str(home / "Desktop")}
        normalized_bad = {os.path.normcase(p) for p in bad_defaults}

        need = False
        if not raw:
            need = True
        else:
            norm = os.path.normcase(os.path.abspath(raw))
            if norm in normalized_bad:
                need = True
            elif not os.path.isdir(raw):
                need = True

        if not need:
            return

        detected = ""
        try:
            detected = str(self.settings_bridge.detectDesktop() or "").strip()
        except Exception:
            detected = ""
        if not detected or not os.path.isdir(detected):
            return
        try:
            self.config.favorite_root = detected
            self.config.save()
        except Exception:
            pass
        print("[main] 收藏根目录已兜底为：%s" % detected)


    # ------------------------------------------------------------------ 退出

    def shutdown(self) -> None:
        """停掉所有后台线程 / 定时器，不留残留。幂等：只执行一次。"""
        if self._shutdown_done:
            return
        self._shutdown_done = True
        try:
            self.process_bridge.cancel()
            self.process_bridge.wait(5.0)
        except Exception:
            pass
        try:
            self.ai_bridge.shutdown()
        except Exception:
            pass
        try:
            self.app_bridge.shutdown()
        except Exception:
            pass
        # 属性名是 _worker（列表扫描工作对象），以前写成 _list_worker 永远取到
        # None；同时 _probe_pool（元信息探测池）以前也没被真正等过，退出时
        # probe 线程可能还在跑。这里把三个池统一清空 + 等待，并先置取消旗标。
        media = self.media_model
        list_worker = getattr(media, "_worker", None)
        for worker in (list_worker, getattr(self.canvas_model, "_worker", None)):
            try:
                if worker is not None:
                    worker.cancel()
            except Exception:
                pass
        targets = (self.canvas_model, self.viewer_bridge, media, list_worker)
        for obj in targets:
            if obj is None:
                continue
            for attr in ("_pool", "_list_pool", "_probe_pool", "_prefetch_pool"):
                pool = getattr(obj, attr, None)
                if pool is None:
                    continue
                try:
                    # 丢掉还没开跑的排队任务，避免 waitForDone 一直等新任务
                    pool.clear()
                except Exception:
                    pass
                try:
                    pool.waitForDone(5000)
                except Exception:
                    pass
        # 统一优先级引擎：作废排队任务并等全部工人退出（缩略图 / 查看器 /
        # 扫描 / 探测 / 预热都在这里）；之后关 ThumbCache 才安全。
        try:
            from app.core.engine import shutdown_default_engine
            shutdown_default_engine(timeout=3.0)
        except Exception:
            pass
        try:
            self.thumb_cache.close()
        except Exception:
            pass


def _missing_optional() -> list:
    """把缺失的可选依赖整理成 QML 可展示的列表（名称、影响、安装命令）。"""
    try:
        from app.core.deps import check_dependencies
        report = check_dependencies()
    except Exception:
        return []
    packages = {"rawpy": "rawpy", "pillow_heif": "pillow-heif",
                "send2trash": "send2trash", "psutil": "psutil"}
    items = []
    for item in report.get("missing_optional") or []:
        if not item:
            continue
        name = str(item[0])
        desc = str(item[1]) if len(item) > 1 else ""
        impact = str(item[2]) if len(item) > 2 else ""
        package = packages.get(name, name.replace("_", "-"))
        items.append(dict(name=name, package=package, desc=desc, impact=impact,
                          install="pip install " + package))
    return items


def _hide_console_if_private() -> None:
    """双击脚本启动时控制台只属于本进程，隐藏它避免黑窗常驻；在终端里运行则不动。"""
    if sys.platform != "win32":
        return
    if os.environ.get("WT_SESSION") or os.environ.get("TERM_PROGRAM") or os.environ.get("TERM"):
        return
    try:
        import ctypes
        kernel32 = ctypes.windll.kernel32
        buffer = (ctypes.c_uint32 * 8)()
        count = int(kernel32.GetConsoleProcessList(buffer, 8))
        if count != 1:
            return
        hwnd = kernel32.GetConsoleWindow()
        if hwnd:
            ctypes.windll.user32.ShowWindow(hwnd, 0)
    except Exception:
        pass


def _make_splash():
    """启动画面：在依赖检查和桥接对象创建期间先给用户一个可见状态。"""
    try:
        from PySide6.QtCore import Qt
        from PySide6.QtGui import QColor, QFont, QPainter, QPixmap
        from PySide6.QtWidgets import QSplashScreen

        pix = QPixmap(460, 240)
        pix.fill(QColor("#101014"))
        p = QPainter(pix)
        p.setRenderHint(QPainter.Antialiasing)
        p.setPen(QColor("#2a2d36"))
        p.setBrush(Qt.NoBrush)
        p.drawRoundedRect(0.5, 0.5, 459, 239, 16, 16)
        p.setPen(Qt.NoPen)
        p.setBrush(QColor("#1562ce"))
        p.drawRoundedRect(34, 34, 48, 48, 14, 14)
        p.setFont(QFont("Microsoft YaHei UI", 22, QFont.Bold))
        p.setPen(QColor("#ffffff"))
        p.drawText(34, 34, 48, 48, Qt.AlignCenter, "S")
        p.setFont(QFont("Microsoft YaHei UI", 17, QFont.Bold))
        p.setPen(QColor("#f3f3f7"))
        p.drawText(98, 34, 320, 28, Qt.AlignLeft | Qt.AlignVCenter, "图片筛选器")
        p.setFont(QFont("Microsoft YaHei UI", 10))
        p.setPen(QColor("#9aa3b2"))
        p.drawText(98, 62, 320, 20, Qt.AlignLeft | Qt.AlignVCenter, "Sift · Photo Sorter")
        p.end()
        splash = QSplashScreen(pix)
        splash.setWindowFlags(Qt.WindowStaysOnTopHint | Qt.FramelessWindowHint | Qt.SplashScreen)
        splash.show()
        splash.showMessage("正在启动，请稍候…", Qt.AlignLeft | Qt.AlignBottom,
                           QColor("#b4b9c6"))
        return splash
    except Exception:
        return None


def _check_dependencies() -> bool:
    """启动前依赖自检；返回 True 表示可以继续启动。

    必需依赖缺失时打印中文错误并返回 False（由调用方 return 1）；
    可选依赖缺失只打印提示，不阻断启动。
    """
    try:
        from app.core.deps import check_dependencies
    except Exception as exc:  # pragma: no cover
        print("[main] 依赖自检模块加载失败：%s" % exc, file=sys.stderr)
        return True

    report = check_dependencies()
    missing_required = list(report.get("missing_required") or [])
    missing_optional = list(report.get("missing_optional") or [])

    if missing_required:
        print("[main] 缺少必需依赖，应用无法启动：", file=sys.stderr)
        for name, desc in missing_required:
            print("  - %s：%s" % (name, desc), file=sys.stderr)
        print("[main] 请先安装依赖：pip install -r requirements.txt",
              file=sys.stderr)
        return False

    if missing_optional:
        print("[main] 提示：部分可选依赖缺失，相关功能会受限或降级：")
        for item in missing_optional:
            name = item[0]
            impact = item[2] if len(item) > 2 else ""
            print("  - 缺少 %s：%s" % (name, impact))

    return True


def _check_shaders() -> None:
    """启动前检查着色器产物（.qsb）是否比源码旧。

    Qt 6 的 ShaderEffect 只认预编译的 .qsb：如果改了 .frag 却忘了重新编译，
    界面会静默地显示成旧效果（甚至整块发黑）。这里只在不同步时打印中文提示，
    不阻断启动。
    """
    from pathlib import Path

    qml_dir = Path(__file__).resolve().parent / "app" / "qml"
    if not qml_dir.is_dir():
        return

    stale = []
    for pattern in ("*.frag", "*.vert"):
        for src in qml_dir.rglob(pattern):
            qsb = src.with_name(src.name + ".qsb")
            if not qsb.exists() or qsb.stat().st_mtime < src.stat().st_mtime:
                stale.append(src)

    if stale:
        print("[main] 提示：着色器产物已过期，玻璃/着色器效果可能显示异常：")
        for src in stale:
            print("  - %s" % src.name)
        print("[main] 请运行：python tools/build_shaders.py")


def main() -> int:
    _setup_paths()

    # P0-1：确认 app 是项目内的普通包，而不是被 site-packages 同名包劫持
    import app

    _app_file = getattr(app, "__file__", None)
    assert _app_file is not None and Path(_app_file).resolve().parent == ROOT / "app", \
        "app 包被 site-packages 同名包劫持，请检查 sys.path 或重新安装项目"

    # 依赖自检必须在创建 QApplication 之前完成
    if not _check_dependencies():
        return 1

    _check_shaders()

    # 必须用 QApplication（不是 QGuiApplication）：
    # 「选择文件夹」用的是 QtWidgets 的 QFileDialog，没有 QApplication 会直接失败。
    app = QApplication(sys.argv)
    if "--classic" not in sys.argv:
        from PySide6.QtQuickControls2 import QQuickStyle
        QQuickStyle.setStyle("Basic")
    app.setApplicationName("图片查看器")
    if sys.platform.startswith("win"):
        try:
            from PySide6.QtGui import QFont

            app.setFont(QFont("Microsoft YaHei UI", 10))
        except Exception:
            pass

    splash = _make_splash()
    _hide_console_if_private()
    runtime = Runtime()
    runtime.missing_optional = _missing_optional()
    if splash is not None:
        splash.showMessage("正在载入界面…", Qt.AlignLeft | Qt.AlignBottom,
                           QColor("#b4b9c6"))
        app.processEvents()

    engine = QQmlApplicationEngine()
    engine.addImportPath(str(QML_DIR))
    runtime.install_context(engine)
    engine.addImageProvider("thumb", runtime.media_model.thumbProvider())
    engine.addImageProvider("viewer", runtime.viewer_bridge.imageProvider())
    engine.addImageProvider("ai", runtime.ai_bridge.imageProvider())
    from app.bridge.icon_provider import SvgIconProvider
    engine.addImageProvider("icon", SvgIconProvider(QML_DIR / "glass" / "icons"))

    classic = "--classic" in sys.argv
    if not classic:
        from app.bridge.studio import Studio
        studio = Studio(runtime)
        engine.rootContext().setContextProperty("Studio", studio)
        app.aboutToQuit.connect(studio.shutdown)
    page = "Main.qml" if classic else "studio/StudioWindow.qml"
    engine.load(QUrl.fromLocalFile(str(QML_DIR / page)))
    roots = engine.rootObjects()
    if not roots:
        print(f"[main] 加载 {page} 失败", file=sys.stderr)
        if splash is not None:
            splash.close()
        runtime.shutdown()
        return 1

    window = roots[0]
    # PySide6 的 rootObjects() 返回的对象本身就是 QQuickWindow 实例
    # （PySide6 会自动做类型映射），直接使用即可，不需要 wrapInstance 换算。
    if not isinstance(window, QQuickWindow):
        # 仅在确实不是 QQuickWindow 时兜底；并检查指针列表非空，避免索引越界。
        converted = None
        try:
            import shiboken6  # noqa: PLC0415

            pointers = shiboken6.getCppPointer(roots[0])
            if pointers:
                converted = shiboken6.wrapInstance(pointers[0], QQuickWindow)
        except Exception as exc:
            print("[main] QQuickWindow 兜底转换失败：%s" % exc,
                  file=sys.stderr)
        if isinstance(converted, QQuickWindow):
            window = converted
        else:
            # 不能静默 pass：后续 attachWindow 需要 QQuickWindow 的
            # installEventFilter / frameSwapped，否则快捷键和帧率统计会失效。
            print("[main] 警告：无法取得 QQuickWindow，"
                  "全局快捷键与帧率统计可能不可用", file=sys.stderr)
    runtime.attach(window)

    # 命令行参数：支持传入文件夹或单个媒体文件；显式给出路径时直接进入工作区
    args = [a for a in sys.argv[1:] if a != "--classic"]
    if not classic:
        studio.attach(window)
        studio.open(args[0]) if args else studio.restore()
    elif args:
        target = args[0]
        if os.path.isdir(target):
            runtime.app_bridge.openWorkspace(target)
        elif not runtime.app_bridge.openPath(target):
            runtime.app_bridge.startScan(target)
        main_content = None
        for child in window.findChildren(QObject):
            if child.metaObject().className() == "MainContent":
                main_content = child
                break
        if main_content is not None:
            QMetaObject.invokeMethod(main_content, "setScreen",
                                     Qt.QueuedConnection,
                                     Q_ARG("QVariant", "canvas"))

    if splash is not None:
        splash.finish(window)
    app.aboutToQuit.connect(runtime.shutdown)
    code = app.exec()
    # 先销毁 QML 引擎：此时上下文属性还在，避免销毁期的「of null」报错
    del engine
    runtime.shutdown()
    return code


if __name__ == "__main__":
    raise SystemExit(main())
