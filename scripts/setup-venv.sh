#!/usr/bin/env bash
# Creates scripts/.venv, installs pinned requirements and pip-audit, runs pip-audit and fails on vulnerabilities.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ ! -x "$DIR/.venv/bin/python" ]; then
  echo "[setup-venv] creating $DIR/.venv"
  python3 -m venv "$DIR/.venv"
fi
"$DIR/.venv/bin/pip" install --quiet --upgrade pip
"$DIR/.venv/bin/pip" install --quiet -r "$DIR/requirements.txt"
echo "[setup-venv] running pip-audit"
"$DIR/.venv/bin/pip-audit" -r "$DIR/requirements.txt" || {
  echo "[setup-venv] pip-audit reported vulnerabilities; bump the pinned versions in requirements.txt and re-run" >&2
  exit 1
}
echo "[setup-venv] done"
