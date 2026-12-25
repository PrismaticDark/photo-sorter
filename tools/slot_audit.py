#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""对比 HEAD 与工作区：找出重构过程中被弄丢的 @Slot 装饰器。

@Slot 丢失 = 该方法对 QML 不可见，QML 调用时报
"Property 'xxx' of object Yyy is not a function"，并会静默打断调用方的 JS 函数。
"""
from __future__ import annotations

import ast
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

FILES = [
    "app/bridge/media_model.py",
    "app/bridge/app_bridge.py",
    "app/bridge/process_bridge.py",
    "app/bridge/viewer_bridge.py",
    "app/bridge/settings_bridge.py",
    "app/bridge/ai_bridge.py",
    "app/bridge/canvas_model.py",
    "app/bridge/icon_provider.py",
    "app/core/config.py",
]


def slots(src: str) -> set[tuple[str, str]]:
    tree = ast.parse(src)
    out: set[tuple[str, str]] = set()
    for node in ast.walk(tree):
        if not isinstance(node, ast.ClassDef):
            continue
        for f in node.body:
            if not isinstance(f, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            for d in f.decorator_list:
                # @Slot(...) 是 ast.Call，真正的名字在 d.func 上
                target = d.func if isinstance(d, ast.Call) else d
                name = None
                if isinstance(target, ast.Name):
                    name = target.id
                elif isinstance(target, ast.Attribute):
                    name = target.attr
                if name == "Slot":
                    out.add((node.name, f.name))
    return out


def qml_called_methods() -> set[str]:
    """QML 里出现过的方法名（只关心 QML 会调的那些）。"""
    names: set[str] = set()
    qml_dir = ROOT / "app" / "qml"
    pat = re.compile(r"\.\s*(\w+)\s*\(")
    for path in qml_dir.rglob("*.qml"):
        try:
            text = path.read_text(encoding="utf-8")
        except Exception:
            continue
        names.update(pat.findall(text))
    return names


def main() -> int:
    called = qml_called_methods()
    total = 0
    for rel in FILES:
        path = ROOT / rel
        if not path.exists():
            continue
        try:
            old = subprocess.run(
                ["git", "show", "HEAD:" + rel],
                cwd=str(ROOT), capture_output=True, check=True).stdout.decode(
                    "utf-8", "replace")
        except Exception as exc:
            print("%s: 无历史版本 (%s)" % (rel, exc))
            continue
        new = path.read_text(encoding="utf-8")
        # 只报「QML 会调」的：纯 Python 内部方法丢了 @Slot 没有影响
        lost = sorted(s for s in (slots(old) - slots(new))
                      if s[1] in called)
        if lost:
            total += len(lost)
            print("== %s 丢失的 @Slot ==" % rel)
            for cls, fn in lost:
                print("   %s.%s" % (cls, fn))
    print("共丢失 %d 个「QML 会调用」的 @Slot" % total)
    return 1 if total else 0


if __name__ == "__main__":
    raise SystemExit(main())
