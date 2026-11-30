#!/usr/bin/env bash
# Orchestrates the demo: agents Healthy, load, payments fault, security data, attack, alert wait.
# Usage: run-demo.sh [--yes] [--skip-attack] [--skip-fault] [--fault-mode latency|errors] [--threshold N] [--timeout S]
# Logs go to results/run-demo-<timestamp>.log. The fault is started early on purpose: NightShift needs
# 40 minutes to 2.5 hours of warm-up before a detection exists.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
YES=0; SKIP_ATTACK=0; SKIP_FAULT=0; FAULT_MODE=latency; WA=()
while [ $# -gt 0 ]; do
  case "$1" in
    --yes) YES=1; shift ;;
    --skip-attack) SKIP_ATTACK=1; shift ;;
    --skip-fault) SKIP_FAULT=1; shift ;;
    --fault-mode) FAULT_MODE="$2"; shift 2 ;;
    --threshold|--timeout) WA+=("$1" "$2"); shift 2 ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
mkdir -p "$RESULTS_DIR"
LOG="$RESULTS_DIR/run-demo-$(date -u +%Y%m%dT%H%M%SZ).log"
exec > >(tee -a "$LOG") 2>&1
log "logging to $LOG"

load_infra
[ "$(jq -r '.config_ready // false' "$ENV_JSON" 2>/dev/null)" = true ] \
  || die "config_ready is not true in shared/env.json; run scripts/configure.sh first"
if [ "$YES" != 1 ]; then
  read -r -p "Have you completed the NightShift and AlertZero onboarding in the Kibana UIs? [y/N] " a
  [ "$a" = "y" ] || die "complete the onboarding first (see docs/runbook.md)"
fi

wait_agents() { # key label
  use_project "$1"
  local i n=0
  for i in $(seq 1 60); do
    n="$(kb_get "/api/fleet/agents?perPage=50&kuery=policy_id:%22$POLICY_ID%22" 2>/dev/null | jq -r '[.items[]? | select(.status=="online")] | length' 2>/dev/null || echo 0)"
    [ "${n:-0}" -ge 1 ] && { log "$2: $n agent(s) Healthy"; return 0; }
    log "$2: waiting for a Healthy agent ($i/60)"; sleep 10
  done
  warn "$2: no Healthy agent after 10 minutes; continuing"
}
log "1/7 agents Healthy"
wait_agents obs "Observability host A"
wait_agents sec "Security host B"

log "2/7 load generator"
"$SCRIPTS_DIR/generate-load.sh" start || warn "could not start load; run scripts/generate-load.sh start"

if [ "$SKIP_FAULT" = 1 ]; then
  log "3/7 payments fault skipped"
else
  log "3/7 payments fault ($FAULT_MODE), started early for NightShift warm-up"
  "$SCRIPTS_DIR/trigger-incidents.sh" start "$FAULT_MODE" || warn "fault injection failed; run scripts/trigger-incidents.sh start"
fi

log "4/7 python environment"
[ -x "$SCRIPTS_DIR/.venv/bin/python" ] || "$SCRIPTS_DIR/setup-venv.sh"
log "5/7 synthetic security data"
"$SCRIPTS_DIR/.venv/bin/python" "$SCRIPTS_DIR/generate_data.py" --spread-minutes "${SPREAD_MINUTES:-3}" --yes
if [ "$SKIP_ATTACK" = 1 ]; then
  log "6/7 attack skipped"
else
  log "6/7 attack on host B via SSM"
  "$SCRIPTS_DIR/attack.sh" || warn "attack.sh failed; rerun later or use generate_data.py --only chain2 --include-chain2-synthetic --yes"
fi

log "7/7 waiting for alerts, then marking false positives for Rule Tuning"
"$SCRIPTS_DIR/wait-for-alerts.sh" ${WA[@]+"${WA[@]}"} || warn "alert target not reached; marking whatever exists"
"$SCRIPTS_DIR/mark-false-positives.sh" || warn "mark-false-positives failed"
update_env_flag demo_executed true

cat <<'DONE'

PRESENTER CHECKLIST
  - Observability: dashboard shows payments p99 rising; the rule fires within 5 minutes of the fault;
    the Workflow opens a Case; ask the Agent Builder agent "why is payments slow?".
  - NightShift: detection surfaces the payments fault after the warm-up (40 minutes to 2.5 hours).
  - Security: AlertZero > Proposed actions; run Workers on demand if empty. Proposed actions expire after 72 hours.
Then run scripts/validate.sh.
DONE
