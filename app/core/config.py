"""应用配置：默认值、读写、原子保存。"""

from __future__ import annotations

import json
import os
import shutil
import tempfile
import threading
import time
from pathlib import Path

#: 同一进程内可能有多个 Config 实例；保存时串行化，避免共用临时文件互相踩。
_SAVE_LOCK = threading.RLock()

CONFIG_DIR_NAME = ".photo_viewer"
CLASSIFICATION_OPTIONS = {
    "storage": ("virtual", "physical"),
    "opening": ("viewer", "inline", "floating", "workspace"),
    "scope": ("current", "group", "ask", "inside"),
    "stack": ("natural", "aligned"),
    "folder": ("windows", "tiles"),
    "animation": ("adaptive", "fast", "off"),
}


def classification_options(values=None):
    data = values if isinstance(values, dict) else {}
    return {key: data[key] if data.get(key) in choices else choices[0]
            for key, choices in CLASSIFICATION_OPTIONS.items()}


CONFIG_FILE_NAME = "config.json"

#: 基础快捷键（不含动态收藏分类）。
#: 方向键默认映射（用户要求：右手放小键盘/方向键也能一路审图）
#: 左 = 上一张，右 = 下一张，上 = 撤销，下 = 标记删除。
DEFAULT_SHORTCUTS: dict[str, str] = {
    "prev": "Left",
    "next": "Right",
    "mark_delete": "Down",
    "mark_pending": "P",
    "undo": "Up",
    "back": "Escape",
}

#: 基础动作键：冲突消解时优先于收藏分类键，避免分类键抢走翻页 / 删除。
BASE_SHORTCUT_KEYS: tuple[str, ...] = (
    "prev",
    "next",
    "mark_delete",
    "mark_pending",
    "undo",
    "back",
)

#: 收藏分类键前缀：分类 id 为 ``deliver`` 时，快捷键键名为 ``favcat_deliver``。
CATEGORY_KEY_PREFIX = "favcat_"

#: 默认收藏分类（真正可自定义的分类管理）。
#: ``mode``：``move`` = 处理时移动到分类文件夹；``copy`` = 复制并保留原文件。
DEFAULT_CATEGORIES: list[dict[str, str]] = [
    {"id": "deliver", "name": "待交付文件", "mode": "move"},
    {"id": "select", "name": "精选作品", "mode": "move"},
    {"id": "trash", "name": "废片", "mode": "move"},
    {"id": "retouch", "name": "待后期处理", "mode": "move"},
]

#: 默认分类快捷键（与 DEFAULT_CATEGORIES 一一对应）。
DEFAULT_CATEGORY_SHORTCUTS: dict[str, str] = {
    "deliver": "1",
    "select": "2",
    "trash": "M",
    "retouch": "3",
}


def category_key(category_id: str) -> str:
    """分类 id -> 快捷键键名。"""
    return CATEGORY_KEY_PREFIX + str(category_id)


def normalize_shortcut_value(value: str) -> str:
    """把用户录入的按键名规整为与 QKeyEvent 捕获结果一致的写法。

    字母键不区分大小写（``a`` 与 ``A`` 是同一个物理键），统一存成大写，
    这样保存到配置、冲突检测和界面显示时都只有一种形态。
    """
    text = str(value or "").strip()
    if len(text) == 1 and text.isalpha():
        return text.upper()
    return text


def _default_shortcuts() -> dict[str, str]:
    """默认快捷键 = 基础键 + 默认分类键。"""
    result = dict(DEFAULT_SHORTCUTS)
    for cat in DEFAULT_CATEGORIES:
        key = category_key(cat["id"])
        result[key] = DEFAULT_CATEGORY_SHORTCUTS.get(cat["id"], "")
    return result

#: 右下角工具坞默认按钮（动作 id 顺序）
DEFAULT_DOCK_BUTTONS: list[str] = ["review", "viewer", "undo", "settings"]

