@echo off
title KedaOnlineReader - PC GPU Upscaler Server
cd /d "%~dp0"

set "PYTHON_EXE="
set "CHAINNER_SYS_PY="

:: Step 1: Read systemPythonLocation from chaiNNer settings.json if present
set "SETTINGS_FILE=%APPDATA%\chaiNNer\settings.json"
if exist "%SETTINGS_FILE%" (
    for /f "usebackq delims=" %%I in (`powershell -NoProfile -Command "try { $j = Get-Content -Raw -Encoding UTF8 '%SETTINGS_FILE%' | ConvertFrom-Json; if ($j.useSystemPython -and $j.systemPythonLocation) { Write-Output $j.systemPythonLocation } } catch {}"`) do (
        set "CHAINNER_SYS_PY=%%I"
    )
)

if defined CHAINNER_SYS_PY call :try_python "%CHAINNER_SYS_PY%"
if defined PYTHON_EXE goto :run_server

for /f "delims=" %%I in ('where python 2^>nul') do (
    if not defined PYTHON_EXE call :try_python "%%I"
)
if defined PYTHON_EXE goto :run_server

call :try_python "%APPDATA%\chaiNNer\python\python\python.exe"
if defined PYTHON_EXE goto :run_server

call :try_python "%LOCALAPPDATA%\chaiNNer\python\python\python.exe"
if defined PYTHON_EXE goto :run_server

echo [ERROR] No Python environment with PyTorch + spandrel was found.
echo Checked:
echo   1. chaiNNer settings systemPythonLocation (%CHAINNER_SYS_PY%)
echo   2. System PATH python
echo   3. %APPDATA%\chaiNNer\python\python\python.exe
echo.
echo Please check your Python environment or install dependencies:
echo   pip install torch spandrel pillow numpy
echo.
pause
exit /b 1

:try_python
if not exist "%~1" goto :eof
"%~1" -c "import importlib.util, sys; sys.exit(0 if (importlib.util.find_spec('torch') and importlib.util.find_spec('spandrel')) else 1)" >nul 2>nul
if %errorlevel%==0 (
    set "PYTHON_EXE=%~1"
    goto :eof
)
goto :eof

:run_server
echo ======================================================================
echo [OK] Python: "%PYTHON_EXE%"
echo [INFO] Starting PC GPU Upscaler Server...
echo [INFO] Web Console: http://127.0.0.1:9090
echo ======================================================================
echo.
"%PYTHON_EXE%" pc_upscaler_server.py --config config.json
echo.
echo [INFO] Server exited with code %errorlevel%.
pause
exit /b 0
