"""Windows GUI entry point. Keep the importable runtime in main.py."""
import ctypes
import faulthandler
import os
from pathlib import Path
import sys
import traceback


def launch():
    log = Path.home() / ".photo_viewer" / "startup.log"
    try:
        log.parent.mkdir(parents=True, exist_ok=True)
        if log.exists() and log.stat().st_size > 2_000_000:
            try:
                log.replace(log.with_suffix(".previous.log"))
            except OSError:
                pass
        stream = log.open("a", encoding="utf-8", buffering=1)
        if sys.stderr is None:
            sys.stderr = stream
        if sys.stdout is None:
            sys.stdout = stream
        faulthandler.enable(stream)
    except OSError:
        log = None
    try:
        from main import main
        code = main()
        if not code:
            return 0
        error = "程序初始化失败，请检查依赖和界面文件。"
    except Exception as exc:
        if sys.stderr:
            traceback.print_exc()
        error = str(exc)
    if log:
        error += f"\n\n启动日志：{log}"
    if os.name == "nt":
        ctypes.windll.user32.MessageBoxW(None, error, "图片筛选器 · 启动失败", 0x10)
    return 1


if __name__ == "__main__":
    raise SystemExit(launch())
