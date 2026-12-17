#!/usr/bin/env python3
"""
SOGPS / R6X9 — VPS Auto-VPN Location & License Server
=====================================================
Flask + SQLite + pymobiledevice3 backend engineered for the
Connect VPN -> Set/Clear Location -> Auto Disconnect VPN workflow.

=====================================================================
دليل إعداد الجسر والـ Pairing لكل جهاز على السيرفر (VPS Setup Guide):
=====================================================================
1. إعداد واجهة الـ VPN (WireGuard / Tunnel) على السيرفر:
   - أنشئ واجهة VPN بشبكة داخلية مثل 10.66.66.1/24 (منفذ UDP 51820).
   - اسمح بتوجيه حركة الشبكة بين عملاء النفق وخدمة tunneld المحلية على السيرفر.

2. إعداد ملف الاقتران (Pairing Record) لكل جهاز iPhone:
   - استخرج ملف `<UDID>.plist` باستخدام أداة `client_setup.py` على جهاز العميل.
   - انسخ ملف `<UDID>.plist` إلى مجلد الاقتران على السيرفر:
       * `vps_server/pairings/<UDID>.plist`
       * وانسخه أيضاً إلى مجلد pymobiledevice3 الافتراضي:
         Linux:   ~/.pymobiledevice3/<UDID>.plist  (أو /var/lib/lockdown/<UDID>.plist)
         Windows: %ProgramData%\\Apple\\Lockdown\\<UDID>.plist

3. تشغيل خدمة RSD Tunneld:
   - هذا السكربت يشغّل `pymobiledevice3 remote tunneld` تلقائياً في الخلفية
     (يتطلب صلاحيات root على Linux أو Administrator على Windows).
   - عند اتصال الآيفون بالنفق مؤقتاً، يتعرف `tunneld` على الجهاز عبر RSD
     وينفّذ `simulate-location set -- <lat> <lng>` خلال 1-3 ثوانٍ ثم يرد `{"status": "ok"}`
     ليقوم تطبيق iOS بفصل الـ VPN تلقائياً وإخفاء الأيقونة من الشريط العلوي.
=====================================================================
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import hmac
import json
import logging
import os
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.request
import uuid
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

from flask import Flask, Response, request

BASE_DIR = Path(__file__).resolve().parent
PAIRINGS_DIR = BASE_DIR / "pairings"
PAIRINGS_DIR.mkdir(parents=True, exist_ok=True)

# Reuse existing license_server/licenses.db if present so generated keys work immediately
SHARED_DB = BASE_DIR.parent / "license_server" / "licenses.db"
DB_PATH = SHARED_DB if SHARED_DB.parent.is_dir() else (BASE_DIR / "licenses.db")

ALLOWED_BUNDLE_IDS = {"com.mjro7.sogps", "com.r6x9.gps"}
REPLAY_WINDOW_SECONDS = 300
DEFAULT_PORT = 5050
TUNNELD_API_URL = os.environ.get("SOGPS_TUNNELD_URL", "http://127.0.0.1:49151/")

# Shared HMAC-SHA256 secret matching LocationBridgeManager.swift
HMAC_SECRET = os.environ.get(
    "R6X9_HMAC_SECRET",
    "R6X9_S3cur3_Hmac_K3y_2026_!9x#7pQ2mV8zL4wK",
).encode("utf-8")

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [SOGPS-VPS] [%(levelname)s] %(message)s",
    datefmt="%H:%M:%S",
)
logger = logging.getLogger("sogps.vps")

app = Flask(__name__)

_nonce_lock = threading.Lock()
_seen_nonces: Dict[str, float] = {}
_dvt_lock = threading.Lock()


# MARK: - Database Helpers


def init_db() -> None:
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(DB_PATH)
    try:
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS licenses (
                key TEXT PRIMARY KEY,
                duration_days INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'unused',
                device_id TEXT,
                created_at INTEGER NOT NULL,
                activated_at INTEGER,
                expires_at INTEGER,
                last_verified_at INTEGER,
                note TEXT DEFAULT ''
            )
            """
        )
        conn.commit()
    finally:
        conn.close()


