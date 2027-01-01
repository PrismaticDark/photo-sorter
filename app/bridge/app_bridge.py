"""总入口桥接对象：QML 里叫 App。

负责
----
* 持有 canvasModel / mediaModel / ThumbCache / PerfMonitor / Config。
* 给 QQuickWindow 装事件过滤器，精确区分左右 Alt（nativeVirtualKey）。
* 每秒同步性能系数与帧率。
"""

from __future__ import annotations

import os
import sys
import time
from typing import Any, Callable

from PySide6.QtCore import (
    QEvent,
    QObject,
    Property,
    Qt,
    QTimer,
    Signal,
    Slot,
)
from PySide6.QtGui import QWindow

from app.bridge.canvas_model import CanvasModel
from app.bridge.media_model import MediaModel

try:
    from app.core.config import Config
except Exception:  # pragma: no cover
    Config = None  # type: ignore[assignment]

try:
    from app.core.perf import PerfMonitor
except Exception:  # pragma: no cover
    PerfMonitor = None  # type: ignore[assignment]

try:
    from app.core.thumbs import ThumbCache
except Exception:  # pragma: no cover
    ThumbCache = None  # type: ignore[assignment]


# ------------------------------------------------------------------ 键名解析

#: Windows 虚拟键码：左 Alt / 右 Alt
VK_LMENU = 164
VK_RMENU = 165
#: Windows 虚拟键码：左 / 右 Shift、Ctrl
VK_LSHIFT = 160
VK_RSHIFT = 161
VK_LCONTROL = 162
VK_RCONTROL = 163

_KEY_ALIASES: dict[str, int] = {
    "Space": int(Qt.Key.Key_Space),
    "Esc": int(Qt.Key.Key_Escape),
    "Escape": int(Qt.Key.Key_Escape),
    "Enter": int(Qt.Key.Key_Return),
    "Return": int(Qt.Key.Key_Return),
    "Tab": int(Qt.Key.Key_Tab),
    "Backspace": int(Qt.Key.Key_Backspace),
    "Delete": int(Qt.Key.Key_Delete),
    "Del": int(Qt.Key.Key_Delete),
    "Insert": int(Qt.Key.Key_Insert),
    "Home": int(Qt.Key.Key_Home),
    "End": int(Qt.Key.Key_End),
    "PageUp": int(Qt.Key.Key_PageUp),
    "PageDown": int(Qt.Key.Key_PageDown),
    "Left": int(Qt.Key.Key_Left),
    "Right": int(Qt.Key.Key_Right),
    "Up": int(Qt.Key.Key_Up),
    "Down": int(Qt.Key.Key_Down),
    "Plus": int(Qt.Key.Key_Plus),
    "Minus": int(Qt.Key.Key_Minus),
    "Comma": int(Qt.Key.Key_Comma),
    "Period": int(Qt.Key.Key_Period),
    "Slash": int(Qt.Key.Key_Slash),
    "Control": int(Qt.Key.Key_Control),
    "Ctrl": int(Qt.Key.Key_Control),
    "Shift": int(Qt.Key.Key_Shift),
}

# F1 - F12
for _i in range(1, 13):
    _KEY_ALIASES["F%d" % _i] = int(getattr(Qt.Key, "Key_F%d" % _i))

#: 需要用 nativeVirtualKey 特殊判断的键
_SPECIAL_ALT = ("AltLeft", "AltRight")

#: 需要用 nativeVirtualKey / 扫描码区分左右的修饰键
#: 名称 -> (可接受的 Qt.Key 集合, 精确 VK 集合, 基础扫描码, 是否扩展键)
#:
#: Windows 上 Qt 对 Alt / Ctrl / Shift 的 ``nativeVirtualKey()`` 往往只给
#: 通用 VK 18 / 17 / 16，永远不等于 164 / 165，所以以前的实现里 AltLeft /
#: AltRight / CtrlRight 全都匹配不到。真正的左右区分只能靠扫描码：
#: 左 Alt=0x38、右 Alt=扩展位+0x38、左 Ctrl=0x1D、右 Ctrl=扩展位+0x1D、
#: 左 Shift=0x2A、右 Shift=0x36。
_MODIFIER_NAMES: dict[str, tuple[tuple[int, ...], tuple[int, ...], int, bool]] = {
    "AltLeft": ((int(Qt.Key.Key_Alt), int(Qt.Key.Key_AltGr)),
                (VK_LMENU,), 0x38, False),
    "AltRight": ((int(Qt.Key.Key_Alt), int(Qt.Key.Key_AltGr)),
                 (VK_RMENU,), 0x38, True),
    "CtrlLeft": ((int(Qt.Key.Key_Control),), (VK_LCONTROL,), 0x1D, False),
    "CtrlRight": ((int(Qt.Key.Key_Control),), (VK_RCONTROL,), 0x1D, True),
    "ShiftLeft": ((int(Qt.Key.Key_Shift),), (VK_LSHIFT,), 0x2A, False),
    "ShiftRight": ((int(Qt.Key.Key_Shift),), (VK_RSHIFT,), 0x36, False),
}

#: 通用（不分左右）的修饰键虚拟键码，出现在 nativeVirtualKey 里说明没给细节
_GENERIC_MODIFIER_VKS = {16, 17, 18}


