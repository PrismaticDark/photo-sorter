#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""静态 + 运行时审计：QML 里调用的每个桥接方法，运行时是否真的可调用。

背景
----
PySide6 里只有带 ``@Slot`` / ``@Q_INVOKABLE`` 的方法能被 QML 调用。
重构时如果把装饰器弄丢，QML 侧会抛
``TypeError: Property 'xxx' of object Yyy is not a function``，
而这个异常会**静默打断**调用它的整个 JS 函数 —— 界面就会停在某个中间态
（例如关闭弹窗时卡在弹窗态，整个工作区 enabled=false，点不动也滑不动）。

本脚本扫描所有 QML，抽出 ``<桥接对象>.<方法>(`` 调用，逐一在运行时核对。

用法：
    python tools/qml_call_audit.py
"""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
if sys.platform.startswith("win"):
    os.environ.setdefault("QT_QPA_FONTDIR", r"C:\Windows\Fonts")

ROOT = Path(__file__).resolve().parents[1]
QML_DIR = ROOT / "app" / "qml"
sys.path.insert(0, str(ROOT))

from PySide6.QtCore import QObject  # noqa: E402
from PySide6.QtGui import QGuiApplication  # noqa: E402

#: QML 里的上下文对象 -> 运行时对应的 Python 属性
BRIDGES = {
    "appBridge": "app_bridge",
    "App": "app_bridge",
    "viewerBridge": "viewer_bridge",
    "settingsBridge": "settings_bridge",
    "processBridge": "process_bridge",
    "aiBridge": "ai_bridge",
}

#: 允许的“非方法”调用（属性读取成函数、或 QML 自己的语法）
IGNORE = {"bind", "component", "children", "parent", "data", "resources",
          "objectName", "destroy", "createObject", "createComponent", "toString",
          "property", "mapToItem", "mapFromItem", "contains", "release"}


def scan_qml_calls() -> dict[tuple[str, str], set[str]]:
    """返回 (对象名, 方法名) -> 出现位置集合。"""
    found: dict[tuple[str, str], set[str]] = {}
    pat = re.compile(r"\b([A-Za-z_][A-Za-z0-9_]*)\.(\w+)\s*\(")
    for path in sorted(QML_DIR.rglob("*.qml")):
        try:
            text = path.read_text(encoding="utf-8")
        except Exception:
            continue
        rel = str(path.relative_to(ROOT))
        for obj, method in pat.findall(text):
            if obj not in BRIDGES and obj != "mediaModel":
                continue
            if method in IGNORE:
                continue
            found.setdefault((obj, method), set()).add(rel)
    return found


def invokable_names(obj: QObject) -> set[str]:
    """对象上真正可被 QML 调用的方法名（含全部重载）。"""
    names: set[str] = set()
    mo = obj.metaObject()
    for i in range(mo.methodCount()):
        m = mo.method(i)
        try:
            name = m.name()
        except Exception:
            continue
        # PySide6 里元对象方法名是 QByteArray
        if isinstance(name, (bytes, bytearray)):
            name = name.decode("utf-8", "replace")
        elif hasattr(name, "data"):
            try:
                name = bytes(name.data()).decode("utf-8", "replace")
            except Exception:
                name = str(name)
        names.add(str(name))
    return names


def main() -> int:
    app = QGuiApplication(sys.argv)

    from app.bridge.app_bridge import AppBridge
    from app.bridge.ai_bridge import AiBridge
    from app.bridge.process_bridge import ProcessBridge
    from app.bridge.settings_bridge import SettingsBridge
    from app.bridge.viewer_bridge import ViewerBridge

    app_bridge = AppBridge()
    config = app_bridge.config
    viewer_bridge = ViewerBridge(app_bridge.media_model, config, app_bridge.perf)
    settings_bridge = SettingsBridge(config)
    process_bridge = ProcessBridge(app_bridge.media_model, config)
    ai_bridge = AiBridge(app_bridge.media_model, config,
                         thumb_cache=app_bridge.thumb_cache)
    app_bridge.setViewerBridge(viewer_bridge)
    app_bridge.setSettingsBridge(settings_bridge)

    runtime = {
        "appBridge": app_bridge,
        "App": app_bridge,
        "viewerBridge": viewer_bridge,
        "settingsBridge": settings_bridge,
        "processBridge": process_bridge,
        "aiBridge": ai_bridge,
        "mediaModel": app_bridge.media_model,
    }
    tables = {name: invokable_names(obj) for name, obj in runtime.items()}

    calls = scan_qml_calls()
    problems: list[tuple[str, str, str]] = []
    for (obj, method), places in sorted(calls.items()):
        target = runtime.get(obj)
        if target is None:
            continue
        if method in tables.get(obj, set()):
            continue
        # 可能是 Property（带 getter 的属性在 QML 里也能当函数调？不能，这里只查方法）
        problems.append((obj, method, ", ".join(sorted(places))))

    print("扫描到 %d 个 (对象, 方法) 调用组合" % len(calls))
    if problems:
        print("\n[FAIL] 以下方法在运行时不可被 QML 调用：")
        for obj, method, places in problems:
            print("  %s.%s()   <- %s" % (obj, method, places))
    else:
        print("[OK] QML 调用的所有桥接方法均可调用")

    del ai_bridge
    app_bridge.shutdown()
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
