#!/usr/bin/env python3
r"""
SOGPS / R6X9 - Windows Wi-Fi GPS Bridge Server (V2.0 PRO - Auto-Persist & Anti-Drop)
======================================================================================
Upgrades in V2.0 PRO:
- Forces `--protocol tcp --no-mobdev2` in tunneld to stop the Wi-Fi tunnel tug-of-war
  (with automatic fallback if the installed pymobiledevice3 CLI lacks a flag).
- Disk persistence (`last_location.json`): remembers the last active SET coordinates
  even across bridge restarts until an explicit CLEAR command is received.
- Smart Debounce & Cooldown: prevents flooding tunneld during rapid Wi-Fi reconnects.
- Active Tunnel Health Checker: polls `http://127.0.0.1:49151` to verify tunnel state.
- Supports `SET|lat|lon[|udid]`, `CLEAR[|||udid]`, and `STATUS` TCP commands.
- HTTP `POST /register_device` endpoint on port 8765 for remote pairing upload.
"""

from __future__ import annotations

import base64
import ctypes
import json
import logging
import os
import plistlib
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path
from typing import Dict, Optional, Tuple

try:
    from zeroconf import IPVersion, ServiceInfo, Zeroconf
except ImportError as exc:
    print(
        "[ERROR] Missing dependency 'zeroconf'. Install with:\n"
        "    pip install zeroconf pymobiledevice3",
        file=sys.stderr,
    )
    raise SystemExit(1) from exc

HOST = "0.0.0.0"
PORT = 8765
TUNNELD_PORT = 49151
SERVICE_TYPE = "_sogps._tcp.local."
SERVICE_NAME = f"SOGPS-Bridge.{SERVICE_TYPE}"

BASE_DIR = Path(__file__).resolve().parent
PAIRINGS_DIR = BASE_DIR / "pairings"
PAIRINGS_DIR.mkdir(parents=True, exist_ok=True)
CLIENTS_INDEX = PAIRINGS_DIR / "clients.json"
STATE_FILE = BASE_DIR / "last_location.json"

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [SOGPS-PRO] [%(levelname)s] %(message)s",
    datefmt="%H:%M:%S",
)
logger = logging.getLogger("sogps.bridge.pro")


def is_windows_admin() -> bool:
    if os.name != "nt":
        return os.geteuid() == 0 if hasattr(os, "geteuid") else True
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return False


