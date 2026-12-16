#!/usr/bin/env python3
"""
R6X9 - Windows GPS Bridge Server
================================
Advertises `_r6x9._tcp.local.` (`R6X9-Bridge`) on port 8765 via Zeroconf (Bonjour/mDNS),
runs `pymobiledevice3 remote tunneld` in a background thread, optionally wraps TCP
connections with TLS (`ssl.SSLContext`) using `ssl_certs/R6X9_Server.crt` and
`ssl_certs/R6X9_Server.key`, and executes location spoofing commands from the R6X9 iOS app.

Protocol (newline-delimited UTF-8 over TCP/TLS port 8765):
    SET|<lat>|<lon>\n   -> pymobiledevice3 developer dvt simulate-location set -- <lat> <lon>
    CLEAR|0|0\n         -> pymobiledevice3 developer dvt simulate-location clear

Dependencies:
    pip install zeroconf pymobiledevice3

R6X9 Bridge Engine
"""

from __future__ import annotations

import argparse
import ctypes
import logging
import os
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Optional, Tuple

try:
    from zeroconf import IPVersion, ServiceInfo, Zeroconf
except ImportError as exc:
    print(
        "[R6X9 ERROR] Missing dependency 'zeroconf'. Install with:\n"
        "    pip install zeroconf pymobiledevice3",
        file=sys.stderr,
    )
    raise SystemExit(1) from exc

BASE_DIR = Path(__file__).resolve().parent
CERTS_DIR = BASE_DIR / "ssl_certs"
DEFAULT_CERT = CERTS_DIR / "R6X9_Server.crt"
DEFAULT_KEY = CERTS_DIR / "R6X9_Server.key"

HOST = "0.0.0.0"
PORT = 8765
SERVICE_TYPE = "_r6x9._tcp.local."
SERVICE_NAME = f"R6X9-Bridge.{SERVICE_TYPE}"

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [R6X9-BRIDGE] [%(levelname)s] %(message)s",
    datefmt="%H:%M:%S",
)
logger = logging.getLogger("r6x9.bridge")


def is_windows_admin() -> bool:
    if os.name != "nt":
        return os.geteuid() == 0 if hasattr(os, "geteuid") else True
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return False


def get_local_ip() -> str:
    """Detect the primary LAN IPv4 address used for local network routing."""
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


def build_tls_context(cert_path: Path, key_path: Path) -> ssl.SSLContext:
    if not cert_path.is_file() or not key_path.is_file():
        raise FileNotFoundError(
            f"TLS cert/key not found ({cert_path}, {key_path}). Run generate_ssl.py first."
        )
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(certfile=str(cert_path), keyfile=str(key_path))
    return ctx


class CommandExecutor:
    """
    Single-worker latest-command-wins executor for pymobiledevice3 DVT calls.
    Prevents command backlog during rapid Route/Joystick updates while
    guaranteeing CLEAR commands are never dropped.
    """

    def __init__(self, pmd3_base: list[str], stop_event: threading.Event) -> None:
        self._pmd3_base = pmd3_base
        self._stop_event = stop_event
        self._lock = threading.Lock()
        self._condition = threading.Condition(self._lock)
        self._pending: Optional[Tuple[str, Optional[float], Optional[float]]] = None
        self._worker = threading.Thread(
            target=self._run_loop, name="dvt-executor", daemon=True
        )
        self._worker.start()

    def enqueue_set(self, lat: float, lon: float) -> None:
        with self._condition:
            self._pending = ("SET", lat, lon)
            self._condition.notify()

    def enqueue_clear(self) -> None:
        with self._condition:
            self._pending = ("CLEAR", None, None)
            self._condition.notify()

    def wake(self) -> None:
        with self._condition:
            self._condition.notify_all()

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

            action, lat, lon = task
            if action == "SET" and lat is not None and lon is not None:
                self._execute_set(lat, lon)
            elif action == "CLEAR":
                self._execute_clear()

    def _execute_set(self, lat: float, lon: float) -> None:
        lat_str = f"{lat:.6f}"
        lon_str = f"{lon:.6f}"
        cmd = [
            *self._pmd3_base,
            "developer",
            "dvt",
            "simulate-location",
            "set",
            "--",
            lat_str,
            lon_str,
        ]
        logger.info("SET location -> %s, %s", lat_str, lon_str)
        self._run_subprocess(cmd)

    def _execute_clear(self) -> None:
        cmd = [
            *self._pmd3_base,
            "developer",
            "dvt",
            "simulate-location",
            "clear",
        ]
        logger.info("CLEAR simulated location")
        self._run_subprocess(cmd)

    def _run_subprocess(self, cmd: list[str]) -> None:
        try:
            result = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=15,
                check=False,
            )
            if result.returncode != 0:
                err_output = (result.stderr or result.stdout or "").strip()
                logger.warning(
                    "pymobiledevice3 exited with code %d: %s",
                    result.returncode,
                    err_output or "unknown error",
                )
        except subprocess.TimeoutExpired:
            logger.error("pymobiledevice3 command timed out: %s", " ".join(cmd))
        except FileNotFoundError:
            logger.error(
                "pymobiledevice3 not found. Install with: pip install pymobiledevice3"
            )
        except Exception as exc:
            logger.error("Failed executing pymobiledevice3: %s", exc)


