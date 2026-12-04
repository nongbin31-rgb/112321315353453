@echo off
chcp 65001 >nul
title KedaOnlineReader - PC 显卡超分服务端 (RTX 3060 / chaiNNer)

setlocal EnableDelayedExpansion
cd /d "%~dp0"

set "PYTHON_EXE="

:: 1. Prefer chaiNNer's bundled Python (already has PyTorch CUDA + spandrel + numpy)
for %%P in (
    "%APPDATA%\chaiNNer\python\python\python.exe"
    "%LOCALAPPDATA%\chaiNNer\python\python\python.exe"
    "%USERPROFILE%\AppData\Roaming\chaiNNer\python\python\python.exe"
) do (
    if exist %%~P (
        set "PYTHON_EXE=%%~P"
        goto :found_python
    )
)

:: 2. Fallback to system Python if torch + spandrel are installed there
where python >nul 2>nul
if %errorlevel%==0 (
    set "PYTHON_EXE=python"
    goto :found_python
)

echo [错误] 未自动找到 chaiNNer 内置 Python 或系统 Python。
echo 请将此脚本第 12 行的路径修改为您电脑中 chaiNNer 的 python.exe 所在位置。
pause
exit /b 1

:found_python
echo [信息] 使用 Python 环境: "%PYTHON_EXE%"
echo [信息] 正在启动显卡超分推理网关，启动后可在浏览器打开控制台配置模型与漫画根目录：
echo        http://127.0.0.1:9090
echo.

"%PYTHON_EXE%" pc_upscaler_server.py --config config.json
if %errorlevel% neq 0 (
    echo.
    echo [警告] 服务端异常退出（如果提示缺少 Pillow 或 spandrel，可执行:
    echo   "%PYTHON_EXE%" -m pip install pillow spandrel
    echo ）。
    pause
)
