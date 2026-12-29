@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion
cd /d "%~dp0"

REM ================= 定位 Python =================
REM 可用环境变量 PHOTO_VIEWER_PYTHON 覆盖；未设置时用 where python 探测，
REM 并逐个验证 --version，跳过 Windows 应用商店的 python 别名占位程序。
if not "%PHOTO_VIEWER_PYTHON%"=="" (
    set "PY=%PHOTO_VIEWER_PYTHON%"
) else (
    set "PY="
    for /f "delims=" %%i in ('where python 2^>nul') do (
        if "!PY!"=="" (
            "%%i" --version >nul 2>&1
            if not errorlevel 1 set "PY=%%i"
        )
    )
)
if "!PY!"=="" (
    echo 未找到可用的 Python。请先安装 Python，并确保 python 在 PATH 中；
    echo 也可以设置环境变量 PHOTO_VIEWER_PYTHON 指向 python.exe 后重试。
    pause
    exit /b 1
)

REM ================= 依赖自检 =================
REM 启动需要 PySide6、numpy、Pillow；rawpy / pillow_heif / send2trash 等缺失只提示，不拦截启动。
"%PY%" -c "import PySide6, numpy, PIL" >nul 2>&1
if errorlevel 1 (
    echo 请检查 PySide6、numpy、Pillow 是否已安装，应用无法启动。
    echo 请在同一个目录打开终端执行：pip install -r requirements.txt
    pause
    exit /b 1
)

set "OPT_MISSING="
for %%m in (rawpy pillow_heif send2trash cv2) do (
    "%PY%" -c "import %%m" >nul 2>&1
    if errorlevel 1 set "OPT_MISSING=!OPT_MISSING!,%%m"
)
if not "!OPT_MISSING!"=="" (
    set "OPT_MISSING=!OPT_MISSING:~1!"
    echo 提示：缺少可选依赖 !OPT_MISSING!，相关功能会受限或降级。
    echo 如需完整功能，请执行：pip install -r requirements.txt
)

REM ================= 启动 =================
for %%P in ("%PY%") do set "PYW=%%~dpPpythonw.exe"
if exist "%PYW%" (
    start "" "%PYW%" "%~dp0main.pyw" %*
    exit /b !ERRORLEVEL!
)
"%PY%" "%~dp0main.pyw" %*
exit /b %ERRORLEVEL%