def get_db() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH, timeout=15)
    conn.row_factory = sqlite3.Row
    return conn


def iso_utc(ts: Optional[int]) -> str:
    if not ts:
        return ""
    return datetime.datetime.fromtimestamp(ts, tz=datetime.timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%SZ"
    )


# MARK: - HMAC-SHA256 Signing & Verification


def compute_hmac(timestamp: str, nonce: str, raw_body: bytes) -> str:
    canonical = f"{timestamp}.{nonce}.".encode("utf-8") + raw_body
    return hmac.new(HMAC_SECRET, canonical, hashlib.sha256).hexdigest()


def verify_signed_request() -> Tuple[bool, str]:
    timestamp = (request.headers.get("X-R6X9-Timestamp") or "").strip()
    nonce = (request.headers.get("X-R6X9-Nonce") or "").strip()
    signature = (request.headers.get("X-R6X9-Signature") or "").strip().lower()
    bundle_id = (request.headers.get("X-R6X9-Bundle") or "").strip()

    if bundle_id not in ALLOWED_BUNDLE_IDS:
        return False, "معرّف التطبيق غير مصرح به"

    if not timestamp or not nonce or not signature:
        return False, "توقيع الطلب مفقود"

    try:
        ts_int = int(timestamp)
    except ValueError:
        return False, "طابع زمني غير صالح"

    now = time.time()
    if abs(now - ts_int) > REPLAY_WINDOW_SECONDS:
        return False, "انتهت صلاحية وقت الطلب"

    with _nonce_lock:
        cutoff = now - REPLAY_WINDOW_SECONDS
        for k in [k for k, v in _seen_nonces.items() if v < cutoff]:
            _seen_nonces.pop(k, None)
        if nonce in _seen_nonces:
            return False, "طلب مكرر مرفوض"
        _seen_nonces[nonce] = now

    raw_body = request.get_data(cache=True) or b""
    expected = compute_hmac(timestamp, nonce, raw_body)
    if not hmac.compare_digest(expected, signature):
        return False, "فشل التحقق من توقيع HMAC"

    return True, "ok"


def signed_json(payload: Dict[str, Any], status_code: int = 200) -> Response:
    payload = dict(payload)
    payload["server_time"] = int(time.time())

    body_bytes = json.dumps(
        payload,
        ensure_ascii=False,
        separators=(",", ":"),
        sort_keys=True,
    ).encode("utf-8")

    ts = str(int(time.time()))
    nonce = uuid.uuid4().hex
    sig = compute_hmac(ts, nonce, body_bytes)

    resp = Response(body_bytes, status=status_code, mimetype="application/json")
    resp.headers["X-R6X9-Timestamp"] = ts
    resp.headers["X-R6X9-Nonce"] = nonce
    resp.headers["X-R6X9-Signature"] = sig
    return resp


def validate_active_license(key: str, device_id: str) -> Tuple[bool, str, Optional[sqlite3.Row]]:
    now = int(time.time())
    conn = get_db()
    try:
        row = conn.execute("SELECT * FROM licenses WHERE key = ?", (key,)).fetchone()
        if row is None:
            return False, "مفتاح الترخيص غير موجود.", None
        if row["status"] == "revoked":
            return False, "تم إلغاء هذا المفتاح من الإدارة.", None
        if row["status"] != "active" or row["device_id"] != device_id:
            return False, "المفتاح غير مفعّل على هذا الجهاز.", None
        expires_at = int(row["expires_at"] or 0)
        if now >= expires_at:
            return False, "انتهت صلاحية اشتراكك.", None
        conn.execute("UPDATE licenses SET last_verified_at = ? WHERE key = ?", (now, key))
        conn.commit()
        return True, "ok", row
    finally:
        conn.close()


