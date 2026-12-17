#!/usr/bin/env python3
"""
R6X9 Client Setup — Lightweight Windows Desktop Utility
=======================================================
Automatically checks Apple Mobile Device Service (iTunes / usbmuxd) and
pymobiledevice3, waits for a trusted USB-connected iPhone, reads its Lockdown
pairing record from %ProgramData%\\Apple\\Lockdown\\<UDID>.plist, and uploads
it to the R6X9 bridge server (/register_device).

Build standalone .exe:
    pyinstaller --onefile --noconsole --name "R6X9_Client_Setup" --collect-all pymobiledevice3 client_setup.py
"""

from __future__ import annotations

import base64
import importlib.util
import os
import plistlib
import shutil
import socket
import subprocess
import sys
import threading
import time
import tkinter as tk
from pathlib import Path
from typing import Dict, Optional, Tuple

import requests

# Theme Constants (Dark Minimalist: Midnight Blue #091220, Solid Black, Purple Accent)
BG_MAIN = "#091220"
BG_CARD = "#000000"
BG_INPUT = "#0D1829"
BORDER_SUBTLE = "#1E2D45"
ACCENT_PURPLE = "#800080"
ACCENT_PURPLE_HOVER = "#9B1D9B"
ACCENT_PURPLE_LIGHT = "#C084FC"
TEXT_PRIMARY = "#FFFFFF"
TEXT_MUTED = "#94A3B8"
COLOR_SUCCESS = "#22C55E"
COLOR_WARN = "#F59E0B"
COLOR_ERROR = "#EF4444"

DEFAULT_SERVER_URL = "http://185.227.69.163:8765"
LOCKDOWN_DIR = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData")) / "Apple" / "Lockdown"
CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


# MARK: - Environment, Device & Pairing Helpers


def check_apple_mobile_device_service() -> Tuple[bool, str]:
    """Verify Apple Mobile Device Service (usbmuxd / iTunes) is installed and running."""
    # Fast check: usbmuxd listens on 127.0.0.1:27015 on Windows when AMDS is running
    try:
        with socket.create_connection(("127.0.0.1", 27015), timeout=1.0):
            return True, "تعمل بنجاح (iTunes / usbmuxd)"
    except OSError:
        pass

    if os.name == "nt":
        for service_name in ("Apple Mobile Device Service", "AppleMobileDeviceService"):
            try:
                res = subprocess.run(
                    ["sc", "query", service_name],
                    capture_output=True,
                    text=True,
                    timeout=5,
                    creationflags=CREATE_NO_WINDOW,
                )
                out = (res.stdout or "") + (res.stderr or "")
                if "RUNNING" in out.upper():
                    return True, "تعمل بنجاح (Apple Mobile Device)"
                if "STOPPED" in out.upper() or "PAUSED" in out.upper():
                    return False, "متوقفة — يرجى فتح iTunes أو تشغيل الخدمة"
            except Exception:
                continue

    return False, "غير مثبتة — يرجى تثبيت وفتح iTunes أولاً"


def check_pymobiledevice3_available() -> Tuple[bool, str]:
    """Verify pymobiledevice3 module or CLI helper is available."""
    if importlib.util.find_spec("pymobiledevice3") is not None:
        return True, "جاهز ومثبّت"
    if shutil.which("pymobiledevice3"):
        return True, "جاهز (CLI)"
    return False, "غير مثبّت (pymobiledevice3 غير موجود)"


def detect_usb_iphone() -> Tuple[Optional[str], Optional[str], Optional[str], str]:
    """
    Detect a USB-connected iPhone and verify Trust ("الوثوق").
    Returns: (udid, device_name, ios_version, state_code)
      state_code in {"no_device", "untrusted", "ready", "error"}
    """
    try:
        from pymobiledevice3.lockdown import create_using_usbmux
        from pymobiledevice3.usbmux import list_devices

        devices = list_devices()
        usb_devices = [
            d for d in devices
            if getattr(d, "connection_type", "USB").upper() == "USB"
        ]
        target = usb_devices[0] if usb_devices else (devices[0] if devices else None)
        if target is None:
            return None, None, None, "no_device"

        udid = str(getattr(target, "serial", "") or "").strip()
        if not udid:
            return None, None, None, "no_device"

        try:
            lockdown = create_using_usbmux(serial=udid, autopair=True)
            device_name = str(lockdown.all_values.get("DeviceName", "iPhone"))
            ios_version = str(lockdown.all_values.get("ProductVersion", ""))
            return udid, device_name, ios_version, "ready"
        except Exception as exc:
            err_lower = str(exc).lower()
            if any(k in err_lower for k in ("pair", "trust", "passcode", "userdenied", "invalidhostid")):
                return udid, None, None, "untrusted"
            # If pairing file already exists on disk, we can still proceed
            if find_lockdown_plist(udid) is not None:
                return udid, "iPhone", "", "ready"
            return udid, None, None, "untrusted"
    except ImportError:
        return None, None, None, "error"
    except Exception:
        return None, None, None, "no_device"


