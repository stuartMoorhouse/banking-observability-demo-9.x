#!/usr/bin/env bash
# Injects or clears the payments fault on host A through SSM.
# Usage: trigger-incidents.sh start [latency|errors] | stop
# Calls POST /admin/fault on localhost:8081 (payments). The same fault drives the metrics alert and
# Workflow, the NightShift investigation (error logs) and the Agent Builder question.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
action="${1:-}"; mode="${2:-latency}"
case "$action" in
  start)
    case "$mode" in
      latency) body='{"mode":"latency","latency_ms":1500,"error_rate":0}' ;;
      errors)  body='{"mode":"errors","latency_ms":0,"error_rate":0.35}' ;;
      *) die "mode must be latency or errors" ;;
    esac ;;
  stop) body='{"mode":"off","latency_ms":0,"error_rate":0}' ;;
  -h|--help|"") sed -n '2,5p' "$0"; exit 0 ;;
  *) die "usage: trigger-incidents.sh start [latency|errors] | stop" ;;
esac
aws_init
[ -n "$HOST_A_ID" ] || die "host_a.instance_id missing in infra.json"
ssm_wait_online "$HOST_A_ID"
ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
ssm_run "$HOST_A_ID" "curl -fsS -X POST -H 'Content-Type: application/json' -d '$body' http://localhost:8081/admin/fault" 120 \
  || die "fault request failed on host A (is the payments service up on :8081?)"
mkdir -p "$RESULTS_DIR"
if [ "$action" = start ]; then
  echo "fault_start=$ts mode=$mode" >> "$RESULTS_DIR/fault-timeline.log"
  update_env_flag fault_started_at "$ts"
  log "payments fault '$mode' ON at $ts (UTC). The rule should fire within 5 minutes."
  log "NightShift needs 40 minutes to 2.5 hours of warm-up; leave the fault on as long as practical, then stop it."
else
  echo "fault_stop=$ts" >> "$RESULTS_DIR/fault-timeline.log"
  log "payments fault OFF at $ts (UTC)"
fi
echo "$ts"