# MARK: - pymobiledevice3 RSD Tunnel & DVT Location Simulation


def get_pmd3_cmd() -> list[str]:
    exe = shutil.which("pymobiledevice3")
    if exe:
        return [exe]
    return [sys.executable, "-m", "pymobiledevice3"]


def sync_pairings_to_pmd3_home() -> None:
    """Copy any `<UDID>.plist` from vps_server/pairings/ into ~/.pymobiledevice3/ automatically."""
    target_dir = Path.home() / ".pymobiledevice3"
    target_dir.mkdir(parents=True, exist_ok=True)
    for plist_file in PAIRINGS_DIR.glob("*.plist"):
        dest = target_dir / plist_file.name
        if not dest.exists() or plist_file.stat().st_mtime > dest.stat().st_mtime:
            try:
                shutil.copy2(plist_file, dest)
                logger.info("Synced pairing record -> %s", dest)
            except OSError as exc:
                logger.warning("Could not sync pairing %s: %s", plist_file.name, exc)


def query_rsd_endpoint(pairing_udid: str) -> Optional[Tuple[str, int]]:
    """Query local `pymobiledevice3 remote tunneld` registry for the device's RSD address & port."""
    try:
        with urllib.request.urlopen(TUNNELD_API_URL, timeout=2.5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None

    if not isinstance(data, dict):
        return None

    def extract(entries: Any) -> Optional[Tuple[str, int]]:
        if not isinstance(entries, list):
            return None
        for item in entries:
            if not isinstance(item, dict):
                continue
            addr = item.get("tunnel-address") or item.get("address")
            port = item.get("tunnel-port") or item.get("rsd-port")
            if addr and isinstance(port, int) and port > 0:
                return str(addr), port
        return None

    if pairing_udid and pairing_udid in data:
        hit = extract(data[pairing_udid])
        if hit:
            return hit

    for _udid, entries in data.items():
        hit = extract(entries)
        if hit:
            return hit
    return None


def execute_simulate_location(
    action: str,
    lat: Optional[float] = None,
    lng: Optional[float] = None,
    pairing_udid: str = "",
) -> Tuple[bool, str]:
    """
    Execute `pymobiledevice3 developer dvt simulate-location set -- <lat> <lng>`
    or `clear` over the active RSD tunnel.
    """
    sync_pairings_to_pmd3_home()
    pmd3 = get_pmd3_cmd()

    cmd = [*pmd3, "developer", "dvt", "simulate-location", action]

    rsd = query_rsd_endpoint(pairing_udid)
    if rsd is not None:
        rsd_host, rsd_port = rsd
        cmd.extend(["--rsd", rsd_host, str(rsd_port)])
    elif pairing_udid:
        cmd.extend(["--udid", pairing_udid])

    if action == "set":
        if lat is None or lng is None:
            return False, "إحداثيات غير صالحة."
        cmd.extend(["--", f"{lat:.6f}", f"{lng:.6f}"])

    logger.info("Executing DVT command: %s", " ".join(cmd))

    with _dvt_lock:
        try:
            result = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=12,
                check=False,
            )
            if result.returncode == 0:
                return True, "location set" if action == "set" else "location cleared"
            err = (result.stderr or result.stdout or "").strip()
            logger.warning("pymobiledevice3 failed (code %d): %s", result.returncode, err)
            return False, f"تعذر تنفيذ أمر الموقع على الجهاز: {err[:180] or 'تأكد من اتصال النفق وملف الاقتران'}"
        except subprocess.TimeoutExpired:
            return False, "انتهت مهلة تنفيذ أمر الموقع على الجهاز (Timeout)."
        except FileNotFoundError:
            return False, "مكتبة pymobiledevice3 غير مثبّتة على السيرفر."
        except Exception as exc:
            return False, f"خطأ داخلي في تنفيذ المحاكاة: {exc}"