#: 工具坞允许出现的动作 id（与 SettingsBridge.DOCK_ACTIONS 保持一致）。
VALID_DOCK_BUTTONS: frozenset[str] = frozenset(
    {"review", "viewer", "undo", "settings", "markDelete", "selectAll"}
)

#: 允许的主题 id（与 app/bridge/settings_bridge.py 的 THEME_IDS 保持一致）
THEME_IDS: frozenset[str] = frozenset(
    {
        "blueWhite",
        "orangeWhite",
        "mintFresh",
        "sakura",
        "warmSand",
        "violet",
        "darkMidnight",
        "graphite",
    }
)

#: 允许的画质模式（与 app/core/perf.py 的 QUALITY_MODES 保持一致）
QUALITY_MODES: tuple[str, ...] = ("auto", "high", "medium", "low")

#: 阈值范围（MB）
LARGE_FILE_MB_MIN, LARGE_FILE_MB_MAX = 1, 1048576
THUMB_CACHE_MB_MIN, THUMB_CACHE_MB_MAX = 64, 65536


def _default_favorite_root() -> str:
    """返回真实桌面目录的绝对路径；失败时逐级退回，永不抛异常。

    Windows 上桌面可能被重定向（OneDrive / 自定义位置），因此优先调用
    SHGetKnownFolderPath(FOLDERID_Desktop) 拿系统认定的真实桌面；
    拿不到再依次退回 %USERPROFILE%\\Desktop、~/Desktop、~。
    每一级都要求目录真实存在，最终返回绝对路径字符串。
    """
    candidates: list[Path] = []

    # 1) Windows 已知文件夹 API：获取被重定向后的真实桌面
    try:
        import ctypes
        from ctypes import wintypes

        class _GUID(ctypes.Structure):
            _fields_ = [
                ("Data1", ctypes.c_ulong),
                ("Data2", ctypes.c_ushort),
                ("Data3", ctypes.c_ushort),
                ("Data4", ctypes.c_ubyte * 8),
            ]

        # FOLDERID_Desktop = {B4BFCC3A-DB2C-424C-B029-7FE99A87C641}
        guid = _GUID(
            0xB4BFCC3A,
            0xDB2C,
            0x424C,
            (ctypes.c_ubyte * 8)(0xB0, 0x29, 0x7F, 0xE9, 0x9A, 0x87, 0xC6, 0x41),
        )
        buf = ctypes.c_wchar_p()
        shell32 = ctypes.windll.shell32
        shell32.SHGetKnownFolderPath.argtypes = [
            ctypes.POINTER(_GUID),
            wintypes.DWORD,
            wintypes.HANDLE,
            ctypes.POINTER(ctypes.c_wchar_p),
        ]
        shell32.SHGetKnownFolderPath.restype = ctypes.c_long
        hr = shell32.SHGetKnownFolderPath(
            ctypes.byref(guid), 0, None, ctypes.byref(buf)
        )
        desktop = buf.value  # 先取出字符串，再释放原生内存
        if desktop:
            # 必须释放 SHGetKnownFolderPath 返回的 PWSTR，避免内存泄漏
            ctypes.windll.ole32.CoTaskMemFree(ctypes.cast(buf, ctypes.c_void_p))
            if hr == 0:
                candidates.append(Path(desktop))
    except Exception:
        pass

    # 2) 环境变量 %USERPROFILE%\Desktop
    try:
        user_profile = os.environ.get("USERPROFILE")
        if user_profile:
            candidates.append(Path(user_profile) / "Desktop")
    except Exception:
        pass

    # 3) Path.home()/Desktop，最后退回 Path.home()
    try:
        home = Path.home()
        candidates.append(home / "Desktop")
        candidates.append(home)
    except Exception:
        pass

    for path in candidates:
        try:
            if path.is_dir():
                return str(path.resolve())
        except Exception:
            continue

    try:
        return str(Path.home().resolve())
    except Exception:
        return ""


