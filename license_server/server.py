#!/usr/bin/env python3
"""
R6X9 - Secure License Validation Server
=======================================
Flask + SQLite license server listening on port 5050 with:
  - POST /api/activate : Validates license key, enforces HWID device_id lock, activates expiry.
  - POST /api/verify   : Periodic heartbeat check for active key + device_id binding.
  - HMAC-SHA256 request verification + timestamp/nonce replay protection.
  - HMAC-SHA256 signed JSON responses to prevent fake server spoofing.
  - Optional TLS (--tls) using ../ssl_certs/R6X9_Server.crt and R6X9_Server.key.

R6X9 Security Engine
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import hmac
import json
import logging
import os
import socket
import sqlite3
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Dict, Tuple

from flask import Flask, Response, request

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = BASE_DIR / "licenses.db"
CERTS_DIR = BASE_DIR.parent / "ssl_certs"

EXPECTED_BUNDLE_ID = "com.r6x9.gps"
REPLAY_WINDOW_SECONDS = 300
DEFAULT_PORT = 5050

# Must match SecurityGuard.swift shared HMAC secret
HMAC_SECRET = os.environ.get(
    "R6X9_HMAC_SECRET",
    "R6X9_S3cur3_Hmac_K3y_2026_!9x#7pQ2mV8zL4wK",
).encode("utf-8")

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [R6X9-LICENSE] [%(levelname)s] %(message)s",
    datefmt="%H:%M:%S",
)
logger = logging.getLogger("r6x9.license")

app = Flask(__name__)

_nonce_lock = threading.Lock()
_seen_nonces: Dict[str, float] = {}


def init_db() -> None:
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


def compute_hmac(timestamp: str, nonce: str, raw_body: bytes) -> str:
    canonical = f"{timestamp}.{nonce}.".encode("utf-8") + raw_body
    return hmac.new(HMAC_SECRET, canonical, hashlib.sha256).hexdigest()


def verify_signed_request() -> Tuple[bool, str]:
    timestamp = (request.headers.get("X-R6X9-Timestamp") or "").strip()
    nonce = (request.headers.get("X-R6X9-Nonce") or "").strip()
    signature = (request.headers.get("X-R6X9-Signature") or "").strip().lower()
    bundle_id = (request.headers.get("X-R6X9-Bundle") or "").strip()

    if bundle_id != EXPECTED_BUNDLE_ID:
        return False, "معرّف التطبيق غير مصرح به (Bundle mismatch)"

    if not timestamp or not nonce or not signature:
        return False, "توقيع الطلب مفقود (Missing HMAC headers)"

    try:
        ts_int = int(timestamp)
    except ValueError:
        return False, "طابع زمني غير صالح (Invalid timestamp)"

    now = time.time()
    if abs(now - ts_int) > REPLAY_WINDOW_SECONDS:
        return False, "انتهت صلاحية وقت الطلب (Timestamp expired)"

    with _nonce_lock:
        cutoff = now - REPLAY_WINDOW_SECONDS
        expired = [k for k, v in _seen_nonces.items() if v < cutoff]
        for k in expired:
            _seen_nonces.pop(k, None)

        if nonce in _seen_nonces:
            return False, "طلب مكرر مرفوض (Replay detected)"
        _seen_nonces[nonce] = now

    raw_body = request.get_data(cache=True) or b""
    expected_sig = compute_hmac(timestamp, nonce, raw_body)
    if not hmac.compare_digest(expected_sig, signature):
        return False, "فشل التحقق من توقيع الأمان (Invalid HMAC signature)"

    return True, "ok"


def signed_json_response(payload: Dict[str, Any], status_code: int = 200) -> Response:
    payload = dict(payload)
    payload["server_time"] = int(time.time())
    payload["brand"] = "R6X9"

    body_bytes = json.dumps(
        payload,
        ensure_ascii=False,
        separators=(",", ":"),
        sort_keys=True,
    ).encode("utf-8")

    resp_ts = str(int(time.time()))
    resp_nonce = uuid.uuid4().hex
    resp_sig = compute_hmac(resp_ts, resp_nonce, body_bytes)

    response = Response(body_bytes, status=status_code, mimetype="application/json")
    response.headers["X-R6X9-Timestamp"] = resp_ts
    response.headers["X-R6X9-Nonce"] = resp_nonce
    response.headers["X-R6X9-Signature"] = resp_sig
    return response


def iso_utc(ts: int | None) -> str:
    if not ts:
        return ""
    return datetime.datetime.fromtimestamp(ts, tz=datetime.timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%SZ"
    )


@app.get("/health")
def health() -> Response:
    return signed_json_response(
        {"valid": True, "status": "ok", "service": "R6X9 License Server"}
    )


@app.post("/api/activate")
def activate_license() -> Response:
    ok, reason = verify_signed_request()
    if not ok:
        logger.warning("Rejected /api/activate from %s: %s", request.remote_addr, reason)
        return signed_json_response(
            {"valid": False, "status": "unauthorized", "message": reason},
            status_code=401,
        )

    data = request.get_json(silent=True) or {}
    key = str(data.get("key", "")).strip().upper()
    device_id = str(data.get("device_id", "")).strip()

    if not key or not device_id:
        return signed_json_response(
            {
                "valid": False,
                "status": "invalid_request",
                "message": "يرجى إدخال مفتاح التفعيل ومعرّف الجهاز.",
            },
            status_code=400,
        )

    now = int(time.time())
    conn = get_db()
    try:
        row = conn.execute("SELECT * FROM licenses WHERE key = ?", (key,)).fetchone()
        if row is None:
            logger.info("Activation failed (not found): %s", key)
            return signed_json_response(
                {
                    "valid": False,
                    "status": "not_found",
                    "message": "مفتاح التفعيل غير صحيح.",
                },
                status_code=403,
            )

        status = row["status"]
        bound_device = row["device_id"]
        duration_days = int(row["duration_days"])
        expires_at = row["expires_at"]

        if status == "revoked":
            logger.info("Activation blocked (revoked): %s", key)
            return signed_json_response(
                {
                    "valid": False,
                    "status": "revoked",
                    "message": "تم إلغاء هذا المفتاح من قبل الإدارة.",
                },
                status_code=403,
            )

        if status == "unused" or not bound_device:
            expires_at = now + duration_days * 86400
            conn.execute(
                """
                UPDATE licenses
                SET status = 'active',
                    device_id = ?,
                    activated_at = ?,
                    expires_at = ?,
                    last_verified_at = ?
                WHERE key = ?
                """,
                (device_id, now, expires_at, now, key),
            )
            conn.commit()
            logger.info(
                "Activated NEW key %s -> device %s (%d days)",
                key,
                device_id,
                duration_days,
            )
            return signed_json_response(
                {
                    "valid": True,
                    "status": "active",
                    "key": key,
                    "device_id": device_id,
                    "duration_days": duration_days,
                    "expires_at": iso_utc(expires_at),
                    "expires_at_ts": expires_at,
                    "remaining_seconds": max(0, expires_at - now),
                    "message": "تم تفعيل الاشتراك بنجاح.",
                },
                status_code=200,
            )

        # Already bound to a device -> enforce HWID lock
        if bound_device != device_id:
            logger.warning(
                "HWID lock rejected key %s: bound=%s attempted=%s",
                key,
                bound_device,
                device_id,
            )
            return signed_json_response(
                {
                    "valid": False,
                    "status": "device_mismatch",
                    "message": "هذا المفتاح مرتبط بجهاز آخر ولا يمكن استخدامه هنا.",
                },
                status_code=403,
            )

        if expires_at is not None and now >= int(expires_at):
            logger.info("Activation rejected (expired): %s", key)
            return signed_json_response(
                {
                    "valid": False,
                    "status": "expired",
                    "expires_at": iso_utc(int(expires_at)),
                    "expires_at_ts": int(expires_at),
                    "remaining_seconds": 0,
                    "message": "انتهت صلاحية هذا المفتاح.",
                },
                status_code=403,
            )

        conn.execute(
            "UPDATE licenses SET last_verified_at = ? WHERE key = ?",
            (now, key),
        )
        conn.commit()
        exp_int = int(expires_at) if expires_at else now
        logger.info("Re-activated existing key %s on bound device %s", key, device_id)
        return signed_json_response(
            {
                "valid": True,
                "status": "active",
                "key": key,
                "device_id": device_id,
                "duration_days": duration_days,
                "expires_at": iso_utc(exp_int),
                "expires_at_ts": exp_int,
                "remaining_seconds": max(0, exp_int - now),
                "message": "الاشتراك نشط ومفعّل على هذا الجهاز.",
            },
            status_code=200,
        )
    finally:
        conn.close()


@app.post("/api/verify")
def verify_license() -> Response:
    ok, reason = verify_signed_request()
    if not ok:
        logger.warning("Rejected /api/verify from %s: %s", request.remote_addr, reason)
        return signed_json_response(
            {"valid": False, "status": "unauthorized", "message": reason},
            status_code=401,
        )

    data = request.get_json(silent=True) or {}
    key = str(data.get("key", "")).strip().upper()
    device_id = str(data.get("device_id", "")).strip()

    if not key or not device_id:
        return signed_json_response(
            {
                "valid": False,
                "status": "invalid_request",
                "message": "بيانات التحقق غير مكتملة.",
            },
            status_code=400,
        )

    now = int(time.time())
    conn = get_db()
    try:
        row = conn.execute("SELECT * FROM licenses WHERE key = ?", (key,)).fetchone()
        if row is None:
            return signed_json_response(
                {
                    "valid": False,
                    "status": "not_found",
                    "message": "المفتاح غير موجود أو تم حذفه.",
                },
                status_code=403,
            )

        if row["status"] == "revoked":
            return signed_json_response(
                {
                    "valid": False,
                    "status": "revoked",
                    "message": "تم إيقاف الاشتراك من قبل الإدارة.",
                },
                status_code=403,
            )

        if row["status"] != "active" or row["device_id"] != device_id:
            return signed_json_response(
                {
                    "valid": False,
                    "status": "device_mismatch",
                    "message": "الجهاز غير مطابق لمفتاح التفعيل.",
                },
                status_code=403,
            )

        expires_at = int(row["expires_at"] or 0)
        if now >= expires_at:
            return signed_json_response(
                {
                    "valid": False,
                    "status": "expired",
                    "expires_at": iso_utc(expires_at),
                    "expires_at_ts": expires_at,
                    "remaining_seconds": 0,
                    "message": "انتهت مدة اشتراكك.",
                },
                status_code=403,
            )

        conn.execute(
            "UPDATE licenses SET last_verified_at = ? WHERE key = ?",
            (now, key),
        )
        conn.commit()
        return signed_json_response(
            {
                "valid": True,
                "status": "active",
                "key": key,
                "device_id": device_id,
                "duration_days": int(row["duration_days"]),
                "expires_at": iso_utc(expires_at),
                "expires_at_ts": expires_at,
                "remaining_seconds": max(0, expires_at - now),
                "message": "الاشتراك ساري المفعول.",
            },
            status_code=200,
        )
    finally:
        conn.close()


def detect_lan_ip() -> str:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        return sock.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        sock.close()


def main() -> None:
    parser = argparse.ArgumentParser(description="R6X9 License Validation Server")
    parser.add_argument("--host", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="Port (default: 5050)")
    parser.add_argument("--tls", action="store_true", help="Enable HTTPS using ssl_certs/R6X9_Server.*")
    args = parser.parse_args()

    init_db()
    lan_ip = detect_lan_ip()

    ssl_context = None
    scheme = "http"
    if args.tls:
        cert_file = CERTS_DIR / "R6X9_Server.crt"
        key_file = CERTS_DIR / "R6X9_Server.key"
        if not cert_file.is_file() or not key_file.is_file():
            logger.error("TLS certificates missing in %s. Run generate_ssl.py first.", CERTS_DIR)
            raise SystemExit(1)
        ssl_context = (str(cert_file), str(key_file))
        scheme = "https"

    logger.info("==========================================")
    logger.info("  R6X9 License Server | Security Engine")
    logger.info("  URL: %s://%s:%d", scheme, lan_ip, args.port)
    logger.info("  DB : %s", DB_PATH)
    logger.info("==========================================")

    app.run(host=args.host, port=args.port, threaded=True, ssl_context=ssl_context)


if __name__ == "__main__":
    main()