class TunneldBackgroundService:
    """Runs `pymobiledevice3 remote tunneld` continuously in a background thread."""

    def __init__(self) -> None:
        self._stop = threading.Event()
        self._proc: Optional[subprocess.Popen[str]] = None
        self._thread = threading.Thread(target=self._run, name="vps-tunneld", daemon=True)

    def start(self) -> None:
        self._thread.start()

    def _run(self) -> None:
        cmd = [*get_pmd3_cmd(), "remote", "tunneld"]
        logger.info("Starting background RSD tunneld: %s", " ".join(cmd))
        while not self._stop.is_set():
            try:
                proc = subprocess.Popen(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    bufsize=1,
                )
                self._proc = proc
                if proc.stdout:
                    for line in proc.stdout:
                        if self._stop.is_set():
                            break
                        cleaned = line.strip()
                        if cleaned:
                            logger.info("[tunneld] %s", cleaned)
                code = proc.wait()
                if not self._stop.is_set():
                    logger.warning("tunneld exited (%s), restarting in 3s...", code)
                    time.sleep(3.0)
            except FileNotFoundError:
                logger.error("pymobiledevice3 not installed on VPS.")
                return
            except Exception as exc:
                logger.error("tunneld error: %s", exc)
                time.sleep(3.0)


# MARK: - HTTP Endpoints


@app.get("/health")
def health() -> Response:
    return signed_json({"status": "ok", "service": "SOGPS Auto-VPN VPS Server"})


@app.post("/api/activate")
def api_activate() -> Response:
    ok, reason = verify_signed_request()
    if not ok:
        return signed_json({"valid": False, "status": "unauthorized", "message": reason}, 401)

    data = request.get_json(silent=True) or {}
    key = str(data.get("key", "")).strip().upper()
    device_id = str(data.get("device_id", "")).strip()
    if not key or not device_id:
        return signed_json({"valid": False, "status": "invalid_request", "message": "بيانات التفعيل ناقصة."}, 400)

    now = int(time.time())
    conn = get_db()
    try:
        row = conn.execute("SELECT * FROM licenses WHERE key = ?", (key,)).fetchone()
        if row is None:
            return signed_json({"valid": False, "status": "not_found", "message": "مفتاح الترخيص غير صحيح."}, 403)
        if row["status"] == "revoked":
            return signed_json({"valid": False, "status": "revoked", "message": "تم إيقاف هذا المفتاح."}, 403)

        duration_days = int(row["duration_days"])
        if row["status"] == "unused" or not row["device_id"]:
            expires_at = now + duration_days * 86400
            conn.execute(
                """
                UPDATE licenses
                SET status = 'active', device_id = ?, activated_at = ?, expires_at = ?, last_verified_at = ?
                WHERE key = ?
                """,
                (device_id, now, expires_at, now, key),
            )
            conn.commit()
            return signed_json(
                {
                    "valid": True,
                    "status": "active",
                    "expires_at": iso_utc(expires_at),
                    "remaining_seconds": max(0, expires_at - now),
                    "message": "تم التفعيل بنجاح.",
                },
                200,
            )

        if row["device_id"] != device_id:
            return signed_json({"valid": False, "status": "device_mismatch", "message": "المفتاح مرتبط بجهاز آخر."}, 403)

        expires_at = int(row["expires_at"] or 0)
        if now >= expires_at:
            return signed_json({"valid": False, "status": "expired", "message": "انتهت صلاحية المفتاح."}, 403)

        conn.execute("UPDATE licenses SET last_verified_at = ? WHERE key = ?", (now, key))
        conn.commit()
        return signed_json(
            {
                "valid": True,
                "status": "active",
                "expires_at": iso_utc(expires_at),
                "remaining_seconds": max(0, expires_at - now),
                "message": "الاشتراك نشط.",
            },
            200,
        )
    finally:
        conn.close()


