#!/usr/bin/env python3
"""
r6x9 IPA Pairing Injector (GUI)
===============================
Injects an iOS pairing file (.mobiledevicepairing / .plist) and the local
`r6x9.jpg` branding asset directly into `Payload/*.app/` inside an `.ipa`,
preserving Mach-O executable permissions so the resulting `*_paired.ipa`
is immediately ready for signing and installation.

Bundled filenames recognized automatically by the r6x9 iOS app on launch:
  - Payload/<App>.app/r6x9_bundled_pairing.plist
  - Payload/<App>.app/r6x9.jpg
"""

import os
import plistlib
import shutil
import tempfile
import threading
import zipfile
from pathlib import Path
import tkinter as tk
from tkinter import filedialog, messagebox

BUNDLED_PAIRING_FILENAME = "r6x9_bundled_pairing.plist"
BUNDLED_IMAGE_FILENAME = "r6x9.jpg"

BG_DARK = "#091220"
SURFACE = "#101B2E"
SURFACE_ELEV = "#182640"
ACCENT = "#800080"
ACCENT_BRIGHT = "#B33CB3"
TEXT_PRIMARY = "#FFFFFF"
TEXT_MUTED = "#A6B4CC"
SUCCESS = "#2ED573"
WARNING = "#FFA502"
DANGER = "#FF4757"


def validate_pairing_file(path: Path) -> str:
    """Validates that the selected file is a readable plist pairing record."""
    data = path.read_bytes()
    if not data:
        raise ValueError("Pairing file is empty.")
    try:
        parsed = plistlib.loads(data)
        if not isinstance(parsed, dict):
            raise ValueError("Pairing plist root is not a dictionary.")
        if "public_key" in parsed and "private_key" in parsed:
            return "RemotePairing (RpPairingFile)"
        if "DeviceCertificate" in parsed and "HostPrivateKey" in parsed:
            return "Lockdown Pairing Record (.mobiledevicepairing)"
        if "HostID" in parsed or "SystemBUID" in parsed or "RootCertificate" in parsed:
            return "iOS Pairing Plist"
        return f"Plist ({len(parsed)} keys)"
    except Exception as exc:
        raise ValueError(f"Invalid plist pairing file: {exc}") from exc


