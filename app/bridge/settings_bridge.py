"""设置界面的 Python 桥接对象：QML 里叫 Settings。

负责
----
* 读写 app.core.config.Config（每次修改立即原子落盘）。
* 主题 / 画质 / 收藏目录 / 缓存与大文件阈值。
* 快捷键的查看、捕获（区分左右 Alt）、冲突检测与恢复默认。
* 通过 SHGetKnownFolderPath 定位真实的 Windows 桌面目录。

所有槽都不向 QML 抛异常，出错时写进 ``message`` 属性。
"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Any

from PySide6.QtCore import Property, QEvent, QObject, Signal, Slot, Qt

from app.core.config import (
    BASE_SHORTCUT_KEYS,
    DEFAULT_CATEGORIES,
    DEFAULT_CATEGORY_SHORTCUTS,
    DEFAULT_DOCK_BUTTONS,
    DEFAULT_SHORTCUTS,
    Config,
    CLASSIFICATION_OPTIONS,
    category_key,
    normalize_shortcut_value,
)

try:  # 只读复用 app_bridge 的按键名解析（不修改该文件）
    from app.bridge.app_bridge import resolve_key  # noqa: F401
except Exception:  # pragma: no cover
    resolve_key = None  # type: ignore[assignment]


# ------------------------------------------------------------------ 主题

#: 8 套主题（id 与 app/qml/glass/Tokens.qml 中的 palettes 键完全一致）
THEMES: list[dict[str, str]] = [
    {"id": "blueWhite", "label": "蓝白", "group": "清爽"},
    {"id": "orangeWhite", "label": "橙白", "group": "暖调"},
    {"id": "mintFresh", "label": "薄荷清新", "group": "清新"},
    {"id": "sakura", "label": "樱粉", "group": "暖调"},
    {"id": "warmSand", "label": "暖沙", "group": "暖调"},
    {"id": "violet", "label": "紫罗兰", "group": "清爽"},
    {"id": "darkMidnight", "label": "午夜深蓝", "group": "深色"},
    {"id": "graphite", "label": "石墨灰", "group": "深色"},
]

THEME_IDS = {t["id"] for t in THEMES}

#: 基础快捷键 id -> 中文动作名（收藏分类的标签是动态的，见
#: :meth:`SettingsBridge._shortcut_labels`）。
SHORTCUT_LABELS: dict[str, str] = {
    "prev": "上一张",
    "next": "下一张",
    "mark_delete": "标记删除",
    "mark_pending": "待定",
    "undo": "撤销",
    "back": "返回",
}

#: 工具坞可放置的动作（id -> 名称 / 图标）；每个动作都对应真实功能
DOCK_ACTIONS: list[dict[str, str]] = [
    {"id": "review", "label": "核对清单", "icon": "review"},
    {"id": "viewer", "label": "看图", "icon": "grid"},
    {"id": "undo", "label": "撤销", "icon": "arrowLeft"},
    {"id": "settings", "label": "设置", "icon": "settings"},
    {"id": "markDelete", "label": "标记待删除", "icon": "trash"},
    {"id": "selectAll", "label": "全选", "icon": "check"},
]

QUALITY_MODES = ("auto", "high", "medium", "low")

#: 外观模式：跟随系统 / 强制浅色 / 强制深色
APPEARANCE_MODES = ("system", "light", "dark")
#: 侧边导航栏位置
NAV_SIDES = ("left", "right")

#: 大文件阈值上限（MB）
LARGE_FILE_MIN = 1
LARGE_FILE_MAX = 1048576
#: 缩略图缓存上下限（MB）
THUMB_CACHE_MIN = 64
THUMB_CACHE_MAX = 65536


# ------------------------------------------------------------------ 按键

#: Windows 虚拟键码
VK_LSHIFT = 160
VK_RSHIFT = 161
VK_LCONTROL = 162
VK_RCONTROL = 163
VK_LMENU = 164
VK_RMENU = 165

#: 允许写入配置的单字符之外的按键名
_ALLOWED_SPECIAL_KEYS = {
    "Space",
    "Escape",
    "Tab",
    "Insert",
    "Delete",
    "Home",
    "End",
    "PageUp",
    "PageDown",
    "Left",
    "Right",
    "Up",
    "Down",
    "AltLeft",
    "AltRight",
    "CtrlLeft",
    "CtrlRight",
    "ShiftLeft",
    "ShiftRight",
}
_ALLOWED_SPECIAL_KEYS |= {f"F{i}" for i in range(1, 13)}

#: 按键名 -> 展示用的中文/符号
_KEY_LABELS = {
    "Space": "空格",
    "Escape": "Esc",
    "Tab": "Tab",
    "Insert": "Insert",
    "Delete": "Delete",
    "Home": "Home",
    "End": "End",
    "PageUp": "PageUp",
    "PageDown": "PageDown",
    "Left": "←",
    "Right": "→",
    "Up": "↑",
    "Down": "↓",
    "AltLeft": "左 Alt",
    "AltRight": "右 Alt",
    "CtrlLeft": "左 Ctrl",
    "CtrlRight": "右 Ctrl",
    "ShiftLeft": "左 Shift",
    "ShiftRight": "右 Shift",
}

_QT_KEY_NAMES = {
    int(Qt.Key.Key_Space): "Space",
    int(Qt.Key.Key_Escape): "Escape",
    int(Qt.Key.Key_Tab): "Tab",
    int(Qt.Key.Key_Insert): "Insert",
    int(Qt.Key.Key_Delete): "Delete",
    int(Qt.Key.Key_Home): "Home",
    int(Qt.Key.Key_End): "End",
    int(Qt.Key.Key_PageUp): "PageUp",
    int(Qt.Key.Key_PageDown): "PageDown",
    int(Qt.Key.Key_Left): "Left",
    int(Qt.Key.Key_Right): "Right",
    int(Qt.Key.Key_Up): "Up",
    int(Qt.Key.Key_Down): "Down",
}
for _i in range(1, 13):
    _QT_KEY_NAMES[int(getattr(Qt.Key, f"Key_F{_i}"))] = f"F{_i}"


def is_valid_key(name: str) -> bool:
    """按键名是否允许写入配置。

    白名单与 ``app_bridge.resolve_key()`` 能解析的名字完全一致：
    数字 / A-Z / ``+`` / ``-`` / Space / Esc / F1-F12 / 左右修饰键名等。
    其余（例如 ``,`` ``.`` ``/`` 乃至中文单字）一律判为不支持，
    保证「存进去一定能触发」。
    """
    text = str(name or "").strip()
    if not text:
        return False
    if resolve_key is not None:
        return resolve_key(text) != 0
    # resolve_key 不可用时的兜底：仅接受明确可解析的特殊键 + 数字/字母/+/-。
    if text in _ALLOWED_SPECIAL_KEYS:
        return True
    if len(text) == 1:
        return text.isdigit() or ("A" <= text.upper() <= "Z") \
            or text in ("+", "-")
    return False


def key_label(name: str) -> str:
    """按键名 -> 给用户看的中文/符号标签。"""
    text = str(name or "").strip()
    if not text:
        return ""
    if text in _KEY_LABELS:
        return _KEY_LABELS[text]
    if len(text) == 1:
        return text.upper() if text.isalpha() else text
    return text


def event_key_name(event: Any) -> str:
    """把 QKeyEvent 转换成配置里用的按键名；无法识别返回空串。

    左右 Alt / Ctrl / Shift 优先看精确 VK，拿不到就退回扫描码区分。
    """
    if event is None:
        return ""
    try:
        vk = int(event.nativeVirtualKey())
    except Exception:
        vk = 0
    if vk == VK_LMENU:
        return "AltLeft"
    if vk == VK_RMENU:
        return "AltRight"
    if vk == VK_LCONTROL:
        return "CtrlLeft"
    if vk == VK_RCONTROL:
        return "CtrlRight"
    if vk == VK_LSHIFT:
        return "ShiftLeft"
    if vk == VK_RSHIFT:
        return "ShiftRight"

    try:
        key = int(event.key())
    except Exception:
        return ""

    # Qt 在 Windows 对左右 Alt / Ctrl / Shift 一般只给通用 VK（18 / 17 / 16），
    # 上面那串精确 VK 比较几乎永远不成立 —— 设置页以前根本捕获不到
    # AltLeft / AltRight / CtrlRight。这里退回扫描码判断左右：
    # 左 Alt 0x38 / 右 Alt 0xE038、左 Ctrl 0x1D / 右 Ctrl 0xE01D、
    # 左 Shift 0x2A / 右 Shift 0x36。
    try:
        scan = int(event.nativeScanCode())
    except Exception:
        scan = 0
    extended = scan > 0xFF
    base_scan = (scan & 0xFF) if extended else scan
    alt_keys = (int(Qt.Key.Key_Alt), int(Qt.Key.Key_AltGr))
    if base_scan == 0x38 and key in alt_keys:
        return "AltRight" if extended else "AltLeft"
    if base_scan == 0x1D and key == int(Qt.Key.Key_Control):
        return "CtrlRight" if extended else "CtrlLeft"
    if key == int(Qt.Key.Key_Shift):
        if base_scan == 0x2A:
            return "ShiftLeft"
        if base_scan == 0x36:
            return "ShiftRight"

    if key in _QT_KEY_NAMES:
        return _QT_KEY_NAMES[key]

    try:
        text = str(event.text() or "")
    except Exception:
        text = ""
    if len(text) == 1 and text.isprintable() and not text.isspace():
        return text.upper() if text.isalpha() else text
    return ""


def detect_desktop_path() -> str:
    """定位真实的 Windows 桌面目录。

    优先 SHGetKnownFolderPath(FOLDERID_Desktop)，失败退回
    USERPROFILE\\Desktop，再退回用户主目录。
    """
    try:
        import ctypes
        from ctypes import wintypes

        class _GUID(ctypes.Structure):
            _fields_ = [
                ("Data1", wintypes.DWORD),
                ("Data2", wintypes.WORD),
                ("Data3", wintypes.WORD),
                ("Data4", ctypes.c_ubyte * 8),
            ]

        desktop = _GUID()
        desktop.Data1 = 0xB4BFCC3A
        desktop.Data2 = 0xDB2C
        desktop.Data3 = 0x424C
        desktop.Data4 = (ctypes.c_ubyte * 8)(
            0xB0, 0x29, 0x7F, 0xE9, 0x9A, 0x87, 0xC6, 0x41
        )

        shell32 = ctypes.windll.shell32
        func = shell32.SHGetKnownFolderPath
        func.argtypes = [
            ctypes.POINTER(_GUID),
            wintypes.DWORD,
            wintypes.HANDLE,
            ctypes.POINTER(ctypes.c_wchar_p),
        ]
        func.restype = ctypes.c_long
        out = ctypes.c_wchar_p()
        hr = int(func(ctypes.byref(desktop), 0, None, ctypes.byref(out)))
        if hr == 0 and out.value:
            path = str(out.value)
            try:
                ctypes.windll.ole32.CoTaskMemFree(ctypes.cast(out, ctypes.c_void_p))
            except Exception:
                pass
            if os.path.isdir(path):
                return path
    except Exception:
        pass

    profile = os.environ.get("USERPROFILE", "")
    if profile:
        candidate = os.path.join(profile, "Desktop")
        if os.path.isdir(candidate):
            return candidate
    return str(Path.home())


# ------------------------------------------------------------------ 桥接

class SettingsBridge(QObject):
    """设置界面的桥接对象。"""

    themeChanged = Signal(str)
    shortcutsChanged = Signal()
    categoriesChanged = Signal()
    dockButtonsChanged = Signal()
    settingsChanged = Signal()
    keyCaptured = Signal(str, str)
    messageChanged = Signal()
    capturingChanged = Signal()
    largeFileMbChanged = Signal()
    thumbCacheMbChanged = Signal()
    classificationChanged = Signal()
    classification = Property("QVariantMap", lambda self: self._config.classification,
                              notify=classificationChanged)

    @Slot(str, str)
    def setClassification(self, key, value):
        if value in CLASSIFICATION_OPTIONS.get(key, ()):
            self._config.classification[key] = value
            self._save()
            self.classificationChanged.emit()

    qualityModeChanged = Signal()
    #: 查看器翻页是否始终呈现原图（不渲染缩略图 / 低清预览）
    viewerOriginalNavChanged = Signal(bool)
    favoriteRootChanged = Signal()
    conflictChanged = Signal()
    #: 外观模式变化（system / light / dark）
    appearanceModeChanged = Signal(str)
    #: 侧边导航栏位置变化（left / right）
    navSideChanged = Signal(str)
    #: 侧边栏是否显示「查看器」入口
    navShowViewerChanged = Signal(bool)

    def __init__(self, config: Config, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._config = config
        self._window: Any = None
        self._capture_id = ""
        self._message = ""
        self._conflict_id = ""
        self._conflict_key = ""
        self._conflict_owner = ""
        self._filter_installed = False
        #: 上一次落盘是否失败：失败后所有「已设为…」提示都会标注未写入磁盘，
        #: 否则磁盘满 / 只读目录时界面会假报成功。
        self._save_failed = False

    # ---------------------------------------------------------------- 内部

    def _set_message(self, text: str) -> None:
        message = str(text or "")
        if message and self._save_failed and "保存失败" not in message:
            message += "（写入磁盘失败，重启后会恢复旧值）"
        if message == self._message:
            return
        self._message = message
        self.messageChanged.emit()

    @Slot()
    def clearMessage(self) -> None:  # noqa: N802
        """清除底部提示条文字（非冲突提示自动消失或手动关闭时调用）。"""
        self._set_message("")
        self._save_failed = False
        self._clear_conflict()

    def _save(self) -> bool:
        """写回配置并返回是否成功；失败时立刻给出中文提示。"""
        self._save_failed = False
        if self._config is None:
            return False
        try:
            ok = self._config.save()
        except Exception as exc:  # pragma: no cover - save 自身不抛，这里兜底
            self._save_failed = True
            self._set_message(f"保存失败：{exc}")
            return False
        if ok is False:
            # Config.save() 把异常吞成 False：以前这里忽略返回值，
            # 界面照样提示「已保存」，实际什么都没写进去。
            self._save_failed = True
            self._set_message(
                "保存失败：配置文件无法写入（磁盘已满或被占用），本次设置只在当前运行中生效")
            return False
        return True

    def _shortcuts(self) -> dict[str, str]:
        if self._config is None:
            return dict(DEFAULT_SHORTCUTS)
        return dict(self._config.shortcuts)

    def _categories(self) -> list[dict]:
        """config 里的动态收藏分类（防御式拷贝）。"""
        if self._config is None:
            return []
        cats = getattr(self._config, "favorite_categories", None)
        if not isinstance(cats, list):
            return []
        return [dict(c) for c in cats if isinstance(c, dict)]

    def _shortcut_labels(self) -> dict[str, str]:
        """快捷键 id -> 中文标签（基础动作 + 动态收藏分类）。"""
        out = dict(SHORTCUT_LABELS)
        for cat in self._categories():
            cid = str(cat.get("id", ""))
            if cid:
                out[category_key(cid)] = str(cat.get("name", cid))
        return out

    def _default_shortcuts_for(self, cats: list[dict]) -> dict[str, str]:
        """按当前分类生成默认快捷键表（基础 + favcat_<id>）。"""
        out = dict(DEFAULT_SHORTCUTS)
        for cat in cats:
            cid = str(cat.get("id", ""))
            if cid:
                out[category_key(cid)] = DEFAULT_CATEGORY_SHORTCUTS.get(cid, "")
        return out

    @staticmethod
    def _category_name_error(name: str, cats: list[dict],
                             exclude_id: str = "") -> str:
        """校验分类名能否作为收藏根目录下的文件夹名；返回中文错误或空串。

        分类名会直接拼成收藏目标路径，必须拦截路径分隔符、``..``、Windows
        保留设备名与同名分类，避免写到收藏根目录之外或两个分类共用目录。
        """
        text = str(name or "").strip()
        if not text:
            return "分类名称不能为空"
        if len(text) > 80:
            return "分类名称过长（最多 80 个字符）"
        if any(ch in '<>:"/\\|?*' for ch in text) or any(ord(ch) < 32 for ch in text):
            return "分类名称不能包含 < > : \" / \\ | ? * 或控制字符"
        if text in (".", "..") or text.endswith((" ", ".")):
            return "分类名称不能以空格或句点结尾"
        stem = text.split(".", 1)[0].strip().upper()
        reserved = ({"CON", "PRN", "AUX", "NUL"}
                    | {"COM%d" % i for i in range(1, 10)}
                    | {"LPT%d" % i for i in range(1, 10)})
        if stem in reserved:
            return "分类名称与系统保留名冲突"
        for cat in cats:
            cid = str(cat.get("id", ""))
            if cid == exclude_id:
                continue
            if str(cat.get("name", "")).strip().casefold() == text.casefold():
                return "已存在同名分类，请换一个名称"
        return ""

    # ---------------------------------------------------------------- 属性

    def _get_theme(self) -> str:
        if self._config is None:
            return "blueWhite"
        return str(self._config.theme or "blueWhite")

    def _get_theme_list(self) -> list:
        return [dict(t) for t in THEMES]

    def _get_shortcuts(self) -> dict:
        return self._shortcuts()

    def _get_shortcut_list(self) -> list:
        result = []
        labels = self._shortcut_labels()
        shortcuts = self._shortcuts()
        for key, label in labels.items():
            result.append({
                "id": key,
                "label": label,
                "key": shortcuts.get(key, ""),
            })
        return result

    def _get_category_list(self) -> list:
        shortcuts = self._shortcuts()
        out = []
        for cat in self._categories():
            cid = str(cat.get("id", ""))
            binding = str(shortcuts.get(category_key(cid), ""))
            out.append({
                "id": cid,
                "name": str(cat.get("name", "")),
                "mode": str(cat.get("mode", "move")),
                "shortcut": binding,
                "shortcutLabel": key_label(binding),
            })
        return out

    def _get_quality_mode(self) -> str:
        if self._config is None:
            return "auto"
        return str(self._config.quality_mode or "auto")

    def _get_viewer_original_nav(self) -> bool:
        if self._config is None:
            return True
        return bool(getattr(self._config, "viewer_original_nav", True))

    def _get_favorite_root(self) -> str:
        if self._config is None:
            return ""
        return str(self._config.favorite_root or "")

    def _get_large_file_mb(self) -> int:
        if self._config is None:
            return 1280
        return int(self._config.large_file_mb)

    def _get_thumb_cache_mb(self) -> int:
        if self._config is None:
            return 2048
        return int(self._config.thumb_cache_mb)

    def _get_appearance_mode(self) -> str:
        if self._config is None:
            return "system"
        return str(self._config.appearance_mode or "system")

    def _get_nav_side(self) -> str:
        if self._config is None:
            return "left"
        return str(getattr(self._config, "nav_side", "left") or "left")

    def _get_nav_show_viewer(self) -> bool:
        if self._config is None:
            return True
        return bool(getattr(self._config, "nav_show_viewer", True))

    def _get_capturing(self) -> str:
        return self._capture_id

    def _get_message(self) -> str:
        return self._message

    def _get_conflict_id(self) -> str:
        return self._conflict_id

    def _get_conflict_key(self) -> str:
        return self._conflict_key

    def _get_conflict_owner(self) -> str:
        return self._conflict_owner

    def _get_dock_buttons(self) -> list:
        if self._config is None:
            return list(DEFAULT_DOCK_BUTTONS)
        return [str(x) for x in (self._config.dock_buttons or [])]

    def _get_dock_actions(self) -> list:
        return [dict(a) for a in DOCK_ACTIONS]

    theme = Property(str, _get_theme, notify=themeChanged)
    themeList = Property("QVariantList", _get_theme_list, constant=True)
    shortcuts = Property("QVariantMap", _get_shortcuts, notify=shortcutsChanged)
    shortcutList = Property("QVariantList", _get_shortcut_list,
                            notify=shortcutsChanged)
    categoryList = Property("QVariantList", _get_category_list,
                            notify=categoriesChanged)
    qualityMode = Property(str, _get_quality_mode, notify=qualityModeChanged)
    viewerOriginalNav = Property(bool, _get_viewer_original_nav,
                                 notify=viewerOriginalNavChanged)
    favoriteRoot = Property(str, _get_favorite_root, notify=favoriteRootChanged)
    largeFileMb = Property(int, _get_large_file_mb, notify=largeFileMbChanged)
    thumbCacheMb = Property(int, _get_thumb_cache_mb, notify=thumbCacheMbChanged)
    lightTone = Property(int, lambda self: getattr(self._config, "light_tone", 50), notify=settingsChanged)
    darkTone = Property(int, lambda self: getattr(self._config, "dark_tone", 50), notify=settingsChanged)

    glassClarity = Property(int, lambda self: getattr(self._config, "glass_clarity", 82), notify=settingsChanged)

    @Slot(int)
    def setGlassClarity(self, value):
        value = max(0, min(100, value))
        if self._config is None or self._config.glass_clarity == value:
            return
        self._config.glass_clarity = value
        self._save()
        self.settingsChanged.emit()

    @Slot(bool, int)
    def setTone(self, dark, value):
        if self._config is None:
            return
        setattr(self._config, "dark_tone" if dark else "light_tone", max(0, min(100, value)))
        self._save()
        self.settingsChanged.emit()

    appearanceMode = Property(str, _get_appearance_mode, notify=appearanceModeChanged)
    navSide = Property(str, _get_nav_side, notify=navSideChanged)
    navShowViewer = Property(bool, _get_nav_show_viewer,
                             notify=navShowViewerChanged)
    dockButtons = Property("QVariantList", _get_dock_buttons,
                           notify=dockButtonsChanged)
    dockActions = Property("QVariantList", _get_dock_actions, constant=True)
    capturing = Property(str, _get_capturing, notify=capturingChanged)
    message = Property(str, _get_message, notify=messageChanged)
    conflictId = Property(str, _get_conflict_id, notify=conflictChanged)
    conflictKey = Property(str, _get_conflict_key, notify=conflictChanged)
    conflictOwner = Property(str, _get_conflict_owner, notify=conflictChanged)

    # ---------------------------------------------------------------- 槽

    @Slot(str)
    def setTheme(self, name: str) -> None:  # noqa: N802
        try:
            theme = str(name or "").strip()
            if theme not in THEME_IDS:
                self._set_message(f"未知主题「{theme}」")
                return
            if self._config is not None:
                self._config.theme = theme
            self._save()
            self.themeChanged.emit(theme)
            self.settingsChanged.emit()
            label = next((t["label"] for t in THEMES if t["id"] == theme), theme)
            self._set_message(f"已切换到「{label}」主题")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"切换主题失败：{exc}")

    @Slot(str)
    def setAppearanceMode(self, mode: str) -> None:  # noqa: N802
        """外观模式：system（跟随系统）/ light / dark。"""
        try:
            value = str(mode or "").strip().lower()
            if value not in APPEARANCE_MODES:
                self._set_message(f"未知外观模式「{value}」")
                return
            if self._config is not None:
                self._config.appearance_mode = value
            self._save()
            self.appearanceModeChanged.emit(value)
            self.settingsChanged.emit()
            names = {"system": "跟随系统", "light": "浅色", "dark": "深色"}
            self._set_message(f"外观已设为「{names.get(value, value)}」")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置外观失败：{exc}")

    @Slot(str)
    def setNavSide(self, side: str) -> None:  # noqa: N802
        """侧边导航栏位置：left / right。"""
        try:
            value = str(side or "").strip().lower()
            if value not in NAV_SIDES:
                self._set_message(f"未知导航栏位置「{value}」")
                return
            if self._config is not None:
                self._config.nav_side = value
            self._save()
            self.navSideChanged.emit(value)
            self.settingsChanged.emit()
            names = {"left": "左侧", "right": "右侧"}
            self._set_message(f"导航栏已移到{names.get(value, value)}")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置导航栏位置失败：{exc}")

    @Slot(bool)
    def setNavShowViewer(self, show: bool) -> None:  # noqa: N802
        """侧边栏是否显示「查看器」入口。"""
        try:
            value = bool(show)
            if self._config is not None:
                self._config.nav_show_viewer = value
            self._save()
            self.navShowViewerChanged.emit(value)
            self.settingsChanged.emit()
            self._set_message("侧边栏已显示查看器入口" if value
                              else "侧边栏已隐藏查看器入口")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置侧边栏查看器入口失败：{exc}")

    @Slot(str)
    def setQualityMode(self, mode: str) -> None:  # noqa: N802
        try:
            value = str(mode or "").strip()
            if value not in QUALITY_MODES:
                self._set_message(f"未知画质模式「{value}」")
                return
            if self._config is not None:
                self._config.quality_mode = value
            self._save()
            self.qualityModeChanged.emit()
            self.settingsChanged.emit()
            names = {"auto": "自动", "high": "高", "medium": "中", "low": "低"}
            self._set_message(f"画质模式已设为「{names.get(value, value)}」")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置画质模式失败：{exc}")

    @Slot(bool)
    def setViewerOriginalNav(self, enabled: bool) -> None:  # noqa: N802
        """查看器翻页是否始终呈现原图：开启后不渲染缩略图 / 低清预览。"""
        try:
            value = bool(enabled)
            if self._config is not None:
                self._config.viewer_original_nav = value
            self._save()
            self.viewerOriginalNavChanged.emit(value)
            self.settingsChanged.emit()
            self._set_message("翻页已设为始终呈现原图" if value
                              else "翻页已允许低清预览占位")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置始终呈现原图失败：{exc}")

    @Slot(str)
    def setFavoriteRoot(self, path: str) -> None:  # noqa: N802
        try:
            value = str(path or "").strip()
            if not value:
                self._set_message("收藏目录不能为空")
                return
            if not os.path.isdir(value):
                self._set_message(f"目录不存在：{value}")
                return
            if self._config is not None:
                self._config.favorite_root = value
            self._save()
            self.favoriteRootChanged.emit()
            self.settingsChanged.emit()
            self._set_message(f"收藏目录已设为「{value}」")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置收藏目录失败：{exc}")

    @Slot(result=str)
    def pickFavoriteRoot(self) -> str:
        """弹原生目录选择框；返回选中路径，取消返回空串。"""
        try:
            from PySide6.QtWidgets import QFileDialog

            # parent 必须是 QWidget；self._window 是 QQuickWindow，传进去会抛
            # TypeError，所以这里传 None（与 AppBridge.pickFolder 保持一致）。
            start = self._get_favorite_root() or detect_desktop_path()
            folder = QFileDialog.getExistingDirectory(None, "选择收藏目录", start)
        except Exception as exc:
            self._set_message(f"打开目录选择失败：{exc}")
            return ""
        if not folder:
            self._set_message("已取消选择，收藏目录未更改")
            return ""
        self.setFavoriteRoot(str(folder))
        return str(folder)

    @Slot(int)
    def setLargeFileMb(self, mb: int) -> None:  # noqa: N802
        try:
            value = int(mb)
            value = max(LARGE_FILE_MIN, min(LARGE_FILE_MAX, value))
            if self._config is not None:
                self._config.large_file_mb = value
            self._save()
            self.largeFileMbChanged.emit()
            self.settingsChanged.emit()
            self._set_message(f"大文件阈值已设为 {value} MB")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置大文件阈值失败：{exc}")

    @Slot(int)
    def setThumbCacheMb(self, mb: int) -> None:  # noqa: N802
        try:
            value = int(mb)
            value = max(THUMB_CACHE_MIN, min(THUMB_CACHE_MAX, value))
            if self._config is not None:
                self._config.thumb_cache_mb = value
            self._save()
            self.thumbCacheMbChanged.emit()
            self.settingsChanged.emit()
            self._set_message(f"缩略图缓存已设为 {value} MB")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"设置缩略图缓存失败：{exc}")

    @Slot(str)
    def beginCapture(self, id: str) -> None:  # noqa: N802
        """进入按键捕获态：下一次按键会被吃掉并转换。"""
        try:
            key_id = str(id or "").strip()
            labels = self._shortcut_labels()
            if key_id not in labels:
                self._set_message(f"未知的快捷键项「{key_id}」")
                return
            self._capture_id = key_id
            self.capturingChanged.emit()
            self._clear_conflict()
            label = labels.get(key_id, key_id)
            self._set_message(f"请按下要用于「{label}」的按键…")
            self._install_filter()
        except Exception as exc:  # pragma: no cover
            self._set_message(f"无法开始捕获：{exc}")

    @Slot()
    def cancelCapture(self) -> None:
        try:
            if self._capture_id:
                label = self._shortcut_labels().get(self._capture_id, self._capture_id)
                self._capture_id = ""
                self.capturingChanged.emit()
                self._remove_filter()
                self._set_message(f"已取消修改「{label}」的快捷键")
            self._clear_conflict()
        except Exception as exc:  # pragma: no cover
            self._set_message(f"取消捕获失败：{exc}")

    @Slot(str, str)
    def forceAssign(self, id: str, keyName: str) -> None:  # noqa: N802
        """显式覆盖：即使与其它快捷键冲突也写入。"""
        try:
            key_id = str(id or "").strip()
            name = normalize_shortcut_value(str(keyName or ""))
            labels = self._shortcut_labels()
            if key_id not in labels:
                self._set_message(f"未知的快捷键项「{key_id}」")
                return
            if not is_valid_key(name):
                self._set_message(f"不支持的按键「{name}」")
                return
            if self._config is None:
                return
            self._config.shortcuts[key_id] = name
            self._save()
            self._capture_id = ""
            self.capturingChanged.emit()
            self._remove_filter()
            self.shortcutsChanged.emit()
            self.settingsChanged.emit()
            self.keyCaptured.emit(key_id, name)
            self._clear_conflict()
            self._set_message(
                f"「{labels.get(key_id, key_id)}」已设为 {key_label(name)}"
            )
        except Exception as exc:  # pragma: no cover
            self._set_message(f"覆盖快捷键失败：{exc}")

    @Slot()
    def resetDockButtons(self) -> None:  # noqa: N802
        self._set_dock_buttons(list(DEFAULT_DOCK_BUTTONS))
        self._set_message("已恢复默认工具坞")

    def _set_dock_buttons(self, buttons: list) -> None:
        valid = {a["id"] for a in DOCK_ACTIONS}
        out: list[str] = []
        for item in buttons:
            key = str(item or "").strip()
            if key in valid and key not in out:
                out.append(key)
        if self._config is not None:
            self._config.dock_buttons = out
        self._save()
        self.dockButtonsChanged.emit()
        self.settingsChanged.emit()

    @Slot(str)
    def addDockButton(self, action_id: str) -> None:  # noqa: N802
        cur = self._get_dock_buttons()
        key = str(action_id or "").strip()
        if key and key not in cur:
            cur.append(key)
            self._set_dock_buttons(cur)

    @Slot(int)
    def removeDockButton(self, index: int) -> None:  # noqa: N802
        cur = self._get_dock_buttons()
        idx = int(index)
        if 0 <= idx < len(cur):
            cur.pop(idx)
            self._set_dock_buttons(cur)

    @Slot(int, int)
    def moveDockButton(self, from_index: int, to_index: int) -> None:  # noqa: N802
        cur = self._get_dock_buttons()
        a, b = int(from_index), int(to_index)
        if 0 <= a < len(cur) and 0 <= b < len(cur) and a != b:
            cur.insert(b, cur.pop(a))
            self._set_dock_buttons(cur)

    @Slot()
    def resetShortcuts(self) -> None:
        try:
            if self._config is None:
                return
            self._config.shortcuts = self._default_shortcuts_for(self._categories())
            self._save()
            self.shortcutsChanged.emit()
            self.settingsChanged.emit()
            self._set_message("已恢复默认快捷键")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"恢复默认快捷键失败：{exc}")

    # ---------------------------------------------------------------- 收藏分类

    @Slot(str, result=str)
    def addCategory(self, name: str) -> str:  # noqa: N802
        """新建收藏分类，返回新分类 id；失败返回空串。"""
        try:
            if self._config is None:
                return ""
            cats = self._categories()
            base = str(name or "").strip() or "新分类"
            error = self._category_name_error(base, cats)
            if error:
                self._set_message(error)
                return ""
            existing = {str(c.get("id", "")) for c in cats}
            n = 1
            while ("cat%d" % n) in existing:
                n += 1
            cid = "cat%d" % n
            cats.append({"id": cid, "name": base, "mode": "move"})
            self._config.favorite_categories = cats
            self._config.shortcuts.setdefault(category_key(cid), "")
            self._save()
            self.categoriesChanged.emit()
            self.shortcutsChanged.emit()
            self.settingsChanged.emit()
            self._set_message(f"已创建分类「{base}」")
            return cid
        except Exception as exc:  # pragma: no cover
            self._set_message(f"创建分类失败：{exc}")
            return ""

    @Slot(str, str, str)
    def updateCategory(self, catId: str, name: str, mode: str) -> None:  # noqa: N802
        """修改分类名称 / 处理模式（move 移动 · copy 复制保留）。"""
        try:
            cid = str(catId or "").strip()
            cats = self._categories()
            found = False
            for cat in cats:
                if str(cat.get("id", "")) == cid:
                    found = True
                    new_name = str(name or "").strip()
                    if new_name:
                        error = self._category_name_error(new_name, cats, cid)
                        if error:
                            self._set_message(error)
                            return
                        cat["name"] = new_name
                    new_mode = str(mode or "move").strip().lower()
                    cat["mode"] = new_mode if new_mode in ("move", "copy") else "move"
                    break
            if not found:
                self._set_message(f"未找到分类「{cid}」")
                return
            self._config.favorite_categories = cats
            self._save()
            self.categoriesChanged.emit()
            self.shortcutsChanged.emit()
            self.settingsChanged.emit()
            self._set_message("分类已更新")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"更新分类失败：{exc}")

    @Slot(str)
    def removeCategory(self, catId: str) -> None:  # noqa: N802
        """删除分类并解绑其快捷键；已打的收藏标记会回退到默认「收藏」目标。"""
        try:
            cid = str(catId or "").strip()
            cats = [c for c in self._categories()
                    if str(c.get("id", "")) != cid]
            if len(cats) == len(self._categories()):
                self._set_message(f"未找到分类「{cid}」")
                return
            if not cats:
                self._set_message("至少保留一个收藏分类")
                return
            self._config.favorite_categories = cats
            self._config.shortcuts.pop(category_key(cid), None)
            self._save()
            self.categoriesChanged.emit()
            self.shortcutsChanged.emit()
            self.settingsChanged.emit()
            self._set_message("分类已删除")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"删除分类失败：{exc}")

    @Slot()
    def resetCategories(self) -> None:  # noqa: N802
        """恢复默认收藏分类与默认快捷键。"""
        try:
            if self._config is None:
                return
            self._config.favorite_categories = [
                dict(c) for c in DEFAULT_CATEGORIES
            ]
            self._config.shortcuts = self._default_shortcuts_for(
                self._config.favorite_categories)
            self._save()
            self.categoriesChanged.emit()
            self.shortcutsChanged.emit()
            self.settingsChanged.emit()
            self._set_message("已恢复默认收藏分类")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"恢复默认分类失败：{exc}")

    @Slot()
    def resetAll(self) -> None:
        try:
            if self._config is None:
                return
            self._config.reset()
            self.classificationChanged.emit()
            detected = self.detectDesktop()
            if detected and os.path.isdir(detected):
                self._config.favorite_root = detected
            self._save()
            self._capture_id = ""
            self.capturingChanged.emit()
            self._remove_filter()
            self.themeChanged.emit(self._get_theme())
            self.shortcutsChanged.emit()
            self.qualityModeChanged.emit()
            self.viewerOriginalNavChanged.emit(self._get_viewer_original_nav())
            self.favoriteRootChanged.emit()
            self.largeFileMbChanged.emit()
            self.thumbCacheMbChanged.emit()
            self.appearanceModeChanged.emit(self._get_appearance_mode())
            self.navSideChanged.emit(self._get_nav_side())
            self.navShowViewerChanged.emit(self._get_nav_show_viewer())
            self.categoriesChanged.emit()
            self.dockButtonsChanged.emit()
            self.settingsChanged.emit()
            self._clear_conflict()
            self._set_message("已恢复全部默认设置")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"恢复默认设置失败：{exc}")

    @Slot()
    def save(self) -> None:
        try:
            self._save()
            self._set_message("设置已保存")
        except Exception as exc:  # pragma: no cover
            self._set_message(f"保存失败：{exc}")

    @Slot(str, result=str)
    def keyLabel(self, keyName: str) -> str:  # noqa: N802
        try:
            return key_label(str(keyName or ""))
        except Exception:
            return str(keyName or "")

    @Slot(result=str)
    def detectDesktop(self) -> str:  # noqa: N802
        """返回本机真实的桌面目录。"""
        try:
            return detect_desktop_path()
        except Exception:
            return str(Path.home())

    # ---------------------------------------------------------------- 窗口

    def attachWindow(self, window: Any) -> None:
        """把窗口交给桥接对象（用于捕获事件过滤与原生对话框的父窗口）。"""
        self._window = window

    # ---------------------------------------------------------------- 事件

    def _install_filter(self) -> None:
        if self._window is None or self._filter_installed:
            return
        try:
            self._window.installEventFilter(self)
            self._filter_installed = True
        except Exception:
            self._filter_installed = False

    def _remove_filter(self) -> None:
        if not self._filter_installed or self._window is None:
            self._filter_installed = False
            return
        try:
            self._window.removeEventFilter(self)
        except Exception:
            pass
        self._filter_installed = False

    def _clear_conflict(self) -> None:
        if self._conflict_id or self._conflict_key or self._conflict_owner:
            self._conflict_id = ""
            self._conflict_key = ""
            self._conflict_owner = ""
            self.conflictChanged.emit()

    def eventFilter(self, obj: QObject, event: QEvent) -> bool:  # noqa: N802
        if not self._capture_id:
            return False
        etype = event.type()
        if etype == QEvent.Type.KeyRelease:
            # 必须吃掉 KeyRelease，否则 Windows 会弹出 Alt 的系统菜单
            try:
                key = int(event.key())
            except Exception:
                key = 0
            if key in (int(Qt.Key.Key_Alt), int(Qt.Key.Key_AltGr),
                       int(Qt.Key.Key_Control), int(Qt.Key.Key_Shift)):
                return True
            return False
        if etype != QEvent.Type.KeyPress:
            return False

        name = event_key_name(event)
        labels = self._shortcut_labels()
        target = self._capture_id
        self._capture_id = ""
        self.capturingChanged.emit()
        self._remove_filter()

        # Esc 语义为「取消修改」，不能当成新按键写入（与设置页提示一致）
        if name in ("Escape", "Esc"):
            label = labels.get(target, target)
            self._set_message(f"已取消修改「{label}」的快捷键")
            return True

        if not name or not is_valid_key(name):
            self._set_message(
                f"不支持的按键「{name or '未知'}」，请使用单字符、F1-F12 或常用控制键"
            )
            return True

        owner = ""
        wanted_key = normalize_shortcut_value(name)
        for other, binding in self._shortcuts().items():
            if other != target and normalize_shortcut_value(binding) == wanted_key:
                owner = other
                break

        if owner:
            self._conflict_id = target
            self._conflict_key = name
            self._conflict_owner = owner
            self.conflictChanged.emit()
            self._set_message(
                f"「{labels.get(owner, owner)}」已占用 {key_label(name)} 键，"
                f"「{labels.get(target, target)}」未更改"
            )
            return True

        try:
            if self._config is not None:
                self._config.shortcuts[target] = name
            self._save()
            self.shortcutsChanged.emit()
            self.settingsChanged.emit()
            self.keyCaptured.emit(target, name)
            self._clear_conflict()
            self._set_message(
                f"「{labels.get(target, target)}」已设为 {key_label(name)}"
            )
        except Exception as exc:  # pragma: no cover
            self._set_message(f"保存快捷键失败：{exc}")
        return True
