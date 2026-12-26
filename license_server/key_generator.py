#!/usr/bin/env python3
"""
R6X9 - License Key Generator & Admin CLI
========================================
Interactive Arabic/English admin tool sharing license_server/licenses.db:
  1. Generate N keys at once formatted as R6X9-XXXX-XXXX-XXXX.
  2. Choose exact duration in days (1, 7, 30, or custom days).
  3. List all keys with live status (Unused / Active / Expired / Revoked),
     bound Device ID, and remaining time.
  4. Revoke or permanently delete any key immediately.

R6X9 Administration Console
"""

from __future__ import annotations

import argparse
import datetime
import secrets
import sqlite3
import sys
import time
from pathlib import Path
from typing import List

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = BASE_DIR / "licenses.db"
ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"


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


def generate_single_key() -> str:
    def block() -> str:
        return "".join(secrets.choice(ALPHABET) for _ in range(4))

    return f"R6X9-{block()}-{block()}-{block()}"


def generate_keys(count: int, duration_days: int, note: str = "") -> List[str]:
    init_db()
    now = int(time.time())
    created: List[str] = []
    conn = sqlite3.connect(DB_PATH)
    try:
        while len(created) < count:
            candidate = generate_single_key()
            try:
                conn.execute(
                    """
                    INSERT INTO licenses (key, duration_days, status, created_at, note)
                    VALUES (?, ?, 'unused', ?, ?)
                    """,
                    (candidate, duration_days, now, note),
                )
                created.append(candidate)
            except sqlite3.IntegrityError:
                continue
        conn.commit()
    finally:
        conn.close()
    return created


def format_remaining(status: str, expires_at: int | None, now: int) -> tuple[str, str]:
    if status == "revoked":
        return "Revoked", "—"
    if status == "unused" or not expires_at:
        return "Unused", "Not activated"
    remaining = int(expires_at) - now
    if remaining <= 0:
        return "Expired", "0d 0h 0m"
    days, rem = divmod(remaining, 86400)
    hours, rem = divmod(rem, 3600)
    minutes = rem // 60
    return "Active", f"{days}d {hours}h {minutes}m"


def list_keys() -> None:
    init_db()
    now = int(time.time())
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute(
            "SELECT * FROM licenses ORDER BY created_at DESC"
        ).fetchall()
    finally:
        conn.close()

    if not rows:
        print("\n[R6X9] No license keys found / لا توجد مفاتيح مسجلة بعد.\n")
        return

    header = f"{'KEY':<22} {'DAYS':<5} {'STATUS':<9} {'REMAINING':<15} {'DEVICE ID':<38}"
    print("\n" + "=" * len(header))
    print(header)
    print("-" * len(header))
    for row in rows:
        eff_status, rem_text = format_remaining(row["status"], row["expires_at"], now)
        dev = row["device_id"] or "-"
        print(
            f"{row['key']:<22} {row['duration_days']:<5} {eff_status:<9} {rem_text:<15} {dev:<38}"
        )
    print("=" * len(header))
    print(f"Total keys: {len(rows)} | Powered by R6X9\n")


def revoke_key(key: str) -> bool:
    init_db()
    key = key.strip().upper()
    conn = sqlite3.connect(DB_PATH)
    try:
        cur = conn.execute(
            "UPDATE licenses SET status = 'revoked' WHERE key = ?", (key,)
        )
        conn.commit()
        return cur.rowcount > 0
    finally:
        conn.close()


def delete_key(key: str) -> bool:
    init_db()
    key = key.strip().upper()
    conn = sqlite3.connect(DB_PATH)
    try:
        cur = conn.execute("DELETE FROM licenses WHERE key = ?", (key,))
        conn.commit()
        return cur.rowcount > 0
    finally:
        conn.close()


def prompt_positive_int(prompt: str, default: int | None = None) -> int:
    while True:
        raw = input(prompt).strip()
        if not raw and default is not None:
            return default
        try:
            val = int(raw)
            if val > 0:
                return val
        except ValueError:
            pass
        print("Invalid number / رقم غير صحيح، حاول مرة أخرى.")