def inject_into_ipa(
    ipa_path: Path,
    pairing_path: Path,
    image_path: Path | None,
    output_path: Path,
    log_cb,
) -> Path:
    """Unpacks the IPA, injects pairing + r6x9.jpg into Payload/*.app/, preserves POSIX perms, and re-packs."""
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA not found: {ipa_path}")
    if not pairing_path.is_file():
        raise FileNotFoundError(f"Pairing file not found: {pairing_path}")

    pairing_kind = validate_pairing_file(pairing_path)
    log_cb(f"[OK] Validated pairing record: {pairing_kind}")

    orig_attrs: dict[str, int] = {}
    app_dir_rel: str | None = None

    with tempfile.TemporaryDirectory(prefix="r6x9_ipa_") as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)
        log_cb(f"[1/4] Extracting {ipa_path.name} ...")

        with zipfile.ZipFile(ipa_path, "r") as zin:
            for info in zin.infolist():
                norm = info.filename.replace("\\", "/")
                orig_attrs[norm] = info.external_attr
                if app_dir_rel is None and norm.startswith("Payload/"):
                    parts = norm.split("/")
                    if len(parts) >= 2 and parts[1].endswith(".app"):
                        app_dir_rel = f"Payload/{parts[1]}"
            zin.extractall(tmp_dir)

        if not app_dir_rel:
            raise RuntimeError("Could not locate Payload/*.app inside the selected IPA.")

        app_dir = tmp_dir / Path(app_dir_rel)
        if not app_dir.is_dir():
            raise RuntimeError(f"Extracted app bundle missing: {app_dir}")

        log_cb(f"[2/4] Found app bundle: {app_dir_rel}/")

        # Remove stale _CodeSignature folders if present so UDID re-signers sign cleanly
        for sig_dir in list(app_dir.rglob("_CodeSignature")):
            if sig_dir.is_dir():
                shutil.rmtree(sig_dir, ignore_errors=True)
                log_cb(f"      Removed stale signature folder: {sig_dir.relative_to(tmp_dir)}")

        # Inject pairing record under a fixed filename inside Payload/<App>.app/
        dest_pairing = app_dir / BUNDLED_PAIRING_FILENAME
        shutil.copy2(pairing_path, dest_pairing)
        log_cb(f"[3/4] Injected pairing file -> {app_dir_rel}/{BUNDLED_PAIRING_FILENAME}")

        # Inject r6x9.jpg if available
        if image_path and image_path.is_file():
            dest_img = app_dir / BUNDLED_IMAGE_FILENAME
            shutil.copy2(image_path, dest_img)
            log_cb(f"      Injected image -> {app_dir_rel}/{BUNDLED_IMAGE_FILENAME}")
        else:
            log_cb(f"[WARN] {BUNDLED_IMAGE_FILENAME} not found next to script — continuing without image.")

        # Re-pack into *_paired.ipa while preserving executable permissions on Mach-O binaries
        log_cb(f"[4/4] Repacking -> {output_path.name} ...")
        if output_path.exists():
            output_path.unlink()

        payload_root = tmp_dir / "Payload"
        with zipfile.ZipFile(output_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zout:
            for root, dirs, files in os.walk(payload_root):
                root_path = Path(root)
                rel_dir = root_path.relative_to(tmp_dir).as_posix().rstrip("/") + "/"
                dir_info = zipfile.ZipInfo(rel_dir)
                dir_info.external_attr = orig_attrs.get(rel_dir, (0o40755 << 16) | 0x10)
                zout.writestr(dir_info, b"")

                for fname in files:
                    fpath = root_path / fname
                    arcname = fpath.relative_to(tmp_dir).as_posix()
                    data = fpath.read_bytes()

                    zinfo = zipfile.ZipInfo(arcname)
                    zinfo.compress_type = zipfile.ZIP_DEFLATED
                    if arcname in orig_attrs and orig_attrs[arcname] != 0:
                        zinfo.external_attr = orig_attrs[arcname]
                    else:
                        # Regular readable file (0o644) for newly injected resources
                        zinfo.external_attr = (0o100644 << 16)
                    zout.writestr(zinfo, data)

    size_mb = output_path.stat().st_size / (1024 * 1024)
    log_cb(f"[DONE] Created {output_path} ({size_mb:.2f} MB)")
    return output_path


class R6X9InjectorApp(tk.Tk):
    def __init__(self) -> None:
        super().__init__()
        self.title("r6x9 IPA Pairing Injector")
        self.geometry("640x520")
        self.minsize(580, 480)
        self.configure(bg=BG_DARK)

        self.script_dir = Path(__file__).resolve().parent
        self.ipa_var = tk.StringVar()
        self.pairing_var = tk.StringVar()
        self.image_var = tk.StringVar()

        default_img = self.script_dir / BUNDLED_IMAGE_FILENAME
        if default_img.is_file():
            self.image_var.set(str(default_img))

        self._build_ui()
        # Prompt user immediately on startup for IPA then Pairing file (can be skipped/re-picked anytime)
        self.after(250, self._startup_guided_pick)

    def _build_ui(self) -> None:
        header = tk.Frame(self, bg=BG_DARK)
        header.pack(fill="x", padx=20, pady=(18, 10))

        tk.Label(
            header,
            text="r6x9  •  IPA Pairing Injector",
            font=("Segoe UI", 16, "bold"),
            fg=TEXT_PRIMARY,
            bg=BG_DARK,
        ).pack(anchor="w")

        tk.Label(
            header,
            text="حقن ملف الاقتران وصورة r6x9.jpg داخل ملف IPA تلقائياً  |  Inject pairing record & r6x9.jpg into IPA",
            font=("Segoe UI", 9),
            fg=TEXT_MUTED,
            bg=BG_DARK,
        ).pack(anchor="w", pady=(2, 0))

        card = tk.Frame(self, bg=SURFACE, highlightbackground="#253657", highlightthickness=1)
        card.pack(fill="x", padx=20, pady=6)

        self._add_file_row(
            card,
            label="1. ملف التطبيق (.ipa)  /  App IPA File",
            var=self.ipa_var,
            cmd=self._pick_ipa,
        )
        self._add_file_row(
            card,
            label="2. ملف الاقتران (.mobiledevicepairing / .plist)  /  Pairing File",
            var=self.pairing_var,
            cmd=self._pick_pairing,
        )
        self._add_file_row(
            card,
            label="3. صورة التطبيق (r6x9.jpg) — تُكتشف تلقائياً من نفس المجلد",
            var=self.image_var,
            cmd=self._pick_image,
        )

        btn_row = tk.Frame(self, bg=BG_DARK)
        btn_row.pack(fill="x", padx=20, pady=12)

        self.inject_btn = tk.Button(
            btn_row,
            text="حقن وتجهيز الـ IPA  •  Build Paired IPA",
            font=("Segoe UI", 11, "bold"),
            fg=TEXT_PRIMARY,
            bg=ACCENT,
            activebackground=ACCENT_BRIGHT,
            activeforeground=TEXT_PRIMARY,
            relief="flat",
            cursor="hand2",
            pady=10,
            command=self._start_inject,
        )
        self.inject_btn.pack(fill="x")

        log_frame = tk.Frame(self, bg=SURFACE, highlightbackground="#253657", highlightthickness=1)
        log_frame.pack(fill="both", expand=True, padx=20, pady=(0, 18))

        tk.Label(
            log_frame,
            text="STATUS LOG  /  سجل العمليات",
            font=("Consolas", 9, "bold"),
            fg=ACCENT_BRIGHT,
            bg=SURFACE,
        ).pack(anchor="w", padx=12, pady=(8, 4))

        self.log_text = tk.Text(
            log_frame,
            bg="#060D17",
            fg="#D6E2F5",
            insertbackground=TEXT_PRIMARY,
            font=("Consolas", 9),
            relief="flat",
            wrap="word",
            state="disabled",
            height=9,
        )
        self.log_text.pack(fill="both", expand=True, padx=10, pady=(0, 10))

        if self.image_var.get():
            self._log(f"[AUTO] Detected {BUNDLED_IMAGE_FILENAME}: {self.image_var.get()}")
        else:
            self._log(f"[NOTE] Place {BUNDLED_IMAGE_FILENAME} next to this script or pick it above.")

    def _add_file_row(self, parent: tk.Widget, label: str, var: tk.StringVar, cmd) -> None:
        wrap = tk.Frame(parent, bg=SURFACE)
        wrap.pack(fill="x", padx=14, pady=8)

        tk.Label(wrap, text=label, font=("Segoe UI", 9, "bold"), fg=TEXT_PRIMARY, bg=SURFACE).pack(anchor="w")
        row = tk.Frame(wrap, bg=SURFACE)
        row.pack(fill="x", pady=(4, 0))

        entry = tk.Entry(
            row,
            textvariable=var,
            bg=SURFACE_ELEV,
            fg=TEXT_PRIMARY,
            insertbackground=TEXT_PRIMARY,
            relief="flat",
            font=("Consolas", 9),
        )
        entry.pack(side="left", fill="x", expand=True, ipady=6, padx=(0, 8))

        tk.Button(
            row,
            text="اختيار / Browse",
            font=("Segoe UI", 9, "bold"),
            fg=TEXT_PRIMARY,
            bg="#263B5E",
            activebackground=ACCENT,
            activeforeground=TEXT_PRIMARY,
            relief="flat",
            cursor="hand2",
            padx=12,
            pady=4,
            command=cmd,
        ).pack(side="right")

    def _startup_guided_pick(self) -> None:
        if not self.ipa_var.get():
            self._pick_ipa()
        if self.ipa_var.get() and not self.pairing_var.get():
            self._pick_pairing()

    def _pick_ipa(self) -> None:
        chosen = filedialog.askopenfilename(
            title="اختر ملف r6x9 (.ipa) / Select r6x9 IPA",
            initialdir=str(self.script_dir),
            filetypes=[("iOS App Archive", "*.ipa"), ("All Files", "*.*")],
        )
        if chosen:
            self.ipa_var.set(chosen)
            self._log(f"[IPA] Selected: {chosen}")

    def _pick_pairing(self) -> None:
        chosen = filedialog.askopenfilename(
            title="اختر ملف الاقتران / Select Pairing File",
            initialdir=str(self.script_dir),
            filetypes=[
                ("iOS Pairing Files", "*.mobiledevicepairing *.plist"),
                ("All Files", "*.*"),
            ],
        )
        if chosen:
            self.pairing_var.set(chosen)
            self._log(f"[PAIR] Selected: {chosen}")

    def _pick_image(self) -> None:
        chosen = filedialog.askopenfilename(
            title="اختر صورة r6x9.jpg / Select r6x9.jpg",
            initialdir=str(self.script_dir),
            filetypes=[("JPEG Image", "*.jpg *.jpeg"), ("All Files", "*.*")],
        )
        if chosen:
            self.image_var.set(chosen)
            self._log(f"[IMG] Selected: {chosen}")

    def _log(self, text: str) -> None:
        def append() -> None:
            self.log_text.configure(state="normal")
            self.log_text.insert("end", text + "\n")
            self.log_text.see("end")
            self.log_text.configure(state="disabled")

        self.after(0, append)

    def _start_inject(self) -> None:
        ipa_str = self.ipa_var.get().strip()
        pair_str = self.pairing_var.get().strip()
        img_str = self.image_var.get().strip()

        if not ipa_str:
            messagebox.showwarning("Missing IPA", "يرجى اختيار ملف التطبيق (.ipa) أولاً.")
            return
        if not pair_str:
            messagebox.showwarning("Missing Pairing File", "يرجى اختيار ملف الاقتران (.mobiledevicepairing / .plist) أولاً.")
            return

        ipa_path = Path(ipa_str)
        pairing_path = Path(pair_str)
        image_path = Path(img_str) if img_str else (self.script_dir / BUNDLED_IMAGE_FILENAME)
        if not image_path.is_file():
            image_path = None

        output_path = ipa_path.with_name(f"{ipa_path.stem}_paired.ipa")

        self.inject_btn.configure(state="disabled", text="جارٍ الحقن والضغط... / Building...")
        self._log("------------------------------------------------------------")

        def worker() -> None:
            try:
                out = inject_into_ipa(ipa_path, pairing_path, image_path, output_path, self._log)

                def on_success() -> None:
                    self.inject_btn.configure(state="normal", text="حقن وتجهيز الـ IPA  •  Build Paired IPA")
                    messagebox.showinfo(
                        "تم بنجاح / Success",
                        f"تم تجهيز ملف الـ IPA بنجاح وجاهز للتوقيع والتثبيت:\n\n{out}",
                    )

                self.after(0, on_success)
            except Exception as exc:
                self._log(f"[ERROR] {exc}")

                def on_error() -> None:
                    self.inject_btn.configure(state="normal", text="حقن وتجهيز الـ IPA  •  Build Paired IPA")
                    messagebox.showerror("خطأ / Error", str(exc))

                self.after(0, on_error)

        threading.Thread(target=worker, daemon=True).start()


if __name__ == "__main__":
    app = R6X9InjectorApp()
    app.mainloop()