class TunneldRunner:
    """Runs `pymobiledevice3 remote tunneld` in a managed background thread."""

    def __init__(self, pmd3_base: list[str], stop_event: threading.Event) -> None:
        self._pmd3_base = pmd3_base
        self._stop_event = stop_event
        self._process: Optional[subprocess.Popen[str]] = None
        self._lock = threading.Lock()
        self._thread = threading.Thread(
            target=self._run, name="tunneld-thread", daemon=True
        )

    def start(self) -> None:
        self._thread.start()

    def _run(self) -> None:
        cmd = [*self._pmd3_base, "remote", "tunneld"]
        logger.info("Starting background tunneld: %s", " ".join(cmd))

        while not self._stop_event.is_set():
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
                        if cleaned:
                            logger.info("[tunneld] %s", cleaned)

                ret = proc.wait()
                if not self._stop_event.is_set():
                    logger.warning(
                        "tunneld stopped unexpectedly (code %s). Restarting in 3s...",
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


class R6X9BridgeServer:
    """Main TCP/TLS + Zeroconf bridge server for R6X9."""

    def __init__(
        self,
        use_tls: bool = False,
        cert_path: Path = DEFAULT_CERT,
        key_path: Path = DEFAULT_KEY,
        port: int = PORT,
    ) -> None:
        self.stop_event = threading.Event()
        self.use_tls = use_tls
        self.port = port
        self.tls_context: Optional[ssl.SSLContext] = (
            build_tls_context(cert_path, key_path) if use_tls else None
        )
        self.pmd3_base = get_pmd3_command()
        self.executor = CommandExecutor(self.pmd3_base, self.stop_event)
        self.tunneld = TunneldRunner(self.pmd3_base, self.stop_event)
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
            port=self.port,
            properties={
                "app": "R6X9",
                "version": "1.0",
                "tls": "1" if self.use_tls else "0",
                "ip": local_ip,
            },
            server=server_fqdn,
        )
        self.zeroconf = Zeroconf(ip_version=IPVersion.V4Only)
        self.zeroconf.register_service(self.service_info)
        logger.info(
            "Bonjour service advertised: %s -> %s:%d (TLS=%s)",
            SERVICE_NAME,
            local_ip,
            self.port,
            "ON" if self.use_tls else "OFF",
        )

    def handle_client(self, raw_conn: socket.socket, addr: Tuple[str, int]) -> None:
        client_label = f"{addr[0]}:{addr[1]}"
        conn: socket.socket = raw_conn
        if self.tls_context is not None:
            try:
                conn = self.tls_context.wrap_socket(raw_conn, server_side=True)
            except ssl.SSLError as exc:
                logger.warning("TLS handshake failed from %s: %s", client_label, exc)
                try:
                    raw_conn.close()
                except OSError:
                    pass
                return

        logger.info("R6X9 iOS client connected: %s", client_label)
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
            logger.info("R6X9 iOS client disconnected: %s", client_label)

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

            self.executor.enqueue_set(lat, lon)
            return "OK|SET"

        if action == "CLEAR":
            self.executor.enqueue_clear()
            return "OK|CLEAR"

        logger.warning("Unknown command received: %s", line)
        return "ERR|UNKNOWN_COMMAND"

    def start(self) -> None:
        logger.info("==========================================")
        logger.info("  R6X9 GPS Bridge | Powered by R6X9")
        logger.info("==========================================")

        if not is_windows_admin():
            logger.warning(
                "Not running as Administrator. On Windows with iOS 17+, "
                "'pymobiledevice3 remote tunneld' requires an elevated Administrator terminal."
            )

        local_ip = get_local_ip()
        self.tunneld.start()
        self.register_bonjour(local_ip)

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((HOST, self.port))
        srv.listen(10)
        srv.settimeout(1.0)
        self.server_socket = srv

        proto = "TLS" if self.use_tls else "TCP"
        logger.info(
            "R6X9 %s bridge listening on %s:%d (LAN IP: %s)",
            proto,
            HOST,
            self.port,
            local_ip,
        )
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
        logger.info("Shutting down R6X9 bridge...")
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
        logger.info("R6X9 bridge stopped cleanly.")


def main() -> None:
    parser = argparse.ArgumentParser(description="R6X9 Windows GPS Bridge Server")
    parser.add_argument("--port", type=int, default=PORT, help="Listen port (default: 8765)")
    parser.add_argument(
        "--tls",
        action="store_true",
        help="Wrap TCP connections with TLS using ssl_certs/R6X9_Server.crt & .key",
    )
    parser.add_argument("--cert", type=Path, default=DEFAULT_CERT, help="Server TLS certificate path")
    parser.add_argument("--key", type=Path, default=DEFAULT_KEY, help="Server TLS private key path")
    args = parser.parse_args()

    bridge = R6X9BridgeServer(
        use_tls=args.tls,
        cert_path=args.cert,
        key_path=args.key,
        port=args.port,
    )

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
