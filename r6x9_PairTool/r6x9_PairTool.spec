# -*- mode: python ; coding: utf-8 -*-
from PyInstaller.utils.hooks import collect_dynamic_libs
from PyInstaller.utils.hooks import collect_submodules

binaries = []
hiddenimports = ['pymobiledevice3.usbmux', 'pymobiledevice3.lockdown', 'pymobiledevice3.lockdown_service_provider', 'pymobiledevice3.service_connection', 'pymobiledevice3.ca', 'pymobiledevice3.common', 'pymobiledevice3.exceptions', 'pymobiledevice3.pair_records', 'pymobiledevice3.utils', 'cryptography', 'cryptography.hazmat.backends.openssl', 'cryptography.hazmat.bindings._rust']
binaries += collect_dynamic_libs('cryptography')
hiddenimports += collect_submodules('cryptography')


a = Analysis(
    ['r6x9_pair_tool.py'],
    pathex=[],
    binaries=binaries,
    datas=[('r6x9_icon.ico', '.')],
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=['PyQt5', 'PyQt6', 'PySide2', 'PySide6', 'matplotlib', 'numpy', 'scipy', 'pandas', 'IPython', 'jupyter', 'notebook', 'PIL', 'torch', 'cv2', 'wx', 'pytest', 'sphinx', 'docutils', 'uvicorn', 'fastapi', 'starlette', 'tornado', 'pygame', 'selenium', 'playwright'],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.datas,
    [],
    name='r6x9_PairTool',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    upx_exclude=[],
    runtime_tmpdir=None,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=['r6x9_icon.ico'],
)
