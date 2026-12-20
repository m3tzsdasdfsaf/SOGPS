@echo off
chcp 65001 >nul
cd /d "%~dp0"
start "" pythonw r6x9_ShieldTool.py
if errorlevel 1 python r6x9_ShieldTool.py
