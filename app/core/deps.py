"""依赖自检模块（应用内第二道防线）。

``启动.bat`` 已做一层依赖检查，本模块在创建 QApplication 之前再查一次，
避免可选依赖缺失时功能静默失效（例如缺 rawpy 导致 RAW 全打不开、缺
send2trash 导致删除变成永久删除）。

用法::

    from app.core.deps import check_dependencies

    report = check_dependencies()
    if report["missing_required"]:
        ...
    elif report["missing_optional"]:
        ...

探测先用 :func:`importlib.util.find_spec` 定位模块，再**真正 import 一次**
确认它能用。只查 find_spec 会漏掉「包装上了但缺 DLL / 缺子模块」的情况
（典型：numpy 装了但 import 报 DLL load failed），那种包会在运行时才崩，
启动自检却显示一切正常。探测结果做缓存，同一进程只探测一次。
"""

from __future__ import annotations

import importlib
import importlib.util

#: 必需依赖：模块名 -> 中文用途说明。
#: 缺失会导致应用核心功能不可用，应直接退出启动流程。
REQUIRED_DEPENDENCIES: dict[str, str] = {
    "PySide6": "Qt6 / QML 界面框架",
    "PIL": "Pillow，图片读写与缩放",
    "numpy": "图像数组运算",
    "cv2": "opencv-python-headless，视频帧解码",
}

#: 可选依赖：模块名 -> (中文用途说明, 缺失后果)。
#: 缺失只会让对应功能静默降级 / 失效，提示后继续启动。
OPTIONAL_DEPENDENCIES: dict[str, tuple[str, str]] = {
    "rawpy": ("相机 RAW（CR2 / NEF / ARW / DNG 等）解码",
              "相机 RAW 图片将无法打开"),
    "pillow_heif": ("HEIC / HEIF 图片解码",
                    "HEIC / HEIF 图片将无法打开"),
    "send2trash": ("删除文件到系统回收站",
                   "删除将直接永久删除，不可从回收站还原"),
    "psutil": ("性能监控",
               "画质自适应将自动降级"),
}


_PROBE_CACHE: dict[str, bool] = {}


def _is_available(module_name: str) -> bool:
    """先 find_spec 定位，再真正 import，确认模块能加载。

    只做 find_spec 时，缺 DLL 或子模块损坏的包会被误判为「可用」，运行时才
    抛 ImportError；真正 import 一次才能提前发现。任何异常都视为缺失。
    """
    cached = _PROBE_CACHE.get(module_name)
    if cached is not None:
        return cached
    ok = False
    try:
        spec_found = importlib.util.find_spec(module_name) is not None
    except Exception:
        spec_found = False
    if spec_found:
        try:
            importlib.import_module(module_name)
            ok = True
        except Exception:
            ok = False
    _PROBE_CACHE[module_name] = ok
    return ok


def check_dependencies() -> dict[str, list[tuple]]:
    """检查全部已知依赖，返回缺失清单。

    返回形如::

        {
            "missing_required": [(模块名, 用途说明), ...],
            "missing_optional": [(模块名, 用途说明, 后果说明), ...],
        }
    """
    missing_required: list[tuple[str, str]] = []
    missing_optional: list[tuple[str, str, str]] = []

    for name, desc in REQUIRED_DEPENDENCIES.items():
        if not _is_available(name):
            missing_required.append((name, desc))

    for name, (desc, impact) in OPTIONAL_DEPENDENCIES.items():
        if not _is_available(name):
            missing_optional.append((name, desc, impact))

    return {
        "missing_required": missing_required,
        "missing_optional": missing_optional,
    }


if __name__ == "__main__":  # pragma: no cover - 手动自检入口
    import json

    print(json.dumps(check_dependencies(), ensure_ascii=False, indent=2))