def find_lockdown_plist(udid: str) -> Optional[Path]:
    """Locate %ProgramData%\\Apple\\Lockdown\\<UDID>.plist (case-insensitive safe)."""
    if not udid or not LOCKDOWN_DIR.is_dir():
        return None

    direct = LOCKDOWN_DIR / f"{udid}.plist"
    if direct.is_file():
        return direct

    target_lower = f"{udid.lower()}.plist"
    try:
        for entry in LOCKDOWN_DIR.iterdir():
            if entry.is_file() and entry.name.lower() == target_lower:
                return entry
    except OSError:
        return None
    return None


def read_and_validate_plist(plist_path: Path) -> bytes:
    """Read raw bytes and ensure it is a valid Apple pairing plist."""
    raw = plist_path.read_bytes()
    parsed = plistlib.loads(raw)
    if not isinstance(parsed, dict):
        raise ValueError("ملف الاقتران غير صالح.")
    return raw


def upload_pairing_to_server(
    server_url: str,
    udid: str,
    plist_bytes: bytes,
    client_id: str,
    device_name: str,
    ios_version: str,
) -> Tuple[bool, str]:
    """POST the pairing plist + UDID + client_id to <server_url>/register_device."""
    base = server_url.strip().rstrip("/")
    if not base:
        return False, "يرجى إدخال رابط السيرفر."
    if not base.lower().startswith(("http://", "https://")):
        base = f"http://{base}"

    endpoint = f"{base}/register_device"
    payload: Dict[str, str] = {
        "udid": udid,
        "client_id": client_id.strip(),
        "device_name": device_name or "iPhone",
        "ios_version": ios_version or "",
        "hostname": socket.gethostname(),
        "filename": f"{udid}.plist",
        "pairing_plist_b64": base64.b64encode(plist_bytes).decode("ascii"),
    }

    try:
        resp = requests.post(
            endpoint,
            json=payload,
            timeout=15,
            headers={"User-Agent": "R6X9-Client-Setup/1.0"},
        )
        if 200 <= resp.status_code < 300:
            return True, "تم الربط بنجاح ✅"
        try:
            err_msg = resp.json().get("message") or resp.text
        except Exception:
            err_msg = resp.text
        return False, f"رفض السيرفر الطلب ({resp.status_code}): {err_msg[:120]}"
    except requests.exceptions.ConnectTimeout:
        return False, "انتهت مهلة الاتصال بالسيرفر — تحقق من الإنترنت أو الرابط."
    except requests.exceptions.ConnectionError:
        return False, "تعذر الاتصال بالسيرفر — تأكد من تشغيل السيرفر وصحة الرابط."
    except Exception as exc:
        return False, f"خطأ أثناء الرفع: {exc}"


# MARK: - Minimalist Dark Arabic RTL GUI