def _default_config_path() -> Path:
    return Path.home() / CONFIG_DIR_NAME / CONFIG_FILE_NAME


def _defaults() -> dict[str, object]:
    return {
        "theme": "blueWhite",
        "shortcuts": _default_shortcuts(),
        "favorite_categories": [dict(c) for c in DEFAULT_CATEGORIES],
        "favorite_root": _default_favorite_root(),
        "large_file_mb": 1280,
        "quality_mode": "auto",
        # 查看器翻页始终按原图解码显示（不渲染缩略图 / 低清预览），默认开启
        "viewer_original_nav": True,
        "thumb_cache_mb": 2048,
        "window_geometry": "",
        "last_root": "",
        # 导航栏位置：left / right；以及是否在侧边栏显示「查看器」入口
        "nav_side": "left",
        "nav_show_viewer": True,
        # 外观：system（跟随系统）/ light / dark
        "light_tone": 50,
        "dark_tone": 50,
        "glass_clarity": 82,
        "appearance_mode": "system",
        # 侧边导航栏位置：left / right
        # 侧边栏是否显示「查看器」入口
        # 最近使用的工作目录（最多 12 个，新的在前）
        "recent_dirs": [],
        "dock_buttons": list(DEFAULT_DOCK_BUTTONS),
    }