def resolve_key(name: str) -> int:
    """把 "Space" / "Escape" / "A" / "1" 这类键名解析成 Qt.Key 枚举值。"""
    text = str(name or "").strip()
    if not text:
        return 0
    if text in _KEY_ALIASES:
        return _KEY_ALIASES[text]
    if text in _MODIFIER_NAMES:
        return _MODIFIER_NAMES[text][0][0]
    if len(text) == 1:
        ch = text.upper()
        if ch.isdigit():
            return int(Qt.Key.Key_0) + int(ch)
        if "A" <= ch <= "Z":
            return int(Qt.Key.Key_A) + (ord(ch) - ord("A"))
        if ch == "+":
            return int(Qt.Key.Key_Plus)
        if ch == "-":
            return int(Qt.Key.Key_Minus)
    return 0


def _native_virtual_key(event: Any) -> int:
    try:
        return int(event.nativeVirtualKey())
    except Exception:
        return 0


def _is_left_alt(event: Any) -> bool:
    """是否按的是左 Alt（与 _modifier_side_matches 用同一套扫描码判断）。"""
    return _modifier_side_matches(event, "AltLeft")


def _is_right_alt(event: Any) -> bool:
    """是否按的是右 Alt。"""
    return _modifier_side_matches(event, "AltRight")


def _scan_parts(event: Any) -> tuple[bool, int]:
    """把 Qt 的 nativeScanCode 拆成 (是否扩展键, 基础扫描码)。

    不同 Qt / 平台版本对扩展键的表示不一样：有的给 0xE038（57400），有的
    只给带扩展位的 0x138，有的干脆只给低字节 0x38。统一归一化后再比较。
    """
    try:
        scan = int(event.nativeScanCode())
    except Exception:
        return (False, 0)
    if scan <= 0:
        return (False, 0)
    if scan > 0xFF:
        # 0xE0xx / 0x1xx 形式：扩展键
        return (True, scan & 0xFF)
    return (False, scan)


def _modifier_side_matches(event: Any, name: str) -> bool:
    """左右修饰键匹配：扫描码为主、精确 VK 为辅。

    Qt 在 Windows 对左右 Alt / Ctrl / Shift 通常只给通用 VK（18 / 17 / 16），
    所以先看 VK 是不是「精确的左右 VK」；不是就退回扫描码判断，这样
    AltLeft / AltRight / CtrlRight 才能真正触发。
    """
    spec = _MODIFIER_NAMES.get(name)
    if spec is None:
        return False
    keys, want_vks, want_scan, want_ext = spec
    try:
        key = int(event.key())
    except Exception:
        return False
    if key not in keys:
        return False
    vk = _native_virtual_key(event)
    if vk and vk not in _GENERIC_MODIFIER_VKS:
        # 拿到了精确的左右 VK：以它为准
        if vk in (VK_LMENU, VK_RMENU, VK_LCONTROL, VK_RCONTROL,
                  VK_LSHIFT, VK_RSHIFT):
            return vk in want_vks
    is_ext, base = _scan_parts(event)
    if base:
        return base == want_scan and is_ext == want_ext
    return vk in want_vks


def key_matches(event: Any, name: str) -> bool:
    """当前 QKeyEvent 是否匹配配置的键名。

    支持：单字符、Space / Escape 等常用键、F1-F12、左右 Alt / Ctrl / Shift
    （左右靠 Windows 虚拟键码区分）。
    """
    text = str(name or "").strip()
    if not text:
        return False
    try:
        key = int(event.key())
    except Exception:
        return False

    if text in _MODIFIER_NAMES:
        return _modifier_side_matches(event, text)

    if text == "Alt":
        return key in (int(Qt.Key.Key_Alt), int(Qt.Key.Key_AltGr))

    expected = resolve_key(text)
    if expected == 0:
        return False
    return key == expected


#: 长按连发时，标记删除 / 待定 / 收藏这类「会改变处理结果并自动前进」的动作
#: 至少间隔多久才触发一次（秒）。系统键盘连发最高约 30 次/秒，不节流时
#: 连删图片一闪而过、看不清；上一张 / 下一张不在此列，保持全速浏览。
REPEAT_THROTTLE_SECONDS = 0.05

#: 欢迎页「最近使用」最多保留的条数（只保留最近 12 条）
MAX_RECENT_DIRS = 12


def _is_repeat_throttled_action(name: str) -> bool:
    """哪些动作在键盘长按连发时需要限速。

    只限「标记删除 / 待定 / 收藏」；翻页（prev / next）不限速，保证可以高速翻图。
    """
    text = str(name or "")
    return (text in ("mark_delete", "mark_pending")
            or text.startswith("favcat_")
            or text.startswith("favorite_"))


