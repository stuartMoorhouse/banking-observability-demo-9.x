#!/usr/bin/env bash
# Starts the local control panel runner at http://localhost:8091 (fault and load controls, live status, demo steps).
# Usage: control-panel-local.sh [--port N]   (Ctrl-C to stop)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec python3 -I scripts/control_panel_local.py "$@"
