#!/usr/bin/env bash
# Runs configure-observability.sh then configure-security.sh and sets config_ready in shared/env.json.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
load_infra
log "=== Observability project ==="
"$SCRIPTS_DIR/configure-observability.sh"
log "=== Security project ==="
"$SCRIPTS_DIR/configure-security.sh"
update_env_flag config_ready true
log "config_ready=true written to shared/env.json"
log "Complete the manual steps printed above (NightShift, AlertZero onboarding), then run scripts/run-demo.sh"