@app.post("/api/verify")
def api_verify() -> Response:
    ok, reason = verify_signed_request()
    if not ok:
        return signed_json({"valid": False, "status": "unauthorized", "message": reason}, 401)

    data = request.get_json(silent=True) or {}
    key = str(data.get("key", "")).strip().upper()
    device_id = str(data.get("device_id", "")).strip()
    valid, msg, row = validate_active_license(key, device_id)
    if not valid or row is None:
        return signed_json({"valid": False, "status": "invalid", "message": msg}, 403)

    now = int(time.time())
    expires_at = int(row["expires_at"] or 0)
    return signed_json(
        {
            "valid": True,
            "status": "active",
            "expires_at": iso_utc(expires_at),
            "remaining_seconds": max(0, expires_at - now),
            "message": "الاشتراك ساري.",
        },
        200,
    )


@app.post("/api/location/set")
def api_location_set() -> Response:
    ok, reason = verify_signed_request()
    if not ok:
        return signed_json({"status": "error", "message": reason}, 401)

    data = request.get_json(silent=True) or {}
    key = str(data.get("license_key", "")).strip().upper()
    device_id = str(data.get("device_id", "")).strip()
    pairing_udid = str(data.get("pairing_udid", "")).strip()

    valid, msg, _ = validate_active_license(key, device_id)
    if not valid:
        return signed_json({"status": "error", "message": msg}, 403)

    try:
        lat = float(data["lat"])
        lng = float(data["lng"])
    except (KeyError, TypeError, ValueError):
        return signed_json({"status": "error", "message": "إحداثيات Lat/Lng غير صالحة."}, 400)

    if not (-90.0 <= lat <= 90.0 and -180.0 <= lng <= 180.0):
        return signed_json({"status": "error", "message": "الإحداثيات خارج النطاق المسموح."}, 400)

    success, result_msg = execute_simulate_location("set", lat=lat, lng=lng, pairing_udid=pairing_udid)
    if success:
        return signed_json({"status": "ok", "message": "location set", "lat": lat, "lng": lng}, 200)
    return signed_json({"status": "error", "message": result_msg}, 502)


@app.post("/api/location/clear")
def api_location_clear() -> Response:
    ok, reason = verify_signed_request()
    if not ok:
        return signed_json({"status": "error", "message": reason}, 401)

    data = request.get_json(silent=True) or {}
    key = str(data.get("license_key", "")).strip().upper()
    device_id = str(data.get("device_id", "")).strip()
    pairing_udid = str(data.get("pairing_udid", "")).strip()

    valid, msg, _ = validate_active_license(key, device_id)
    if not valid:
        return signed_json({"status": "error", "message": msg}, 403)

    success, result_msg = execute_simulate_location("clear", pairing_udid=pairing_udid)
    if success:
        return signed_json({"status": "ok", "message": "location cleared"}, 200)
    return signed_json({"status": "error", "message": result_msg}, 502)


def main() -> None:
    parser = argparse.ArgumentParser(description="SOGPS / R6X9 Auto-VPN VPS Server")
    parser.add_argument("--host", default="0.0.0.0", help="Bind IP (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="Listen port (default: 5050)")
    parser.add_argument("--no-tunneld", action="store_true", help="Do not start pymobiledevice3 remote tunneld")
    args = parser.parse_args()

    init_db()
    sync_pairings_to_pmd3_home()

    if not args.no_tunneld:
        TunneldBackgroundService().start()

    logger.info("===================================================")
    logger.info("  SOGPS / R6X9 VPS Server listening on %s:%d", args.host, args.port)
    logger.info("  Pairings dir: %s", PAIRINGS_DIR)
    logger.info("  Licenses DB : %s", DB_PATH)
    logger.info("===================================================")

    app.run(host=args.host, port=args.port, threaded=True)


if __name__ == "__main__":
    main()
