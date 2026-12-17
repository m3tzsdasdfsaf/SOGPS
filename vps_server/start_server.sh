#!/usr/bin/env bash
# ============================================================
# SOGPS / R6X9 — Linux VPS Auto-Start Script
# Run as root (required for pymobiledevice3 remote tunneld):
#   chmod +x start_server.sh
#   sudo ./start_server.sh
# ============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [ ! -d ".venv" ]; then
  python3 -m venv .venv
fi

source .venv/bin/activate
pip install --quiet --upgrade pip
pip install --quiet -r requirements.txt

mkdir -p pairings
exec python3 server.py --host 0.0.0.0 --port 5050