class Config:
    """应用配置。属性可读可写，load/save 永不抛异常。"""

    def __init__(self) -> None:
        self.classification = classification_options()
        self.path: Path = _default_config_path()
        self.theme: str = "blueWhite"
        self.shortcuts: dict[str, str] = _default_shortcuts()
        self.favorite_categories: list[dict[str, str]] = [
            dict(c) for c in DEFAULT_CATEGORIES
        ]
        self.favorite_root: str = _default_favorite_root()
        self.large_file_mb: int = 1280
        self.quality_mode: str = "auto"
        self.viewer_original_nav: bool = True
        self.thumb_cache_mb: int = 2048
        self.window_geometry: str = ""
        self.last_root: str = ""
        self.nav_side: str = "left"
        self.nav_show_viewer: bool = True
        self.light_tone = 50
        self.dark_tone = 50
        self.glass_clarity = 82
        self.appearance_mode: str = "system"
        self.recent_dirs: list[str] = []
        self.dock_buttons: list[str] = list(DEFAULT_DOCK_BUTTONS)
        self.load()

    # ------------------------------------------------------------ 内部工具

    @staticmethod
    def _as_str(value: object, fallback: str) -> str:
        return value if isinstance(value, str) else fallback

    @staticmethod
    def _as_int(value: object, fallback: int) -> int:
        if isinstance(value, bool):
            return fallback
        if isinstance(value, int):
            return value
        if isinstance(value, float) and value.is_integer():
            return int(value)
        return fallback

    @staticmethod
    def _clamp_int(value: object, fallback: int, low: int, high: int) -> int:
        """把整数配置夹到 [low, high]；非整数 / 布尔一律用 fallback。"""
        num = Config._as_int(value, fallback)
        return max(low, min(high, num))

    @staticmethod
    def _as_shortcuts(value: object,
                      extra_keys: list[str] | None = None) -> dict[str, str]:
        """规整快捷键表。

        ``extra_keys`` 是动态收藏分类键（``favcat_<id>``）。它们与基础键
        共用同一张表，但冲突消解时**基础动作优先**，避免分类键抢走
        翻页 / 删除 / 撤销。分类键之间按传入顺序保留靠前者。
        """
        extras = [k for k in (extra_keys or []) if isinstance(k, str) and k]
        result = dict(DEFAULT_SHORTCUTS)
        # 默认分类键的默认值
        for cat in DEFAULT_CATEGORIES:
            key = category_key(cat["id"])
            if key in extras:
                result[key] = DEFAULT_CATEGORY_SHORTCUTS.get(cat["id"], "")
        if isinstance(value, dict):
            for key, val in value.items():
                if not (isinstance(key, str) and isinstance(val, str)):
                    continue
                if key in result or key in extras:
                    result[key] = normalize_shortcut_value(val)
        for key in extras:
            result[key] = normalize_shortcut_value(result.get(key, ""))

        # 旧配置可能已把 P 分配给其他操作。
        if isinstance(value, dict) and "mark_pending" not in value and any(
            key != "mark_pending" and val == result["mark_pending"]
            for key, val in result.items()
        ):
            result["mark_pending"] = ""

        order = list(BASE_SHORTCUT_KEYS) + [k for k in extras
                                            if k not in BASE_SHORTCUT_KEYS]
        by_key: dict[str, list[str]] = {}
        for key, val in result.items():
            if val:
                # 单字符按键统一大写后再比较，避免 a / A 被视为两个键。
                by_key.setdefault(normalize_shortcut_value(val), []).append(key)
        for val, keys in by_key.items():
            if len(keys) <= 1:
                continue

            def _rank(k: str) -> tuple[int, int]:
                is_base = k in BASE_SHORTCUT_KEYS
                idx = order.index(k) if k in order else len(order)
                return (0 if is_base else 1, idx)

            for k in sorted(keys, key=_rank)[1:]:
                result[k] = ""
        return result

    @staticmethod
    def _migrate_legacy_categories(
        shortcuts_value: object,
    ) -> list[dict[str, str]]:
        """把旧版 ``favorite_0..9`` 迁移成 ``legacy0..9`` 分类。

        旧版 0 = 复制到「收藏」，1..9 = 移动到「收藏 N」；迁移后名称保持
        一致，快捷键写回 ``favcat_legacyN``，旧标记 ``fav0``..``fav9``
        也能被 :mod:`app.core.marks` 解析到对应分类。
        """
        out: list[dict[str, str]] = []
        if not isinstance(shortcuts_value, dict):
            return out
        for n in range(10):
            key = "favorite_%d" % n
            val = shortcuts_value.get(key)
            if not (isinstance(val, str) and val.strip()):
                continue
            name = "收藏" if n == 0 else "收藏 %d" % n
            out.append({
                "id": "legacy%d" % n,
                "name": name,
                "mode": "copy" if n == 0 else "move",
                "_shortcut": val.strip(),
            })
        return out

    @classmethod
    def _as_categories(cls, value: object,
                       shortcuts_value: object = None) -> list[dict[str, str]]:
        """规整收藏分类列表。

        缺失时优先迁移旧 ``favorite_N``；两者都没有则给出默认分类。
        返回的项可能带 ``_shortcut``（迁移来源），由调用方提取后剔除。
        """
        if isinstance(value, list) and value:
            out: list[dict[str, str]] = []
            seen: set[str] = set()
            for item in value:
                if not isinstance(item, dict):
                    continue
                raw_id = item.get("id")
                raw_name = item.get("name")
                if not isinstance(raw_id, str) or not isinstance(raw_name, str):
                    continue
                cid = raw_id.strip()
                name = raw_name.strip()
                if not cid or not name or cid in seen:
                    continue
                seen.add(cid)
                raw_mode = item.get("mode", "move")
                mode = raw_mode.strip().lower() if isinstance(raw_mode, str) else "move"
                if mode not in ("move", "copy"):
                    mode = "move"
                out.append({"id": cid, "name": name, "mode": mode})
            # 显式保存的空列表 / 全部条目损坏时保留空结果；只有字段缺失
            # （value 为 None）才走旧配置迁移或默认分类。
            if out or not value:
                return out
        migrated = cls._migrate_legacy_categories(shortcuts_value)
        if migrated:
            return migrated
        return [dict(c) for c in DEFAULT_CATEGORIES]

    @staticmethod
    def _as_str_list(value: object, limit: int = 8) -> list[str]:
        """把配置里的目录列表规整成去重、去空的字符串列表（新的在前）。"""
        if not isinstance(value, list):
            return []
        out: list[str] = []
        for item in value:
            if isinstance(item, str) and item.strip():
                text = item.strip()
                if text not in out:
                    out.append(text)
                if len(out) >= limit:
                    break
        return out

    # ------------------------------------------------------------ 载入/保存

    def load(self) -> None:
        """从磁盘读取配置；文件缺失或损坏时保持默认值，不抛异常。"""
        defaults = _defaults()
        try:
            # Windows 记事本可能保存带 BOM 的 UTF-8；utf-8-sig 兼容两种写法。
            raw = self.path.read_text(encoding="utf-8-sig")
        except Exception:
            return

        try:
            data = json.loads(raw)
        except Exception:
            self._backup_broken_file()
            return

        if not isinstance(data, dict):
            self._backup_broken_file()
            return

        self.classification = classification_options(data.get("classification"))
        self.theme = self._as_str(data.get("theme"), defaults["theme"])  # type: ignore[arg-type]
        if self.theme not in THEME_IDS:
            self.theme = defaults["theme"]  # type: ignore[assignment]
        # 收藏分类：先解析分类（可能来自旧 favorite_N 迁移），再据此规整
        # 快捷键表，确保动态分类键被保留并参与冲突消解。
        cats = self._as_categories(data.get("favorite_categories"),
                                   data.get("shortcuts"))
        legacy_defaults: dict[str, str] = {}
        clean_cats: list[dict[str, str]] = []
        for cat in cats:
            item = dict(cat)
            sc = item.pop("_shortcut", None)
            if isinstance(sc, str) and sc:
                legacy_defaults[category_key(str(item.get("id", "")))] = sc
            clean_cats.append(item)
        self.favorite_categories = clean_cats
        extra = [category_key(str(c.get("id", ""))) for c in clean_cats]
        shortcuts_in = data.get("shortcuts")
        shortcuts_in = dict(shortcuts_in) if isinstance(shortcuts_in, dict) else {}
        for key, val in legacy_defaults.items():
            shortcuts_in.setdefault(key, val)
        self.shortcuts = self._as_shortcuts(shortcuts_in, extra)
        self.favorite_root = self._as_str(
            data.get("favorite_root"), defaults["favorite_root"]  # type: ignore[arg-type]
        )
        self.large_file_mb = self._clamp_int(
            data.get("large_file_mb"), 1280, LARGE_FILE_MB_MIN, LARGE_FILE_MB_MAX
        )
        self.quality_mode = self._as_str(data.get("quality_mode"), "auto")
        if self.quality_mode not in QUALITY_MODES:
            self.quality_mode = "auto"
        raw_original = data.get("viewer_original_nav", True)
        self.viewer_original_nav = (
            raw_original if isinstance(raw_original, bool) else True
        )
        self.thumb_cache_mb = self._clamp_int(
            data.get("thumb_cache_mb"), 2048, THUMB_CACHE_MB_MIN, THUMB_CACHE_MB_MAX
        )
        self.window_geometry = self._as_str(data.get("window_geometry"), "")
        self.last_root = self._as_str(data.get("last_root"), "")
        nav_side = self._as_str(data.get("nav_side"), "left").strip().lower()
        self.nav_side = nav_side if nav_side in ("left", "right") else "left"
        raw_show = data.get("nav_show_viewer", True)
        self.nav_show_viewer = raw_show if isinstance(raw_show, bool) else True
        self.light_tone = self._clamp_int(data.get("light_tone"), 50, 0, 100)
        self.dark_tone = self._clamp_int(data.get("dark_tone"), 50, 0, 100)
        self.glass_clarity = self._clamp_int(data.get("glass_clarity"), 82, 0, 100)
        mode = self._as_str(data.get("appearance_mode"), "system").strip().lower()
        self.appearance_mode = mode if mode in ("system", "light", "dark") else "system"
        self.recent_dirs = self._as_str_list(data.get("recent_dirs"))
        raw_dock = data.get("dock_buttons")
        if isinstance(raw_dock, list):
            cleaned = self._as_str_list(raw_dock, 16)
            self.dock_buttons = [x for x in cleaned if x in VALID_DOCK_BUTTONS]
        else:
            self.dock_buttons = list(DEFAULT_DOCK_BUTTONS)

    def _backup_broken_file(self) -> None:
        """配置文件损坏时先保留一份副本，避免下一次自动保存无声覆盖。"""
        try:
            stamp = time.strftime("%Y%m%d-%H%M%S")
            target = self.path.with_name(
                "%s.broken-%s-%d.bak" % (self.path.name, stamp, os.getpid()))
            if not target.exists():
                shutil.copyfile(self.path, target)
        except Exception:
            pass

    def save(self) -> bool:
        """原子写回磁盘；返回是否保存成功，任何异常都不向外抛。"""
        data = {
            "classification": self.classification,
            "theme": self.theme,
            "shortcuts": dict(self.shortcuts),
            "favorite_categories": [dict(c) for c in self.favorite_categories],
            "favorite_root": self.favorite_root,
            "large_file_mb": self.large_file_mb,
            "quality_mode": self.quality_mode,
            "viewer_original_nav": self.viewer_original_nav,
            "thumb_cache_mb": self.thumb_cache_mb,
            "window_geometry": self.window_geometry,
            "last_root": self.last_root,
            "nav_side": self.nav_side,
            "nav_show_viewer": self.nav_show_viewer,
            "light_tone": self.light_tone,
            "dark_tone": self.dark_tone,
            "glass_clarity": self.glass_clarity,
            "appearance_mode": self.appearance_mode,
            "recent_dirs": list(self.recent_dirs),
            "dock_buttons": list(self.dock_buttons),
        }
        tmp = ""
        try:
            with _SAVE_LOCK:
                self.path.parent.mkdir(parents=True, exist_ok=True)
                # 每次保存用唯一的临时文件 + 原子替换：多个实例/线程并发
                # 保存时不会共用同一个 .tmp 而写坏配置。
                fd, tmp = tempfile.mkstemp(
                    prefix=self.path.name + ".", suffix=".tmp",
                    dir=str(self.path.parent))
                with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
                    json.dump(data, fh, ensure_ascii=False, indent=2)
                    fh.write("\n")
                    fh.flush()
                    os.fsync(fh.fileno())
                os.replace(tmp, self.path)
                tmp = ""
            return True
        except Exception:
            if tmp:
                try:
                    os.unlink(tmp)
                except Exception:
                    pass
            return False

    def reset(self) -> None:
        """全部恢复默认值。"""
        self.classification = classification_options()
        defaults = _defaults()
        self.theme = defaults["theme"]  # type: ignore[assignment]
        self.shortcuts = _default_shortcuts()
        self.favorite_categories = [dict(c) for c in DEFAULT_CATEGORIES]
        self.favorite_root = defaults["favorite_root"]  # type: ignore[assignment]
        self.large_file_mb = 1280
        self.quality_mode = "auto"
        self.viewer_original_nav = True
        self.thumb_cache_mb = 2048
        # 窗口几何 / 最近目录属于运行期历史，不应被「恢复默认设置」抹掉。
        # 它们会在窗口关闭时自动保存，用户也可以在设置里单独清除收藏目录。
        self.nav_side = "left"
        self.nav_show_viewer = True
        self.light_tone = 50
        self.dark_tone = 50
        self.glass_clarity = 82
        self.appearance_mode = "system"
        self.dock_buttons = list(DEFAULT_DOCK_BUTTONS)