class R6X9ClientSetupApp:
    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.root.title("R6X9 Client Setup")
        self.root.geometry("460x560")
        self.root.minsize(440, 540)
        self.root.resizable(False, False)
        self.root.configure(bg=BG_MAIN)

        self.stop_event = threading.Event()
        self.manual_trigger = threading.Event()
        self.auto_uploaded_udid: Optional[str] = None
        self.is_uploading = False

        self.server_var = tk.StringVar(value=DEFAULT_SERVER_URL)
        self.client_var = tk.StringVar(value="")

        self._build_ui()
        self.root.protocol("WM_DELETE_WINDOW", self._on_close)

        self.worker_thread = threading.Thread(
            target=self._background_loop, name="r6x9-setup-worker", daemon=True
        )
        self.worker_thread.start()

    def _build_ui(self) -> None:
        font_title = ("Segoe UI", 17, "bold")
        font_sub = ("Segoe UI", 9)
        font_label = ("Segoe UI", 10, "bold")
        font_body = ("Segoe UI", 9)
        font_mono = ("Consolas", 10)
        font_btn = ("Segoe UI", 11, "bold")

        # Header
        header_frame = tk.Frame(self.root, bg=BG_MAIN)
        header_frame.pack(fill="x", padx=22, pady=(18, 10))

        badge = tk.Label(
            header_frame,
            text="R6X9",
            bg=BG_CARD,
            fg=ACCENT_PURPLE_LIGHT,
            font=("Consolas", 11, "bold"),
            padx=12,
            pady=4,
            highlightthickness=1,
            highlightbackground=ACCENT_PURPLE,
        )
        badge.pack(side="left")

        title_col = tk.Frame(header_frame, bg=BG_MAIN)
        title_col.pack(side="right", fill="x", expand=True)

        tk.Label(
            title_col,
            text="R6X9 Client Setup",
            bg=BG_MAIN,
            fg=TEXT_PRIMARY,
            font=font_title,
            anchor="e",
            justify="right",
        ).pack(fill="x")

        tk.Label(
            title_col,
            text="أداة الربط التلقائي للآيفون عبر USB",
            bg=BG_MAIN,
            fg=TEXT_MUTED,
            font=font_sub,
            anchor="e",
            justify="right",
        ).pack(fill="x")

        # Environment & Device Checks Card
        checks_card = tk.Frame(
            self.root,
            bg=BG_CARD,
            highlightthickness=1,
            highlightbackground=BORDER_SUBTLE,
        )
        checks_card.pack(fill="x", padx=22, pady=(4, 12))

        tk.Label(
            checks_card,
            text="حالة البيئة والاتصال",
            bg=BG_CARD,
            fg=ACCENT_PURPLE_LIGHT,
            font=font_label,
            anchor="e",
            justify="right",
        ).pack(fill="x", padx=14, pady=(10, 6))

        self.amds_dot, self.amds_val = self._add_status_row(
            checks_card, "خدمة Apple / iTunes", "جاري الفحص..."
        )
        self.pmd3_dot, self.pmd3_val = self._add_status_row(
            checks_card, "محرك pymobiledevice3", "جاري الفحص..."
        )
        self.iphone_dot, self.iphone_val = self._add_status_row(
            checks_card, "الآيفون (USB + الوثوق)", "بانتظار توصيل الآيفون..."
        )
        self.plist_dot, self.plist_val = self._add_status_row(
            checks_card, "ملف الاقتران (.plist)", "—"
        )
        tk.Frame(checks_card, bg=BG_CARD, height=6).pack()

        # Server & Client Input Card
        input_card = tk.Frame(
            self.root,
            bg=BG_CARD,
            highlightthickness=1,
            highlightbackground=BORDER_SUBTLE,
        )
        input_card.pack(fill="x", padx=22, pady=(0, 12))

        tk.Label(
            input_card,
            text="رابط السيرفر (Server URL)",
            bg=BG_CARD,
            fg=TEXT_MUTED,
            font=font_body,
            anchor="e",
            justify="right",
        ).pack(fill="x", padx=14, pady=(12, 4))

        self.server_entry = tk.Entry(
            input_card,
            textvariable=self.server_var,
            bg=BG_INPUT,
            fg=TEXT_PRIMARY,
            insertbackground=TEXT_PRIMARY,
            relief="flat",
            font=font_mono,
            highlightthickness=1,
            highlightbackground=BORDER_SUBTLE,
            highlightcolor=ACCENT_PURPLE_LIGHT,
        )
        self.server_entry.pack(fill="x", padx=14, ipady=7)

        tk.Label(
            input_card,
            text="اسم العميل / رقم الطلب (اختياري)",
            bg=BG_CARD,
            fg=TEXT_MUTED,
            font=font_body,
            anchor="e",
            justify="right",
        ).pack(fill="x", padx=14, pady=(10, 4))

        self.client_entry = tk.Entry(
            input_card,
            textvariable=self.client_var,
            bg=BG_INPUT,
            fg=TEXT_PRIMARY,
            insertbackground=TEXT_PRIMARY,
            relief="flat",
            font=("Segoe UI", 10),
            justify="right",
            highlightthickness=1,
            highlightbackground=BORDER_SUBTLE,
            highlightcolor=ACCENT_PURPLE_LIGHT,
        )
        self.client_entry.pack(fill="x", padx=14, pady=(0, 14), ipady=7)

        # Live Main Status Banner
        self.banner_frame = tk.Frame(
            self.root,
            bg=BG_CARD,
            highlightthickness=1,
            highlightbackground=ACCENT_PURPLE,
        )
        self.banner_frame.pack(fill="x", padx=22, pady=(0, 12))

        self.status_banner = tk.Label(
            self.banner_frame,
            text="جاري الفحص...",
            bg=BG_CARD,
            fg=TEXT_PRIMARY,
            font=("Segoe UI", 10, "bold"),
            wraplength=390,
            justify="center",
            pady=11,
            padx=10,
        )
        self.status_banner.pack(fill="x")

        # Primary Purple Action Button
        self.action_btn = tk.Button(
            self.root,
            text="فحص وربط الآيفون الآن",
            command=self._trigger_manual_sync,
            bg=ACCENT_PURPLE,
            fg=TEXT_PRIMARY,
            activebackground=ACCENT_PURPLE_HOVER,
            activeforeground=TEXT_PRIMARY,
            relief="flat",
            cursor="hand2",
            font=font_btn,
            pady=11,
        )
        self.action_btn.pack(fill="x", padx=22, pady=(0, 10))
        self.action_btn.bind("<Enter>", lambda _e: self.action_btn.configure(bg=ACCENT_PURPLE_HOVER))
        self.action_btn.bind("<Leave>", lambda _e: self.action_btn.configure(bg=ACCENT_PURPLE))

        # Minimal Dark Footer
        tk.Label(
            self.root,
            text="R6X9 • Secure Client Provisioning",
            bg=BG_MAIN,
            fg="#475569",
            font=("Consolas", 8),
        ).pack(side="bottom", pady=(0, 10))

    def _add_status_row(
        self, parent: tk.Frame, title: str, initial_value: str
    ) -> Tuple[tk.Label, tk.Label]:
        row = tk.Frame(parent, bg=BG_CARD)
        row.pack(fill="x", padx=14, pady=4)

        val_lbl = tk.Label(
            row,
            text=initial_value,
            bg=BG_CARD,
            fg=TEXT_MUTED,
            font=("Segoe UI", 9),
            anchor="w",
            justify="left",
        )
        val_lbl.pack(side="left", fill="x", expand=True)

        title_lbl = tk.Label(
            row,
            text=title,
            bg=BG_CARD,
            fg=TEXT_PRIMARY,
            font=("Segoe UI", 9, "bold"),
            anchor="e",
            justify="right",
        )
        title_lbl.pack(side="right", padx=(6, 6))

        dot_lbl = tk.Label(
            row,
            text="●",
            bg=BG_CARD,
            fg=COLOR_WARN,
            font=("Segoe UI", 10),
        )
        dot_lbl.pack(side="right")

        return dot_lbl, val_lbl

    def _ui(self, fn) -> None:
        if not self.stop_event.is_set():
            try:
                self.root.after(0, fn)
            except tk.TclError:
                pass

    def _set_row(self, dot: tk.Label, val: tk.Label, color: str, text: str) -> None:
        def _apply() -> None:
            dot.configure(fg=color)
            val.configure(text=text, fg=color if color != COLOR_WARN else TEXT_MUTED)

        self._ui(_apply)

    def _set_banner(self, text: str, border_color: str = ACCENT_PURPLE, text_color: str = TEXT_PRIMARY) -> None:
        def _apply() -> None:
            self.banner_frame.configure(highlightbackground=border_color)
            self.status_banner.configure(text=text, fg=text_color)

        self._ui(_apply)

    def _trigger_manual_sync(self) -> None:
        self.auto_uploaded_udid = None
        self.manual_trigger.set()

    def _background_loop(self) -> None:
        while not self.stop_event.is_set():
            self.manual_trigger.clear()

            # 1. Check Apple Mobile Device Service (iTunes / usbmuxd)
            amds_ok, amds_msg = check_apple_mobile_device_service()
            self._set_row(
                self.amds_dot,
                self.amds_val,
                COLOR_SUCCESS if amds_ok else COLOR_ERROR,
                amds_msg,
            )

            # 2. Check pymobiledevice3
            pmd3_ok, pmd3_msg = check_pymobiledevice3_available()
            self._set_row(
                self.pmd3_dot,
                self.pmd3_val,
                COLOR_SUCCESS if pmd3_ok else COLOR_ERROR,
                pmd3_msg,
            )

            if not amds_ok:
                self._set_banner(
                    "خدمة Apple Mobile Device غير مشغّلة — يرجى تثبيت أو فتح iTunes الآن.",
                    border_color=COLOR_ERROR,
                    text_color=COLOR_WARN,
                )
                self._wait_or_trigger(2.5)
                continue

            if not pmd3_ok:
                self._set_banner(
                    "محرك pymobiledevice3 غير متوفر — يرجى تثبيته عبر pip install pymobiledevice3.",
                    border_color=COLOR_ERROR,
                    text_color=COLOR_ERROR,
                )
                self._wait_or_trigger(3.0)
                continue

            # 3. Detect Connected USB iPhone & Trust
            udid, device_name, ios_version, state = detect_usb_iphone()
            if state == "no_device" or not udid:
                self.auto_uploaded_udid = None
                self._set_row(self.iphone_dot, self.iphone_val, COLOR_WARN, "بانتظار توصيل الآيفون...")
                self._set_row(self.plist_dot, self.plist_val, COLOR_WARN, "—")
                self._set_banner("بانتظار توصيل الآيفون عبر كابل USB...", border_color=COLOR_WARN)
                self._wait_or_trigger(2.0)
                continue

            short_udid = f"{udid[:8]}...{udid[-4:]}" if len(udid) > 14 else udid

            if state == "untrusted":
                self._set_row(self.iphone_dot, self.iphone_val, COLOR_WARN, f"متصل ({short_udid}) • بانتظار الوثوق")
                self._set_banner(
                    "تم اكتشاف الآيفون — اضغط على «الوثوق / Trust» وأدخل رمز القفل على شاشة الآيفون.",
                    border_color=COLOR_WARN,
                    text_color=COLOR_WARN,
                )
                self._wait_or_trigger(2.0)
                continue

            self._set_row(
                self.iphone_dot,
                self.iphone_val,
                COLOR_SUCCESS,
                f"{device_name or 'iPhone'} ({short_udid})",
            )

            # 4. Locate & Validate %ProgramData%\Apple\Lockdown\<UDID>.plist
            plist_path = find_lockdown_plist(udid)
            if plist_path is None:
                self._set_row(self.plist_dot, self.plist_val, COLOR_WARN, "بانتظار إنشاء ملف الاقتران...")
                self._set_banner(
                    "يرجى فتح iTunes والتأكد من الضغط على «الوثوق» لإنشاء ملف الاقتران.",
                    border_color=COLOR_WARN,
                    text_color=COLOR_WARN,
                )
                self._wait_or_trigger(2.0)
                continue

            self._set_row(self.plist_dot, self.plist_val, COLOR_SUCCESS, plist_path.name)

            # 5. Upload automatically once per connected UDID (or on manual button click)
            if self.auto_uploaded_udid != udid and not self.is_uploading:
                self.is_uploading = True
                self._set_banner("جاري رفع ملف الاقتران وربط الجهاز بالسيرفر...", border_color=ACCENT_PURPLE_LIGHT)
                try:
                    raw_plist = read_and_validate_plist(plist_path)
                    ok, msg = upload_pairing_to_server(
                        server_url=self.server_var.get(),
                        udid=udid,
                        plist_bytes=raw_plist,
                        client_id=self.client_var.get(),
                        device_name=device_name or "iPhone",
                        ios_version=ios_version or "",
                    )
                    if ok:
                        self.auto_uploaded_udid = udid
                        self._set_banner(
                            f"تم الربط بنجاح ✅ ({short_udid})",
                            border_color=COLOR_SUCCESS,
                            text_color=COLOR_SUCCESS,
                        )
                    else:
                        self._set_banner(msg, border_color=COLOR_ERROR, text_color=COLOR_ERROR)
                except Exception as exc:
                    self._set_banner(
                        f"تعذر قراءة ملف الاقتران: {exc}",
                        border_color=COLOR_ERROR,
                        text_color=COLOR_ERROR,
                    )
                finally:
                    self.is_uploading = False

            self._wait_or_trigger(3.0)

    def _wait_or_trigger(self, seconds: float) -> None:
        end_time = time.monotonic() + seconds
        while time.monotonic() < end_time:
            if self.stop_event.is_set() or self.manual_trigger.is_set():
                return
            time.sleep(0.15)

    def _on_close(self) -> None:
        self.stop_event.set()
        self.root.destroy()


def main() -> None:
    root = tk.Tk()
    R6X9ClientSetupApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
