@echo off
chcp 65001 >nul
cd /d "%~dp0"
python -c "import cryptography" >nul 2>nul
if errorlevel 1 (
    echo Installing cryptography for AES-256-GCM encryption...
    python -m pip install cryptography
)
start "" pythonw r6x9_license_server.py
if errorlevel 1 python r6x9_license_server.py
