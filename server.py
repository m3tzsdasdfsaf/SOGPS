import os
import plistlib
import shutil
import subprocess
import sys
import time
from pathlib import Path

# مسار حفظ الملف على سطح المكتب
DESKTOP_DIR = Path.home() / "Desktop"
CHECK_INTERVAL = 2  # فحص كل ثانيتين


def check_dependencies():
  """التأكد من تثبيت pymobiledevice3"""
  try:
    import pymobiledevice3  # noqa: F401
  except ImportError:
    print("[!] مكتبة pymobiledevice3 غير مثبتة.")
    print("[*] قم بتثبيتها أولاً بالأمر:")
    print("    pip install pymobiledevice3")
    input("\nاضغط Enter للخروج...")
    sys.exit(1)


def get_connected_udid():
  """فحص وجود آيفون مشبوك وإرجاع الـ UDID الخاص به"""
  try:
    res = subprocess.run(
        [sys.executable, "-m", "pymobiledevice3", "usbmux", "list"],
        capture_output=True,
        text=True,
        timeout=5,
    )
    if res.returncode != 0:
      return None

    import json

    devices = json.loads(res.stdout)
    for d in devices:
      if d.get("ConnectionType") == "USB":
        return d.get("Identifier")
    return None
  except Exception:
    return None


def verify_pairing_file(file_path: Path) -> bool:
  """التأكد من أن ملف الاقتران سليم ويحتوي على المفاتيح المطلوبة"""
  if not file_path.exists() or file_path.stat().st_size == 0:
    return False
  try:
    with open(file_path, "rb") as f:
      data = plistlib.load(f)
    required_keys = [
        "DeviceCertificate",
        "HostCertificate",
        "HostPrivateKey",
        "RootCertificate",
        "SystemBUID",
    ]
    missing = [k for k in required_keys if k not in data]
    if missing:
      print(f"[!] تنبيه: الملف ناقص بعض المفاتيح: {missing}")
      return False
    return True
  except Exception as e:
    print(f"[!] خطأ أثناء فحص الملف: {e}")
    return False


def find_existing_pairing(udid: str) -> Path | None:
  """البحث عن ملف الاقتران الذي ينشئه نظام ويندوز / آيتونز تلقائياً بعد الوثوق"""
  program_data = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData"))
  apple_lockdown = program_data / "Apple" / "Lockdown" / f"{udid}.plist"
  if apple_lockdown.exists():
    return apple_lockdown
  return None


def export_pairing(udid: str):
  output_file = DESKTOP_DIR / f"{udid}.mobiledevicepairing"
  print(f"\n[+] تم اكتشاف جهاز آيفون مشبوك! (UDID: {udid})")
  print("[*] جاري التحقق من حالة الوثوق (Trust) واستخراج ملف الاقتران...")

  # محاولة تنفيذ اقتران عبر pymobiledevice3 لضمان إنشاء الملف وتحديثه
  subprocess.run(
      [sys.executable, "-m", "pymobiledevice3", "lockdown", "pair"],
      capture_output=True,
      text=True,
      timeout=30,
  )

  # البحث عن الملف الرسمي من مسار Apple Lockdown
  existing = find_existing_pairing(udid)
  if existing:
    shutil.copy2(existing, output_file)
  else:
    # محاولة بديلة عبر حفظ سجل الاقتران مباشرة
    print("[*] لم يُعثر على الملف في مسار النظام، جاري المحاولة اليدوية...")
    res = subprocess.run(
        [sys.executable, "-m", "pymobiledevice3", "lockdown", "pair"],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
      print(
          "[!] تأكد من فتح شاشة الآيفون والضغط على 'الوثوق (Trust)' ثم إدخال"
          " رمز القفل."
      )
      return False
    existing = find_existing_pairing(udid)
    if existing:
      shutil.copy2(existing, output_file)

  if verify_pairing_file(output_file):
    print("\n" + "=" * 50)
    print("[✔] تم استخراج ملف الاقتران وفحصه بنجاح 100%!")
    print(f"[✔] مسار الملف: {output_file}")
    print("=" * 50)
    return True
  else:
    print(
        "[X] فشل التحقق من سلامة الملف. تأكد من الضغط على 'الوثوق' في الآيفون"
        " وأعد المحاولة."
    )
    return False


def main():
  check_dependencies()
  print("=" * 50)
  print("  أداة استخراج ملف الاقتران التلقائية (r6x9)")
  print("=" * 50)
  print("[*] في انتظار شبك الآيفون بالكابل (USB)...")
  print("    (اضغط Ctrl+C لإلغاء الانتظار)\n")

  while True:
    udid = get_connected_udid()
    if udid:
      success = export_pairing(udid)
      if success:
        break
      else:
        print("\n[*] جاري إعادة المحاولة خلال 3 ثوانٍ...")
        time.sleep(3)
    else:
      time.sleep(CHECK_INTERVAL)

  input("\nاضغط Enter لإغلاق النافذة...")


if __name__ == "__main__":
  main()