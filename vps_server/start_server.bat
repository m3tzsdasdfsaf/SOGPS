@echo off
REM ============================================================
REM SOGPS / R6X9 — Windows Auto-Start Script
REM Run as Administrator (required for pymobiledevice3 tunneld)
REM ============================================================
cd /d "%~dp0"

if not exist ".venv" (
    python -m venv .venv
)

call .venv\Scripts\activate.bat
pip install --quiet -r requirements.txt
if not exist "pairings" mkdir pairings

python server.py --host 0.0.0.0 --port 5050
pause