def get_local_ip() -> str:
    """Detect the primary LAN IPv4 address used for local Wi-Fi routing."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        if ip and not ip.startswith("127."):
            return ip
    except OSError:
        pass
    finally:
        sock.close()

    try:
        ip = socket.gethostbyname(socket.gethostname())
        if ip:
            return ip
    except OSError:
        pass

    return "127.0.0.1"


def get_pmd3_command() -> list[str]:
    """Resolve the pymobiledevice3 CLI invocation."""
    executable = shutil.which("pymobiledevice3")
    if executable:
        return [executable]
    return [sys.executable, "-m", "pymobiledevice3"]


def get_lockdown_dirs() -> list[Path]:
    """Return local Lockdown/pairing directories used on Windows/macOS/Linux."""
    dirs: list[Path] = []
    if os.name == "nt":
        program_data = os.environ.get("ProgramData", r"C:\ProgramData")
        dirs.append(Path(program_data) / "Apple" / "Lockdown")
    dirs.append(Path.home() / ".pymobiledevice3")
    return dirs


def save_state(lat: Optional[float], lon: Optional[float], udid: Optional[str]) -> None:
    """Persist active simulated coordinates to disk."""
    try:
        if lat is None or lon is None:
            if STATE_FILE.exists():
                STATE_FILE.unlink()
            return
        payload = {
            "lat": round(lat, 6),
            "lon": round(lon, 6),
            "udid": udid or "",
            "updated_at": int(time.time()),
        }
        STATE_FILE.write_text(json.dumps(payload, indent=2), encoding="utf-8")
    except Exception as exc:
        logger.debug("Could not save state file: %s", exc)


def load_state() -> Optional[Tuple[float, float, Optional[str]]]:
    """Load persisted coordinates if available."""
    if not STATE_FILE.is_file():
        return None
    try:
        data = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        lat = float(data["lat"])
        lon = float(data["lon"])
        udid = str(data.get("udid", "")).strip() or None
        if -90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0:
            return (lat, lon, udid)
    except Exception as exc:
        logger.debug("Could not read state file: %s", exc)
    return None


def cleanup_stale_processes() -> None:
    """On Windows, kill any leftover pymobiledevice3.exe processes before starting."""
    if os.name != "nt":
        return
    try:
        subprocess.run(
            ["taskkill", "/F", "/IM", "pymobiledevice3.exe"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    except Exception:
        pass


class PairingRegistry:
    """Scans `pairings/*.plist`, reads `clients.json`, and syncs records locally."""

    def __init__(self, pairings_dir: Path, clients_index: Path) -> None:
        self.pairings_dir = pairings_dir
        self.clients_index = clients_index
        self._lock = threading.Lock()
        self._pairings: Dict[str, Path] = {}
        self._clients: Dict[str, dict] = {}
        self._last_synced_mtime: Dict[str, float] = {}

    def refresh(self, log_changes: bool = False) -> Dict[str, Path]:
        self.pairings_dir.mkdir(parents=True, exist_ok=True)
        found: Dict[str, Path] = {}
        for plist_path in sorted(self.pairings_dir.glob("*.plist")):
            udid = plist_path.stem.strip()
            if not udid:
                continue
            found[udid] = plist_path

        clients: Dict[str, dict] = {}
        if self.clients_index.is_file():
            try:
                loaded = json.loads(self.clients_index.read_text(encoding="utf-8"))
                if isinstance(loaded, dict):
                    clients = loaded
            except Exception as exc:
                logger.warning("Failed reading %s: %s", self.clients_index.name, exc)

        target_dirs = get_lockdown_dirs()
        for udid, src_path in found.items():
            try:
                mtime = src_path.stat().st_mtime
            except OSError:
                continue

            with self._lock:
                prev_mtime = self._last_synced_mtime.get(udid)

            if prev_mtime is None or mtime > prev_mtime:
                self._sync_to_lockdown(udid, src_path, target_dirs)
                with self._lock:
                    self._last_synced_mtime[udid] = mtime
                if log_changes:
                    client_label = self._format_client_label(udid, clients)
                    logger.info("Loaded pairing file: %s (%s)", src_path.name, client_label)

        with self._lock:
            self._pairings = found
            self._clients = clients
            return dict(self._pairings)

    def _sync_to_lockdown(self, udid: str, src_path: Path, target_dirs: list[Path]) -> None:
        try:
            raw = src_path.read_bytes()
            plistlib.loads(raw)
        except Exception as exc:
            logger.warning("Invalid pairing plist %s: %s", src_path.name, exc)
            return

        for dest_dir in target_dirs:
            try:
                dest_dir.mkdir(parents=True, exist_ok=True)
                dest_file = dest_dir / f"{udid}.plist"
                if not dest_file.exists() or dest_file.read_bytes() != raw:
                    dest_file.write_bytes(raw)
                    logger.info("Synced pairing record -> %s", dest_file)
            except Exception as exc:
                logger.debug("Could not sync pairing to %s: %s", dest_dir, exc)

    def _format_client_label(self, udid: str, clients: Dict[str, dict]) -> str:
        info = clients.get(udid, {})
        cid = str(info.get("client_id", "")).strip()
        dname = str(info.get("device_name", "")).strip()
        parts = [p for p in (cid, dname) if p]
        return " | ".join(parts) if parts else "unknown client"

    def resolve_target(self, requested_udid: Optional[str]) -> Tuple[Optional[str], Optional[Path], str]:
        pairings = self.refresh(log_changes=True)
        with self._lock:
            clients = dict(self._clients)

        if requested_udid:
            clean = requested_udid.strip()
            plist_path = pairings.get(clean)
            label = self._format_client_label(clean, clients)
            return clean, plist_path, label

        if pairings:
            first_udid, first_path = next(iter(pairings.items()))
            label = self._format_client_label(first_udid, clients)
            return first_udid, first_path, label

        return None, None, "no pairing file"


class CommandExecutor:
    """
    Anti-Drop DVT Location Executor.
    - Persists desired location in memory and disk (`last_location.json`).
    - Debounces tunnel reconnects so it never floods `tunneld`.
    - Automatically re-applies the location whenever the active process exits
      or a tunnel is recreated.
    """

    def __init__(
        self,
        pmd3_base: list[str],
        registry: PairingRegistry,
        stop_event: threading.Event,
    ) -> None:
        self._pmd3_base = pmd3_base
        self._registry = registry
        self._stop_event = stop_event
        self._lock = threading.Lock()
        self._condition = threading.Condition(self._lock)
        self._pending: Optional[Tuple[str, Optional[float], Optional[float], Optional[str]]] = None
        self._desired_location: Optional[Tuple[float, float, Optional[str]]] = None
        self._active_proc: Optional[subprocess.Popen[str]] = None
        self._last_reapply_ts: float = 0.0

        saved = load_state()
        if saved is not None:
            self._desired_location = saved
            logger.info(
                "Restored last saved location from disk: %.6f, %.6f",
                saved[0],
                saved[1],
            )

        self._worker = threading.Thread(
            target=self._run_loop, name="dvt-executor", daemon=True
        )
        self._watchdog = threading.Thread(
            target=self._watchdog_loop, name="dvt-watchdog", daemon=True
        )
        self._worker.start()
        self._watchdog.start()

    def get_status(self) -> str:
        with self._lock:
            if self._desired_location is None:
                return "OK|IDLE"
            lat, lon, udid = self._desired_location
            return f"OK|ACTIVE|{lat:.6f}|{lon:.6f}|{udid or ''}"

    def enqueue_set(self, lat: float, lon: float, udid: Optional[str] = None) -> None:
        save_state(lat, lon, udid)
        with self._condition:
            self._desired_location = (lat, lon, udid)
            self._pending = ("SET", lat, lon, udid)
            self._last_reapply_ts = time.monotonic()
            self._condition.notify()

    def enqueue_clear(self, udid: Optional[str] = None) -> None:
        save_state(None, None, None)
        with self._condition:
            self._desired_location = None
            self._pending = ("CLEAR", None, None, udid)
            self._condition.notify()

    def trigger_reapply(self, reason: str = "tunnel reconnected", force: bool = False) -> None:
        """Debounced re-application when tunneld recovers or recreates a tunnel."""
        now = time.monotonic()
        with self._condition:
            if self._desired_location is None:
                return
            if not force and (now - self._last_reapply_ts) < 2.5:
                return
            lat, lon, udid = self._desired_location
            self._last_reapply_ts = now
            logger.info("Auto-reapplying (%s) -> %.6f, %.6f", reason, lat, lon)
            self._pending = ("SET", lat, lon, udid)
            self._condition.notify()

    def wake(self) -> None:
        self._stop_active_proc()
        with self._condition:
            self._condition.notify_all()

    def _stop_active_proc(self) -> None:
        proc = self._active_proc
        self._active_proc = None
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=2)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass

    def _is_tunneld_alive(self) -> bool:
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{TUNNELD_PORT}/", timeout=1.5) as resp:
                return resp.status == 200
        except Exception:
            return False

    def _watchdog_loop(self) -> None:
        """Monitors active simulate-location process and restarts if it drops."""
        while not self._stop_event.is_set():
            time.sleep(3.0)
            with self._condition:
                desired = self._desired_location
                proc = self._active_proc
                pending = self._pending

            if desired is None or pending is not None:
                continue

            if proc is None or proc.poll() is not None:
                if self._is_tunneld_alive():
                    self.trigger_reapply(reason="watchdog restart", force=False)

    def _run_loop(self) -> None:
        while not self._stop_event.is_set():
            with self._condition:
                while self._pending is None and not self._stop_event.is_set():
                    self._condition.wait(timeout=0.5)
                if self._stop_event.is_set():
                    break
                task = self._pending
                self._pending = None

            if task is None:
                continue

            action, lat, lon, req_udid = task
            target_udid, _plist_path, client_label = self._registry.resolve_target(req_udid)

            if action == "SET" and lat is not None and lon is not None:
                self._execute_set(lat, lon, target_udid, client_label)
            elif action == "CLEAR":
                self._execute_clear(target_udid, client_label)

    def _execute_set(
        self,
        lat: float,
        lon: float,
        udid: Optional[str],
        client_label: str,
    ) -> None:
        self._stop_active_proc()

        lat_str = f"{lat:.6f}"
        lon_str = f"{lon:.6f}"
        cmd = [
            *self._pmd3_base,
            "developer",
            "dvt",
            "simulate-location",
            "set",
        ]
        if udid:
            cmd.extend(["--tunnel", udid])
        cmd.extend(["--", lat_str, lon_str])

        target_info = f" | udid={udid} ({client_label})" if udid else ""
        logger.info("LOCKED location -> %s, %s%s", lat_str, lon_str, target_info)

        try:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            self._active_proc = proc

            time.sleep(0.9)
            if proc.poll() is not None and proc.returncode != 0:
                stderr = (proc.stderr.read() if proc.stderr else "").strip()
                stdout = (proc.stdout.read() if proc.stdout else "").strip()
                logger.warning(
                    "simulate-location exited (%d): %s",
                    proc.returncode,
                    stderr or stdout or "unknown error",
                )
                self._active_proc = None
        except FileNotFoundError:
            logger.error(
                "pymobiledevice3 not found. Install with: pip install pymobiledevice3"
            )
        except Exception as exc:
            logger.error("Failed executing pymobiledevice3 set: %s", exc)

    def _execute_clear(self, udid: Optional[str], client_label: str) -> None:
        self._stop_active_proc()

        cmd = [
            *self._pmd3_base,
            "developer",
            "dvt",
            "simulate-location",
            "clear",
        ]
        if udid:
            cmd.extend(["--tunnel", udid])

        target_info = f" | udid={udid} ({client_label})" if udid else ""
        logger.info("CLEAR simulated location%s", target_info)

        try:
            result = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            if result.returncode != 0:
                err_output = (result.stderr or result.stdout or "").strip()
                logger.warning(
                    "clear exited (%d): %s",
                    result.returncode,
                    err_output or "unknown error",
                )
        except subprocess.TimeoutExpired:
            logger.warning("pymobiledevice3 clear timed out")
        except Exception as exc:
            logger.error("Failed executing pymobiledevice3 clear: %s", exc)


class TunneldRunner:
    """Runs `pymobiledevice3 remote tunneld` in Wi-Fi stable mode with auto-fallback."""

    def __init__(
        self,
        pmd3_base: list[str],
        stop_event: threading.Event,
        on_tunnel_created=None,
    ) -> None:
        self._pmd3_base = pmd3_base
        self._stop_event = stop_event
        self._on_tunnel_created = on_tunnel_created
        self._process: Optional[subprocess.Popen[str]] = None
        self._lock = threading.Lock()
        self._use_stable_flags = True
        self._thread = threading.Thread(
            target=self._run, name="tunneld-thread", daemon=True
        )

    def start(self) -> None:
        self._thread.start()

    def _build_cmd(self) -> list[str]:
        if self._use_stable_flags:
            return [
                *self._pmd3_base,
                "remote",
                "tunneld",
                "--protocol",
                "tcp",
                "--no-mobdev2",
            ]
        return [*self._pmd3_base, "remote", "tunneld"]

    def _run(self) -> None:
        while not self._stop_event.is_set():
            cmd = self._build_cmd()
            logger.info("Starting tunneld: %s", " ".join(cmd))
            start_time = time.monotonic()
            unsupported_flag = False

            try:
                proc = subprocess.Popen(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    bufsize=1,
                )
                with self._lock:
                    self._process = proc

                if proc.stdout is not None:
                    for line in proc.stdout:
                        if self._stop_event.is_set():
                            break
                        cleaned = line.strip()
                        if not cleaned:
                            continue
                        if "No such option" in cleaned or "unrecognized arguments" in cleaned:
                            unsupported_flag = True
                        logger.info("[tunneld] %s", cleaned)
                        if (
                            "Created tunnel" in cleaned
                            and self._on_tunnel_created is not None
                        ):
                            threading.Timer(
                                1.5,
                                self._on_tunnel_created,
                                kwargs={"reason": "tunnel created", "force": True},
                            ).start()

                ret = proc.wait()
                if not self._stop_event.is_set():
                    if unsupported_flag and self._use_stable_flags and (time.monotonic() - start_time) < 5.0:
                        logger.warning(
                            "Stable flags not supported by this pymobiledevice3 version; falling back to default tunneld."
                        )
                        self._use_stable_flags = False
                        continue
                    logger.warning(
                        "tunneld stopped (code %s). Restarting in 3s...",
                        ret,
                    )
                    time.sleep(3.0)
            except FileNotFoundError:
                logger.error(
                    "pymobiledevice3 is not installed. Run: pip install pymobiledevice3"
                )
                return
            except Exception as exc:
                if not self._stop_event.is_set():
                    logger.error("tunneld error: %s. Retrying in 3s...", exc)
                    time.sleep(3.0)

    def stop(self) -> None:
        with self._lock:
            proc = self._process
        if proc is not None and proc.poll() is None:
            logger.info("Stopping tunneld process...")
            try:
                proc.terminate()
                proc.wait(timeout=5)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass


class SOGPSBridgeServer:
    """Main TCP + Zeroconf bridge server."""

    def __init__(self) -> None:
        self.stop_event = threading.Event()
        self.pmd3_base = get_pmd3_command()
        self.registry = PairingRegistry(PAIRINGS_DIR, CLIENTS_INDEX)
        self.executor = CommandExecutor(self.pmd3_base, self.registry, self.stop_event)
        self.tunneld = TunneldRunner(
            self.pmd3_base,
            self.stop_event,
            on_tunnel_created=self.executor.trigger_reapply,
        )
        self.zeroconf: Optional[Zeroconf] = None
        self.service_info: Optional[ServiceInfo] = None
        self.server_socket: Optional[socket.socket] = None

    def register_bonjour(self, local_ip: str) -> None:
        hostname = socket.gethostname().split(".")[0]
        server_fqdn = f"{hostname}.local."
        self.service_info = ServiceInfo(
            type_=SERVICE_TYPE,
            name=SERVICE_NAME,
            addresses=[socket.inet_aton(local_ip)],
            port=PORT,
            properties={
                "app": "SOGPS",
                "version": "2.0-PRO",
                "ip": local_ip,
            },
            server=server_fqdn,
        )
        self.zeroconf = Zeroconf(ip_version=IPVersion.V4Only)
        self.zeroconf.register_service(self.service_info)
        logger.info(
            "Bonjour service advertised: %s -> %s:%d",
            SERVICE_NAME,
            local_ip,
            PORT,
        )

    def handle_http_register(self, conn: socket.socket, initial_data: bytes) -> None:
        data = initial_data
        while b"\r\n\r\n" not in data:
            chunk = conn.recv(4096)
            if not chunk:
                break
            data += chunk

        header_bytes, _, body = data.partition(b"\r\n\r\n")
        content_length = 0
        for line in header_bytes.decode("utf-8", errors="ignore").splitlines()[1:]:
            if line.lower().startswith("content-length:"):
                content_length = int(line.split(":", 1)[1].strip())
                break

        while len(body) < content_length:
            chunk = conn.recv(4096)
            if not chunk:
                break
            body += chunk

        def send_json(code: int, payload: dict) -> None:
            raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            status = "200 OK" if code == 200 else "400 Bad Request"
            resp = (
                f"HTTP/1.1 {status}\r\n"
                f"Content-Type: application/json; charset=utf-8\r\n"
                f"Content-Length: {len(raw)}\r\n"
                f"Connection: close\r\n\r\n"
            ).encode("ascii") + raw
            conn.sendall(resp)

        try:
            req = json.loads(body.decode("utf-8"))
            udid = str(req["udid"]).strip()
            client_id = str(req.get("client_id", "")).strip()
            raw_plist = base64.b64decode(req["pairing_plist_b64"])
            plistlib.loads(raw_plist)

            safe_udid = "".join(c for c in udid if c.isalnum() or c in ("-", "_"))
            out_file = PAIRINGS_DIR / f"{safe_udid}.plist"
            out_file.write_bytes(raw_plist)

            index = (
                json.loads(CLIENTS_INDEX.read_text("utf-8"))
                if CLIENTS_INDEX.is_file()
                else {}
            )
            index[safe_udid] = {
                "udid": safe_udid,
                "client_id": client_id,
                "device_name": req.get("device_name", ""),
                "ios_version": req.get("ios_version", ""),
                "hostname": req.get("hostname", ""),
                "plist_path": str(out_file),
                "updated_at": int(time.time()),
            }
            CLIENTS_INDEX.write_text(
                json.dumps(index, indent=2, ensure_ascii=False), encoding="utf-8"
            )
            self.registry.refresh(log_changes=True)
            logger.info(
                "Registered device %s (client=%s) -> %s",
                safe_udid,
                client_id or "-",
                out_file,
            )
            send_json(
                200,
                {
                    "ok": True,
                    "udid": safe_udid,
                    "message": "تم حفظ ملف الربط بنجاح",
                },
            )
        except Exception as exc:
            logger.warning("Failed /register_device upload: %s", exc)
            send_json(400, {"ok": False, "message": str(exc)})

    def handle_client(self, conn: socket.socket, addr: Tuple[str, int]) -> None:
        client_label = f"{addr[0]}:{addr[1]}"
        logger.info("iOS client connected: %s", client_label)
        buffer = ""
        try:
            conn.settimeout(1.0)
            while not self.stop_event.is_set():
                try:
                    chunk = conn.recv(1024)
                except socket.timeout:
                    continue
                if not chunk:
                    break

                if not buffer and chunk.startswith(b"POST /register_device"):
                    self.handle_http_register(conn, chunk)
                    return

                buffer += chunk.decode("utf-8", errors="ignore")
                while "\n" in buffer:
                    raw_line, buffer = buffer.split("\n", 1)
                    line = raw_line.strip()
                    if line:
                        response = self.process_command(line)
                        try:
                            conn.sendall(f"{response}\n".encode("utf-8"))
                        except OSError:
                            return
        except OSError as exc:
            logger.debug("Connection error from %s: %s", client_label, exc)
        finally:
            try:
                conn.close()
            except OSError:
                pass
            logger.info(
                "iOS client disconnected: %s (saved location stays LOCKED on PC)",
                client_label,
            )

    def process_command(self, line: str) -> str:
        parts = line.split("|")
        action = parts[0].strip().upper()

        if action == "SET" and len(parts) >= 3:
            try:
                lat = float(parts[1].strip())
                lon = float(parts[2].strip())
            except ValueError:
                logger.warning("Invalid SET coordinates received: %s", line)
                return "ERR|INVALID_COORDINATES"

            if not (-90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
                logger.warning("Out-of-range SET coordinates: %s, %s", lat, lon)
                return "ERR|OUT_OF_RANGE"

            udid = parts[3].strip() if len(parts) >= 4 and parts[3].strip() else None
            self.executor.enqueue_set(lat, lon, udid=udid)
            return "OK|SET"

        if action == "CLEAR":
            udid = parts[3].strip() if len(parts) >= 4 and parts[3].strip() else None
            self.executor.enqueue_clear(udid=udid)
            return "OK|CLEAR"

        if action == "STATUS":
            return self.executor.get_status()

        logger.warning("Unknown command received: %s", line)
        return "ERR|UNKNOWN_COMMAND"

    def start(self) -> None:
        if not is_windows_admin():
            logger.warning(
                "Not running as Administrator. On Windows with iOS 17+, "
                "'pymobiledevice3 remote tunneld' requires an elevated Administrator terminal."
            )

        cleanup_stale_processes()
        found_pairings = self.registry.refresh(log_changes=True)
        logger.info(
            "Pairings directory: %s (%d file(s) loaded)",
            PAIRINGS_DIR,
            len(found_pairings),
        )

        local_ip = get_local_ip()
        self.tunneld.start()
        self.register_bonjour(local_ip)

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((HOST, PORT))
        srv.listen(10)
        srv.settimeout(1.0)
        self.server_socket = srv

        logger.info("=================================================")
        logger.info("  SOGPS / R6X9 Wi-Fi Bridge V2.0 PRO (0.0.0.0:%d)", PORT)
        logger.info("  Enter this Server IP in the iOS app: %s", local_ip)
        logger.info("  Mode: TCP Stable + Disk Persist + Auto-Reapply")
        logger.info("=================================================")
        logger.info("Press Ctrl+C to stop.")

        try:
            while not self.stop_event.is_set():
                try:
                    conn, addr = srv.accept()
                except socket.timeout:
                    continue
                except OSError:
                    if self.stop_event.is_set():
                        break
                    raise

                client_thread = threading.Thread(
                    target=self.handle_client,
                    args=(conn, addr),
                    name=f"client-{addr[0]}",
                    daemon=True,
                )
                client_thread.start()
        finally:
            self.shutdown()

    def shutdown(self) -> None:
        if self.stop_event.is_set():
            return
        logger.info("Shutting down bridge...")
        self.stop_event.set()
        self.executor.wake()

        if self.server_socket is not None:
            try:
                self.server_socket.close()
            except OSError:
                pass
            self.server_socket = None

        if self.zeroconf is not None and self.service_info is not None:
            try:
                self.zeroconf.unregister_service(self.service_info)
                self.zeroconf.close()
            except Exception:
                pass
            self.zeroconf = None

        self.tunneld.stop()
        logger.info("Bridge stopped cleanly.")


def main() -> None:
    bridge = SOGPSBridgeServer()

    def _handle_signal(signum: int, _frame: object) -> None:
        logger.info("Received signal %d, exiting...", signum)
        bridge.shutdown()

    signal.signal(signal.SIGINT, _handle_signal)
    if hasattr(signal, "SIGTERM"):
        signal.signal(signal.SIGTERM, _handle_signal)

    try:
        bridge.start()
    except KeyboardInterrupt:
        bridge.shutdown()


if __name__ == "__main__":
    main()