class KeyFilter(QObject):
    """全局快捷键过滤器：装在 QQuickWindow 上。

    ``text_input_active`` 是一个可选回调，返回 True 表示当前应当放行按键：
    既**不触发**全局快捷键、也**不消费**该按键，让 QML 的焦点项（文本输入）
    或后装的事件过滤器（设置页捕获态）自行处理。回调应自带异常兜底。
    """

    shortcutTriggered = Signal(str)

    def __init__(self, shortcuts: dict[str, str] | None = None,
                 parent: QObject | None = None,
                 text_input_active: Callable[[], bool] | None = None,
                 repeat_interval: float = REPEAT_THROTTLE_SECONDS) -> None:
        super().__init__(parent)
        self._shortcuts: dict[str, str] = dict(shortcuts or {})
        self._text_input_active = text_input_active
        #: 连发节流间隔（秒）；<= 0 表示关闭节流
        try:
            self._repeat_interval = max(0.0, float(repeat_interval))
        except Exception:
            self._repeat_interval = REPEAT_THROTTLE_SECONDS
        #: 上一次「受节流动动作」被接受的时间
        self._last_repeat_time = 0.0
        #: 当前按住的纯修饰键（Qt.Key）-> 按住期间是否又按了别的键
        #: 修饰键改成「抬起时触发」：否则绑 CtrlLeft 时按 Ctrl+C，Ctrl 一按下
        #: 就触发快捷键、C 再也传不到 QML。
        self._held_modifiers: dict[int, bool] = {}

    def setShortcuts(self, shortcuts: dict[str, str]) -> None:  # noqa: N802
        self._shortcuts = dict(shortcuts or {})
        self._held_modifiers.clear()
        self._last_repeat_time = 0.0

    def _emit_shortcut(self, name: str, auto_repeat: bool) -> None:
        """触发快捷键；键盘自动连发时对前进类动作做最小间隔节流。

        只节流 ``isAutoRepeat()`` 的连发事件：用户手动轻按（哪怕连按得很快）
        每个物理按键都会立即响应；长按触发的自动重复才按间隔放行。
        """
        text = str(name)
        if _is_repeat_throttled_action(text):
            now = time.monotonic()
            if auto_repeat:
                if (self._repeat_interval > 0
                        and now - self._last_repeat_time < self._repeat_interval):
                    return
                self._last_repeat_time = now
            else:
                self._last_repeat_time = now
        self.shortcutTriggered.emit(text)

    def _pass_through(self) -> bool:
        try:
            return bool(self._text_input_active is not None
                        and self._text_input_active())
        except Exception:
            return False

    @staticmethod
    def _is_pure_modifier(key: int) -> bool:
        return key in (int(Qt.Key.Key_Alt), int(Qt.Key.Key_AltGr),
                       int(Qt.Key.Key_Control), int(Qt.Key.Key_Shift),
                       int(Qt.Key.Key_Meta))

    def eventFilter(self, obj: QObject, event: QEvent) -> bool:  # noqa: N802
        etype = event.type()
        if etype not in (QEvent.Type.KeyPress, QEvent.Type.KeyRelease):
            return False

        try:
            key = int(event.key())
        except Exception:
            return False

        if etype == QEvent.Type.KeyPress:
            # 文本输入框有焦点 / 设置页正在捕获快捷键时放行：
            # 不触发快捷键，也不吞掉按键，交给 QML 焦点项或捕获过滤器处理。
            if self._pass_through():
                return False

            pure_modifier = self._is_pure_modifier(key)
            try:
                mods = event.modifiers()
            except Exception:
                mods = Qt.KeyboardModifier.NoModifier

            if pure_modifier:
                # 记录按住状态：之后再按别的键（或别的修饰键）就标记为「组合
                # 使用」，抬起时不触发，避免绑 CtrlLeft 时 Ctrl+C 也触发。
                self._held_modifiers[key] = bool(self._held_modifiers)
                return False

            # 有修饰键按住时又按了普通键：这一轮修饰键就别触发了
            for held in list(self._held_modifiers):
                self._held_modifiers[held] = True

            # 带 Ctrl / Alt / Meta 的组合键不当作全局快捷键（交给 QML 焦点项
            # 或系统处理，避免 Ctrl+S 之类被误触发）。
            if mods & (Qt.KeyboardModifier.ControlModifier
                       | Qt.KeyboardModifier.AltModifier
                       | Qt.KeyboardModifier.MetaModifier):
                return False
            # 绑 A 时 Shift+A 是另一个物理组合，不应触发（以前会误触发）。
            if mods & Qt.KeyboardModifier.ShiftModifier:
                return False

            try:
                auto_repeat = bool(event.isAutoRepeat())
            except Exception:
                auto_repeat = False

            for name, binding in self._shortcuts.items():
                if key_matches(event, binding):
                    self._emit_shortcut(str(name), auto_repeat)
                    # 消费该按键，避免继续传给 QML 焦点项
                    # （例如按 "1" 收藏时不会再被输入进文本框）。
                    return True
            # 方向键内置支持（若未被用户自定义占用）：左右切换上一张 / 下一张
            if key == int(Qt.Key.Key_Left):
                self._emit_shortcut("prev", auto_repeat)
                return True
            if key == int(Qt.Key.Key_Right):
                self._emit_shortcut("next", auto_repeat)
                return True
            return False

        # ---- KeyRelease
        # 文本输入框 / 捕获态要「完全放行」：连 Alt 的抬起也不能吞，
        # 否则输入法或 QML 收不到抬起事件（以前这里无条件吞掉 Alt）。
        if self._pass_through():
            self._held_modifiers.pop(key, None)
            return False
        if self._is_pure_modifier(key):
            polluted = self._held_modifiers.pop(key, True)
            if not polluted:
                for name, binding in self._shortcuts.items():
                    if key_matches(event, binding):
                        self.shortcutTriggered.emit(str(name))
                        break
        # 单独按 Alt 松开会弹出 Windows 系统菜单，必须吃掉
        if key in (int(Qt.Key.Key_Alt), int(Qt.Key.Key_AltGr)):
            return True
        return False


