@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion

echo ========================================================
echo   r6x9 PairTool — Automated Windows EXE Builder
echo ========================================================
echo.

cd /d "%~dp0"

where python >nul 2>nul
if errorlevel 1 (
    echo [ERROR] Python is not installed or not in PATH.
    echo Please install Python 3.10+ from https://www.python.org/downloads/
    pause
    exit /b 1
)

echo [1/3] Installing / updating required packages (pymobiledevice3, pyinstaller)...
python -m pip install --upgrade pip >nul 2>nul
python -m pip install --upgrade pymobiledevice3 pyinstaller
if errorlevel 1 (
    echo [ERROR] Failed to install dependencies.
    pause
    exit /b 1
)

echo.
echo [2/3] Cleaning previous build artifacts...
if exist build rmdir /s /q build
if exist dist rmdir /s /q dist
if exist r6x9_PairTool.spec del /f /q r6x9_PairTool.spec

set ICON_ARGS=
if exist r6x9_icon.ico (
    set ICON_ARGS=--icon r6x9_icon.ico --add-data "r6x9_icon.ico;."
)

echo.
echo [3/3] Compiling standalone r6x9_PairTool.exe (--onefile --noconsole)...
python -m PyInstaller ^
    --onefile ^
    --noconsole ^
    --clean ^
    --name r6x9_PairTool ^
    %ICON_ARGS% ^
    --hidden-import pymobiledevice3.usbmux ^
    --hidden-import pymobiledevice3.lockdown ^
    --hidden-import pymobiledevice3.lockdown_service_provider ^
    --hidden-import pymobiledevice3.service_connection ^
    --hidden-import pymobiledevice3.ca ^
    --hidden-import pymobiledevice3.common ^
    --hidden-import pymobiledevice3.exceptions ^
    --hidden-import pymobiledevice3.pair_records ^
    --hidden-import pymobiledevice3.utils ^
    --hidden-import cryptography ^
    --hidden-import cryptography.hazmat.backends.openssl ^
    --hidden-import cryptography.hazmat.bindings._rust ^
    --collect-submodules cryptography ^
    --collect-binaries cryptography ^
    --exclude-module PyQt5 ^
    --exclude-module PyQt6 ^
    --exclude-module PySide2 ^
    --exclude-module PySide6 ^
    --exclude-module matplotlib ^
    --exclude-module numpy ^
    --exclude-module scipy ^
    --exclude-module pandas ^
    --exclude-module IPython ^
    --exclude-module jupyter ^
    --exclude-module notebook ^
    --exclude-module PIL ^
    --exclude-module torch ^
    --exclude-module cv2 ^
    --exclude-module wx ^
    --exclude-module pytest ^
    --exclude-module sphinx ^
    --exclude-module docutils ^
    --exclude-module uvicorn ^
    --exclude-module fastapi ^
    --exclude-module starlette ^
    --exclude-module tornado ^
    --exclude-module pygame ^
    --exclude-module selenium ^
    --exclude-module playwright ^
    r6x9_pair_tool.py

if errorlevel 1 (
    echo.
    echo [ERROR] PyInstaller build failed!
    pause
    exit /b 1
)

if exist dist\r6x9_PairTool.exe (
    copy /y dist\r6x9_PairTool.exe .\r6x9_PairTool.exe >nul
    echo.
    echo ========================================================
    echo   BUILD SUCCESSFUL!
    echo   Output: %~dp0r6x9_PairTool.exe
    echo ========================================================
) else (
    echo [ERROR] dist\r6x9_PairTool.exe was not found!
    pause
    exit /b 1
)

echo.
pause