def interactive_generate() -> None:
    print("\n--- Generate License Keys / إنشاء مفاتيح تفعيل ---")
    count = prompt_positive_int("How many keys? (e.g. 1, 5, 20) [1]: ", default=1)
    print("Duration presets / اختر المدة بالأيام:")
    print("  [1] 1 Day   (يوم واحد)")
    print("  [2] 7 Days  (7 أيام)")
    print("  [3] 30 Days (30 يوم)")
    print("  [4] Custom  (مدة مخصصة)")
    choice = input("Select duration [1-4]: ").strip()
    if choice == "1":
        days = 1
    elif choice == "2":
        days = 7
    elif choice == "3":
        days = 30
    else:
        days = prompt_positive_int("Enter custom days / أدخل عدد الأيام: ")

    note = input("Optional note / ملاحظة اختيارية: ").strip()
    keys = generate_keys(count=count, duration_days=days, note=note)

    print(f"\n[R6X9] Generated {len(keys)} key(s) for {days} day(s):")
    print("-" * 36)
    for k in keys:
        print(k)
    print("-" * 36)

    save_opt = input("Export keys to a .txt file? (y/N): ").strip().lower()
    if save_opt == "y":
        stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
        out_path = BASE_DIR / f"R6X9_keys_{days}d_{stamp}.txt"
        out_path.write_text("\n".join(keys) + "\n", encoding="utf-8")
        print(f"[R6X9] Saved to {out_path}\n")


def interactive_revoke_or_delete() -> None:
    key = input("\nEnter key to revoke/delete (R6X9-XXXX-XXXX-XXXX): ").strip().upper()
    if not key:
        return
    print("  [1] Revoke key (تعطيل المفتاح مع بقاء السجل)")
    print("  [2] Delete key permanently (حذف المفتاح نهائياً)")
    action = input("Choose [1/2]: ").strip()
    if action == "1":
        if revoke_key(key):
            print(f"[R6X9] Key revoked immediately: {key}\n")
        else:
            print(f"[R6X9] Key not found: {key}\n")
    elif action == "2":
        if delete_key(key):
            print(f"[R6X9] Key deleted permanently: {key}\n")
        else:
            print(f"[R6X9] Key not found: {key}\n")


def interactive_menu() -> None:
    init_db()
    while True:
        print("================================================")
        print("      R6X9 License Key Generator & Manager      ")
        print("         إدارة وتوليد مفاتيح تفعيل R6X9          ")
        print("================================================")
        print("  1. Generate Keys      | توليد مفاتيح جديدة")
        print("  2. List All Keys      | عرض جميع المفاتيح")
        print("  3. Revoke / Delete    | تعطيل أو حذف مفتاح")
        print("  0. Exit               | خروج")
        print("------------------------------------------------")
        choice = input("Select option [0-3]: ").strip()

        if choice == "1":
            interactive_generate()
        elif choice == "2":
            list_keys()
        elif choice == "3":
            interactive_revoke_or_delete()
        elif choice == "0":
            print("[R6X9] Goodbye.")
            break
        else:
            print("Invalid choice / خيار غير صحيح.\n")


def main() -> None:
    parser = argparse.ArgumentParser(description="R6X9 License Key Generator CLI")
    parser.add_argument("--generate", type=int, help="Generate N keys non-interactively")
    parser.add_argument("--days", type=int, default=30, help="Duration in days (with --generate)")
    parser.add_argument("--note", default="", help="Optional note (with --generate)")
    parser.add_argument("--list", action="store_true", help="List all keys")
    parser.add_argument("--revoke", help="Revoke a specific key")
    parser.add_argument("--delete", help="Delete a specific key permanently")
    args = parser.parse_args()

    if args.generate:
        keys = generate_keys(args.generate, args.days, args.note)
        for k in keys:
            print(k)
        return
    if args.list:
        list_keys()
        return
    if args.revoke:
        ok = revoke_key(args.revoke)
        print("REVOKED" if ok else "NOT_FOUND")
        sys.exit(0 if ok else 1)
    if args.delete:
        ok = delete_key(args.delete)
        print("DELETED" if ok else "NOT_FOUND")
        sys.exit(0 if ok else 1)

    interactive_menu()


if __name__ == "__main__":
    main()