def detect_system_dark() -> bool:
    """探测系统当前是否为深色模式。

    依次尝试：
      1. Qt 的 styleHints().colorScheme()（Qt 6.5+，最准）
      2. Windows 注册表 AppsUseLightTheme
    失败时返回 False（浅色）。
    """
    try:
        from PySide6.QtGui import QGuiApplication

        app = QGuiApplication.instance()
        if app is not None:
            try:
                scheme = app.styleHints().colorScheme()
                # Qt::ColorScheme.Dark == 2
                if int(scheme) == 2:
                    return True
                if int(scheme) == 1:
                    return False
            except Exception:
                pass
    except Exception:
        pass

    if sys.platform == "win32":
        try:
            import winreg

            key = winreg.OpenKey(
                winreg.HKEY_CURRENT_USER,
                r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            )
            try:
                value, _kind = winreg.QueryValueEx(key, "AppsUseLightTheme")
                return int(value) == 0
            finally:
                winreg.CloseKey(key)
        except Exception:
            pass
    return False


class AppBridge(QObject):
    """QML 上下文属性 App。"""

    shortcutTriggered = Signal(str)
    qualityChanged = Signal(float)
    fpsChanged = Signal(float)
    themeChanged = Signal(str)
    currentFolderChanged = Signal(str)
    hintTextChanged = Signal()
    hintShown = Signal(str)
    scanBusyChanged = Signal(bool)
    scanProgressChanged = Signal(int)
    scanCurrentPathChanged = Signal(str)
    #: 屏幕级动作（"canvas_back" / "review_back" / "settings_back"），由 Main.qml 处理
    screenAction = Signal(str)
    activeScreenChanged = Signal(str)
    #: 拖入或命令行传入单个媒体文件时，通知界面打开该文件
    openFileRequested = Signal(str)
    #: 系统深浅色状态变化（跟随系统模式下用）
    systemDarkChanged = Signal(bool)
    #: 工作目录已登记（启动选择页 / 工具坞切换工作目录）
    workspaceEntered = Signal(str)
    workspacePathChanged = Signal()
    recentDirsChanged = Signal()

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)

        self.config = Config() if Config is not None else None
        self.thumb_cache = ThumbCache() if ThumbCache is not None else None
        self.perf = PerfMonitor() if PerfMonitor is not None else None

        self.canvas_model = CanvasModel(self)
        self.media_model = MediaModel(self.thumb_cache, self)
        from app.core.session import Session
        from pathlib import Path
        self.media_model.session = Session(Path.home() / ".photo_viewer" / "session.json", self)
        self.media_model.session.failed.connect(self.hint)

        self._current_folder = ""
        self._hint_text = ""
        self._quality_scale = 1.0
        self._fps = 0.0
        self._frames = 0
        self._last_frame_time = time.monotonic()
        self._window: Any = None
        self._key_filter: KeyFilter | None = None
        self._viewer_bridge: Any = None
        self._settings_bridge: Any = None
        self._active_screen = "canvas"
        self._last_open_folder = ""
        self._last_open_time = 0.0
        self._system_dark = detect_system_dark()
        self._workspace_path = ""

        # 启动时恢复「上次的工作目录」：只登记路径，不扫描、不加载列表。
        # 扫描延迟到用户真正进入工作区（enterWorkspace），这样启动页立刻可用，
        # 也不会在欢迎页背后把整个目录树扫一遍。
        try:
            last = str(getattr(self.config, "last_root", "") or "").strip()
            if last and os.path.isdir(last):
                self._workspace_path = last
        except Exception:
            self._workspace_path = ""

        # 扫描状态直接转发 canvasModel
        self.canvas_model.scanBusyChanged.connect(self._on_scan_busy)
        self.canvas_model.scanProgressChanged.connect(self._on_scan_progress)
        self.canvas_model.scanCurrentPathChanged.connect(self._on_scan_path)

        if self.perf is not None:
            self.perf.start()
        self._perf_timer = QTimer(self)
        self._perf_timer.setInterval(1000)
        self._perf_timer.timeout.connect(self._on_tick)
        self._perf_timer.start()

        # 系统深浅色跟随：定时重新探测（用户改系统主题时界面自动跟随）
        self._appearance_timer = QTimer(self)
        self._appearance_timer.setInterval(2000)
        self._appearance_timer.timeout.connect(self.refreshSystemAppearance)
        self._appearance_timer.start()

    # ------------------------------------------------------------------ 属性

    def _get_canvas_model(self) -> CanvasModel:
        return self.canvas_model

    def _get_media_model(self) -> MediaModel:
        return self.media_model

    def _get_current_folder(self) -> str:
        return self._current_folder

    def _get_hint_text(self) -> str:
        return self._hint_text

    def _get_quality_scale(self) -> float:
        return self._quality_scale

    def _get_fps(self) -> float:
        return self._fps

    def _get_theme(self) -> str:
        if self.config is not None:
            return self.config.theme
        return "blueWhite"

    def _get_scan_busy(self) -> bool:
        return bool(self.canvas_model.scanBusy)

    def _get_scan_progress(self) -> int:
        return int(self.canvas_model.scanProgress)

    def _get_scan_current_path(self) -> str:
        return str(self.canvas_model.scanCurrentPath)

    def _get_active_screen(self) -> str:
        return self._active_screen

    def _get_system_dark(self) -> bool:
        return bool(self._system_dark)

    def _get_workspace_path(self) -> str:
        return self._workspace_path

    def _get_recent_dirs(self) -> list:
        if self.config is None:
            return []
        # 旧配置里可能存了更多条，展示时也只给最近的 MAX_RECENT_DIRS 条
        return list(self.config.recent_dirs or [])[:MAX_RECENT_DIRS]

    def _set_active_screen(self, value: str) -> None:
        screen = str(value or "canvas")
        if screen == self._active_screen:
            return
        self._active_screen = screen
        self.activeScreenChanged.emit(screen)

    canvasModel = Property(QObject, _get_canvas_model, constant=True)
    mediaModel = Property(QObject, _get_media_model, constant=True)
    currentFolder = Property(str, _get_current_folder, notify=currentFolderChanged)
    hintText = Property(str, _get_hint_text, notify=hintTextChanged)
    qualityScale = Property(float, _get_quality_scale, notify=qualityChanged)
    fps = Property(float, _get_fps, notify=fpsChanged)
    theme = Property(str, _get_theme, notify=themeChanged)
    scanBusy = Property(bool, _get_scan_busy, notify=scanBusyChanged)
    scanProgress = Property(int, _get_scan_progress, notify=scanProgressChanged)
    scanCurrentPath = Property(str, _get_scan_current_path,
                                notify=scanCurrentPathChanged)
    activeScreen = Property(str, _get_active_screen, _set_active_screen,
                             notify=activeScreenChanged)
    systemDark = Property(bool, _get_system_dark, notify=systemDarkChanged)
    workspacePath = Property(str, _get_workspace_path,
                             notify=workspacePathChanged)
    recentDirs = Property("QVariantList", _get_recent_dirs,
                          notify=recentDirsChanged)

    @Slot()
    def refreshSystemAppearance(self) -> None:
        """重新探测系统深浅色（跟随系统模式下，用户改了系统主题时调用）。"""
        dark = detect_system_dark()
        if dark != self._system_dark:
            self._system_dark = dark
            self.systemDarkChanged.emit(dark)

    # ------------------------------------------------------------------ 槽

    @Slot(str)
    def startScan(self, path: str) -> None:  # noqa: N802
        target = str(path or "").strip()
        if self.config is not None and target:
            self.config.last_root = target
            self.config.save()
        self.canvas_model.setRoot(target)

    @Slot()
    def cancelScan(self) -> None:
        self.canvas_model.cancelScan()

    @Slot(str, result=bool)
    @Slot(str, bool, result=bool)
    def openFolder(self, path: str, force: bool = False) -> bool:  # noqa: N802
        folder = str(path or "").strip()
        # 同一个文件夹在极短时间内被重复打开（例如画布「查看」与照片墙各触发一次）
        # 会让媒体列表重复追加，这里做一次节流。
        # force=True 时绕过节流：用于处理完成后强制重载当前文件夹（见 P1-1）。
        # 注意：节流命中时**必须整体直接返回**。旧版先改 _current_folder 并发信号、
        # 再判断节流，于是「后退 / 前进」在 2 秒内连点时会出现
        # 「界面以为已经换文件夹、列表却还是旧的」——图片看着就像乱跳 / 消失。
        now = time.monotonic()
        if (not force and folder and folder == self._last_open_folder
                and (now - self._last_open_time) < 2.0):
            return True
        if folder and folder != self._current_folder:
            self._current_folder = folder
            self.currentFolderChanged.emit(folder)
        self._last_open_folder = folder
        self._last_open_time = now
        self.media_model.setFolder(folder)
        return True

    @Slot(str, result=bool)
    def trashFolder(self, path: str) -> bool:  # noqa: N802
        """把工作区内的子文件夹移入系统回收站（不删工作区根目录）。"""
        target = str(path or "").strip()
        if not target or not os.path.isdir(target):
            self.hint("文件夹不存在或已被移除")
            return False
        root = str(getattr(self.canvas_model, "rootPath", "") or "")
        try:
            real_target = os.path.normcase(os.path.realpath(os.path.abspath(target)))
            real_root = os.path.normcase(os.path.realpath(os.path.abspath(root))) if root else ""
        except Exception:
            self.hint("无法校验文件夹路径")
            return False
        if not real_root or real_target == real_root or not real_target.startswith(real_root.rstrip("\\/") + os.sep):
            self.hint("不能移除工作目录本身或工作目录之外的文件夹")
            return False
        try:
            from send2trash import send2trash
            send2trash(target)
        except ImportError:
            self.hint("未安装 send2trash，无法移入回收站")
            return False
        except Exception as exc:  # noqa: BLE001
            self.hint("移入回收站失败：" + str(exc))
            return False
        # 清掉被删文件夹的列表快照缓存，避免缓存命中时短暂显示已删内容
        try:
            mm = self.media_model
            cache = getattr(mm, "_folder_cache", None)
            if isinstance(cache, dict):
                prefix = real_target.rstrip("\\/") + os.sep
                for key in list(cache.keys()):
                    try:
                        k = os.path.normcase(os.path.realpath(os.path.abspath(key)))
                    except Exception:
                        continue
                    if k == real_target or k.startswith(prefix):
                        cache.pop(key, None)
        except Exception:
            pass
        parent = os.path.dirname(target)
        if root:
            self.canvas_model.setRoot(root)
        if parent:
            self.openFolder(parent, True)
        self.hint("已将文件夹移入回收站")
        return True

    @Slot(str)
    def preloadFolder(self, path: str) -> None:  # noqa: N802
        """鼠标悬停文件夹时预热列表快照，进入时几乎零等待。"""
        target = str(path or "").strip()
        if not target:
            return
        try:
            self.media_model.preloadFolder(target)
        except Exception:
            pass

    @Slot(str, result=bool)
    def isDir(self, path: str) -> bool:  # noqa: N802
        """路径是否是真实存在的目录（给 QML 的导航按钮做前置校验）。"""
        try:
            return os.path.isdir(str(path or ""))
        except Exception:
            return False

    @Slot(str, str, result=bool)
    def isInside(self, path: str, root: str) -> bool:  # noqa: N802
        """path 是否位于 root 之内（含 root 本身）；大小写不敏感、兼容 / 与 \\。

        空字符串不能算「在根目录里」——``os.path.abspath("")`` 会变成当前工作
        目录，以前 ``isInside("", "")`` 恒返回 True。同时用 realpath 解开
        junction / 符号链接 / 8.3 短名，避免用链接路径绕过判断。
        """
        try:
            raw_path = str(path or "").strip()
            raw_root = str(root or "").strip()
            if not raw_path or not raw_root:
                return False
            p = os.path.normcase(os.path.realpath(os.path.abspath(raw_path)))
            r = os.path.normcase(os.path.realpath(os.path.abspath(raw_root)))
            if not p or not r:
                return False
            if p == r:
                return True
            return p.startswith(r.rstrip("\\/") + os.sep)
        except Exception:
            return False

    @Slot(str)
    def hint(self, text: str) -> None:  # noqa: N802
        """全局轻提示：更新 hintText 并广播 hintShown。

        即使文本为空也发射，QML 可据此清空提示条。
        """
        self._hint_text = str(text or "")
        self.hintTextChanged.emit()
        self.hintShown.emit(self._hint_text)

    @Slot(str)
    def setTheme(self, name: str) -> None:  # noqa: N802
        theme = str(name or "blueWhite")
        if self.config is not None:
            self.config.theme = theme
        self.themeChanged.emit(theme)

    @Slot(result=str)
    def pickFolder(self) -> str:
        """弹出原生目录选择对话框；返回选中的路径（取消则为空）。"""
        folder = ""
        try:
            from PySide6.QtWidgets import QApplication, QFileDialog

            # parent 必须是 QWidget；self._window 是 QQuickWindow，传进去会抛
            # TypeError，所以这里不传 parent，弹出的就是独立的应用模态窗口。
            if QApplication.instance() is None:
                print("[app] 选择文件夹失败：当前没有 QApplication 实例",
                      file=sys.stderr)
                return ""
            start = ""
            if self._current_folder and os.path.isdir(self._current_folder):
                start = self._current_folder
            elif self.config is not None and self.config.last_root and os.path.isdir(self.config.last_root):
                start = self.config.last_root
            else:
                start = os.path.expanduser("~")
            folder = QFileDialog.getExistingDirectory(None, "选择文件夹或磁盘", start)
        except Exception as exc:
            # 之前这里静默返回空字符串，表现为「点了没反应」，很难查。
            print("[app] 选择文件夹失败：%s" % exc, file=sys.stderr)
            return ""
        if folder:
            self.startScan(folder)
            self.openFolder(folder)
        return folder

    @Slot(result=str)
    def chooseWorkspace(self) -> str:
        """弹出原生目录选择框；选中后登记为工作目录并广播。"""
        folder = self.pickFolder()
        if folder:
            self.openWorkspace(folder)
        return folder

    @Slot(str)
    def openWorkspace(self, path: str) -> None:  # noqa: N802
        """登记工作目录：写入最近列表、扫描目录树、载入顶层照片并广播 workspaceEntered。"""
        target = str(path or "").strip()
        if not target or not os.path.isdir(target):
            return
        self._workspace_path = target
        self.workspacePathChanged.emit()
        if self.config is not None:
            recents = [p for p in (self.config.recent_dirs or []) if p != target]
            recents.insert(0, target)
            self.config.recent_dirs = recents[:MAX_RECENT_DIRS]
            self.config.last_root = target
            try:
                self.config.save()
            except Exception:
                pass
            self.recentDirsChanged.emit()
        self.startScan(target)
        # 关键：必须把工作目录本身也当成「当前文件夹」载入。
        # 旧版只做 startScan（只建目录树），mediaModel 一直是空的，
        # 于是「进入工作区」之后网格里什么文件都不显示，
        # 重启后沿用上次的路径也是同样的空白。
        self.openFolder(target, True)
        self.workspaceEntered.emit(target)

    @Slot(str)
    def removeRecentDir(self, path: str) -> None:  # noqa: N802
        """从欢迎页「最近使用」里移除一条记录并落盘。

        只影响最近目录列表，不改当前工作目录 / last_root（正在编辑的路径
        不会因为从历史里划掉就失效）。
        """
        target = str(path or "").strip()
        if not target or self.config is None:
            return
        before = list(self.config.recent_dirs or [])
        after = [p for p in before if p != target]
        if after == before:
            return
        self.config.recent_dirs = after[:MAX_RECENT_DIRS]
        try:
            self.config.save()
        except Exception:
            pass
        self.recentDirsChanged.emit()

    @Slot()
    def enterWorkspace(self) -> None:  # noqa: N802
        """进入已登记的工作目录（启动页「进入工作区」按钮）。

        重新扫描并强制载入顶层照片，保证一进工作区就有图，而不是空白网格。
        """
        target = str(self._workspace_path or "").strip()
        if not target or not os.path.isdir(target):
            self.hint("请先选择工作目录")
            return
        self.startScan(target)
        self.openFolder(target, True)
        self.workspaceEntered.emit(target)

    @Slot(result=str)
    def lastWorkspace(self) -> str:  # noqa: N802
        """上次的工作目录（不存在则返回空字符串）。"""
        last = ""
        try:
            last = str(getattr(self.config, "last_root", "") or "").strip()
        except Exception:
            return ""
        return last if os.path.isdir(last) else ""

    @Slot(str, result=bool)
    def openPath(self, path: str) -> bool:  # noqa: N802
        """打开外部传入的路径（支持本地路径或 QML 拖放的 file:// URL，兼容文件夹与单个媒体文件）。"""
        target = str(path or "").strip()
        if not target:
            return False
        if target.lower().startswith("file://"):
            try:
                from PySide6.QtCore import QUrl

                local = QUrl(target).toLocalFile()
                if local:
                    target = local
            except Exception:
                from urllib.parse import unquote, urlparse

                parsed = urlparse(target)
                local = unquote(parsed.path or "")
                if len(local) >= 3 and local[0] == "/" and local[2] == ":":
                    local = local[1:]
                target = local
        try:
            if os.path.isdir(target):
                self.openWorkspace(target)
                return True
            if os.path.isfile(target):
                from app.core.media import is_media

                if is_media(target):
                    parent = os.path.dirname(os.path.abspath(target))
                    if parent and os.path.isdir(parent):
                        self.startScan(parent)
                        self.openFolder(parent, True)
                        self.openFileRequested.emit(os.path.abspath(target))
                        return True
            print("[app] 不支持的路径类型：%s" % target, file=sys.stderr)
            return False
        except Exception as exc:
            print("[app] 打开路径失败：%s" % exc, file=sys.stderr)
            return False

    @Slot()
    def reloadShortcuts(self) -> None:
        if self._key_filter is not None and self.config is not None:
            self._key_filter.setShortcuts(self.config.shortcuts)

    # ------------------------------------------------------------------ 快捷键分发

    @Slot(QObject)
    def setViewerBridge(self, bridge: QObject) -> None:  # noqa: N802
        """注册查看器桥接对象：查看器活动时快捷键交给它处理。"""
        self._viewer_bridge = bridge

    @Slot(QObject)
    def setSettingsBridge(self, bridge: QObject) -> None:  # noqa: N802
        """注册设置桥接对象：设置活动时快捷键交给它处理。"""
        self._settings_bridge = bridge

    @Slot(str)
    def dispatchAction(self, name: str) -> None:  # noqa: N802
        """把一个动作名分发给当前活动屏幕。"""
        action = str(name or "").strip()
        if not action:
            return
        screen = self._active_screen

        if screen == "viewer":
            bridge = self._viewer_bridge
            if bridge is None:
                return
            try:
                bridge.handleAction(action)
            except Exception:
                pass
            return

        if screen == "settings":
            bridge = self._settings_bridge
            # 捕获态下按键由 SettingsBridge 自己的事件过滤器处理，这里不重复触发
            capturing = ""
            if bridge is not None:
                try:
                    capturing = str(bridge.capturing or "")
                except Exception:
                    capturing = ""
            if capturing:
                return
            if action == "back":
                if bridge is not None:
                    try:
                        bridge.cancelCapture()
                    except Exception:
                        pass
                self.screenAction.emit("settings_back")
            return

        if screen == "review":
            if action in ("back", "prev", "next"):
                self.screenAction.emit("review_" + action)
            return

        if screen == "canvas":
            if action == "back":
                self.screenAction.emit("canvas_back")
            return

    @Slot()
    def saveConfig(self) -> None:
        if self.config is not None:
            self.config.save()

    @Slot(result="QStringList")
    def fontFamilies(self) -> list:  # noqa: N802
        """系统已安装字体族列表。

        QML 里读 `Qt.application.fontFamilies` 是错的（Qt 6 没这个属性），
        之前字体探测永远拿不到列表、永远退回候选第一项。这里直接问
        QFontDatabase，QML 侧优先用它。
        """
        try:
            from PySide6.QtGui import QFontDatabase
            return [str(name) for name in QFontDatabase.families()]
        except Exception:
            return []

    @Slot(QObject)
    def showStartupWindow(self, window: QWindow) -> None:
        """先创建隐藏的普通窗口，确保首次退出全屏时有可还原的尺寸。"""
        geometry = self.windowGeometry()
        if geometry["width"] and geometry["height"]:
            window.setGeometry(geometry["x"], geometry["y"],
                               geometry["width"], geometry["height"])
        # Creating the native window in fullscreen state can leave its normal
        # geometry at 1x1. create() records it without showing a windowed frame.
        window.create()
        window.showFullScreen()

    @Slot(int, int, int, int)
    def setWindowGeometry(self, x: int, y: int, w: int, h: int) -> None:  # noqa: N802
        if self.config is None:
            return
        self.config.window_geometry = "%d,%d,%d,%d" % (int(x), int(y),
                                                        int(w), int(h))
        self.config.save()

    @Slot(result="QVariantMap")
    def windowGeometry(self) -> dict:  # noqa: N802
        """返回可安全恢复的窗口矩形（已按当前屏幕可用区域校正）。

        副屏拔掉后旧几何可能整个落在屏幕外；主屏在副屏左侧时 x 本来就可以是
        负数。这里不再用「坐标必须 >= 0」判断合法性，而是看它和现有屏幕的
        实际交集面积：几乎看不见就回到主屏居中，尺寸也夹到可用范围内。
        """
        empty = {"x": 0, "y": 0, "width": 0, "height": 0}
        if self.config is None:
            return empty
        raw = str(self.config.window_geometry or "")
        parts = raw.split(",")
        if len(parts) != 4:
            return empty
        try:
            x, y, w, h = (int(p) for p in parts)
        except Exception:
            return empty
        if w <= 0 or h <= 0:
            return empty
        try:
            from PySide6.QtGui import QGuiApplication, QRect

            screens = list(QGuiApplication.screens())
        except Exception:
            screens = []
        if not screens:
            return {"x": x, "y": y, "width": w, "height": h}
        availables = []
        for screen in screens:
            try:
                availables.append(screen.availableGeometry())
            except Exception:
                continue
        if not availables:
            return {"x": x, "y": y, "width": w, "height": h}

        max_w = max(rect.width() for rect in availables)
        max_h = max(rect.height() for rect in availables)
        w = max(640, min(int(w), int(max_w)))
        h = max(480, min(int(h), int(max_h)))
        rect = QRect(int(x), int(y), int(w), int(h))
        # 至少要露出 120×80 才认为这个位置还能用，否则用户根本抓不到窗口
        best = 0
        for available in availables:
            inter = available.intersected(rect)
            if inter.isValid():
                best = max(best, inter.width() * inter.height())
        if best >= 120 * 80:
            return {"x": int(rect.x()), "y": int(rect.y()),
                    "width": int(rect.width()), "height": int(rect.height())}
        primary = availables[0]
        try:
            primary = QGuiApplication.primaryScreen().availableGeometry()
        except Exception:
            pass
        return {
            "x": int(primary.x() + max(0, (primary.width() - w) // 2)),
            "y": int(primary.y() + max(0, (primary.height() - h) // 2)),
            "width": int(w),
            "height": int(h),
        }

    # ------------------------------------------------------------------ 窗口

    def _should_pass_key(self) -> bool:
        """判断当前是否应放行按键（不触发、也不消费全局快捷键）。

        两种情况必须放行：

        1. 窗口焦点控件是文本输入类（``QQuickTextInput`` / ``QQuickTextEdit``）：
           否则按数字键 / 空格会既被输入进文本框，又触发收藏等全局动作。
        2. 设置页正处于快捷键捕获态：此时由后装的 ``SettingsBridge``
           事件过滤器处理该按键；这里若消费掉，捕获就会收不到。

        任何异常都吞掉并按「不放行」处理（即正常消费快捷键），绝不让异常
        冒泡到事件过滤器里。
        """
        # 1) 文本输入焦点
        try:
            focus_item = self._window.activeFocusItem() if self._window else None
            if focus_item is not None:
                if (focus_item.inherits("QQuickTextInput")
                        or focus_item.inherits("QQuickTextEdit")):
                    return True
        except Exception:
            pass

        # 2) 设置页捕获态
        try:
            bridge = self._settings_bridge
            if bridge is not None:
                capturing = str(getattr(bridge, "capturing", "") or "")
                if capturing:
                    return True
        except Exception:
            pass

        return False

    def attachWindow(self, window: Any) -> None:
        """把快捷键过滤器和帧率统计装到 QQuickWindow 上。"""
        if window is None:
            return
        self._window = window
        shortcuts = {}
        if self.config is not None:
            shortcuts = dict(self.config.shortcuts)
        self._key_filter = KeyFilter(
            shortcuts, self, text_input_active=self._should_pass_key)
        self._key_filter.shortcutTriggered.connect(self.shortcutTriggered)
        self._key_filter.shortcutTriggered.connect(self.dispatchAction)
        try:
            window.installEventFilter(self._key_filter)
        except Exception:
            pass
        try:
            window.frameSwapped.connect(self._on_frame_swapped)
        except Exception:
            pass
        self._last_frame_time = time.monotonic()

    # ------------------------------------------------------------------ 内部

    @Slot()
    def _on_frame_swapped(self) -> None:
        self._frames += 1

    @Slot()
    def _on_tick(self) -> None:
        now = time.monotonic()
        elapsed = now - self._last_frame_time
        if elapsed >= 0.5:
            fps = self._frames / elapsed
            self._frames = 0
            self._last_frame_time = now
            if abs(fps - self._fps) > 0.5:
                self._fps = float(fps)
                self.fpsChanged.emit(self._fps)
        if self.perf is not None:
            scale = float(self.perf.quality_scale)
            if abs(scale - self._quality_scale) > 0.005:
                self._quality_scale = scale
                self.qualityChanged.emit(scale)

    @Slot(bool)
    def _on_scan_busy(self, busy: bool) -> None:
        self.scanBusyChanged.emit(bool(busy))

    @Slot(int)
    def _on_scan_progress(self, value: int) -> None:
        self.scanProgressChanged.emit(int(value))

    @Slot(str)
    def _on_scan_path(self, path: str) -> None:
        self.scanCurrentPathChanged.emit(str(path))

    def shutdown(self) -> None:
        self.media_model.session.close()
        self._perf_timer.stop()
        try:
            self._appearance_timer.stop()
        except Exception:
            pass
        if self.perf is not None:
            self.perf.stop()
        # 停掉正在跑的扫描 / 列表线程，避免退出后残留后台线程
        try:
            self.canvas_model.cancelScan()
        except Exception:
            pass
        try:
            self.media_model.setFolder("")
        except Exception:
            pass
