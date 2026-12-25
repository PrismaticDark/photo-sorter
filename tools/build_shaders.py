"""把 app/qml 下的 .frag / .vert 编译为 Qt Shader Bundle (.qsb)。

Qt 6 的 ShaderEffect 只接受预编译的 .qsb，源码保留在 .frag / .vert 里，
改完着色器后运行本脚本即可（已是最新的文件会自动跳过）。

用法：
    python tools/build_shaders.py          # 增量编译
    python tools/build_shaders.py --force  # 全部重编
"""
from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
QML_DIR = ROOT / "app" / "qml"

# 与 Qt Quick 场景图匹配的编译目标
QSB_ARGS = ["--glsl", "100 es,120,150", "--hlsl", "50", "--msl", "12"]


def find_qsb() -> str:
    """定位 qsb 可执行文件：优先 pyside6-qsb，其次 PySide6 包内自带的 qsb，最后 PATH。"""
    try:
        import PySide6
    except ImportError:
        PySide6 = None  # noqa: N806

    if PySide6 is not None:
        pkg = Path(PySide6.__file__).resolve().parent
        scripts = pkg.parent / "Scripts"
        names = ["pyside6-qsb.exe", "pyside6-qsb"] if sys.platform == "win32" else ["pyside6-qsb"]
        for name in names:
            candidate = scripts / name
            if candidate.exists():
                return str(candidate)
        # PySide6 6.x 自带的 qsb 在包目录里（PySide6/qsb.EXE），不在 Scripts 下
        for name in ("qsb.EXE", "qsb.exe", "qsb"):
            candidate = pkg / name
            if candidate.exists():
                return str(candidate)

    found = shutil.which("qsb")
    if found:
        return found
    raise SystemExit("找不到 qsb 工具，请确认已安装 PySide6（自带 pyside6-qsb）。")


def shader_sources() -> list[Path]:
    return sorted(QML_DIR.rglob("*.frag")) + sorted(QML_DIR.rglob("*.vert"))


def stale_shaders() -> list[tuple[Path, Path]]:
    """返回 (源码, 产物) 中产物比源码旧（或缺失）的组合。"""
    out: list[tuple[Path, Path]] = []
    for src in shader_sources():
        qsb = src.with_name(src.name + ".qsb")
        if not qsb.exists() or qsb.stat().st_mtime < src.stat().st_mtime:
            out.append((src, qsb))
    return out


def main() -> int:
    force = "--force" in sys.argv
    qsb = find_qsb()
    print(f"qsb: {qsb}")

    sources = sorted(QML_DIR.rglob("*.frag")) + sorted(QML_DIR.rglob("*.vert"))
    if not sources:
        print("没有找到着色器源文件。")
        return 0

    built = skipped = failed = 0
    for src in sources:
        out = src.with_name(src.name + ".qsb")
        if not force and out.exists() and out.stat().st_mtime >= src.stat().st_mtime:
            skipped += 1
            continue

        cmd = [qsb, *QSB_ARGS]
        # 顶点着色器需要可批处理改写，场景图才能合批
        if src.suffix == ".vert":
            cmd.append("-b")
        cmd += ["-o", str(out), str(src)]

        proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
        if proc.returncode == 0 and out.exists():
            built += 1
            print(f"  OK   {src.relative_to(ROOT)} -> {out.name} ({out.stat().st_size} bytes)")
        else:
            failed += 1
            print(f"  FAIL {src.relative_to(ROOT)}")
            for line in (proc.stdout + proc.stderr).splitlines():
                print(f"       {line}")

    print(f"\n编译 {built} 个，跳过 {skipped} 个，失败 {failed} 个。")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
