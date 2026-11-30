#!/usr/bin/env bash
# Resets the demo: stops the payments fault and load, deletes synthetic Security events (labels.demo: banking)
# and related alerts, then optionally regenerates the data.
# Usage: reset-demo.sh [--yes] [--regenerate]
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
YES=0; REGEN=0
for a in "$@"; do
  case "$a" in --yes) YES=1 ;; --regenerate) REGEN=1 ;; -h|--help) sed -n '2,4p' "$0"; exit 0 ;; *) die "unknown argument: $a" ;; esac
done
use_project sec
if [ "$YES" != 1 ]; then
  [ -t 0 ] || die "not interactive; pass --yes to confirm deletion"
  read -r -p "Stop fault and delete synthetic events and alerts in the Security project? [y/N] " ans
  [ "$ans" = "y" ] || die "aborted"
fi
log "stopping the payments fault"
"$SCRIPTS_DIR/trigger-incidents.sh" stop >/dev/null || warn "could not stop the fault (host A unreachable?)"

resp="$(es_post "/logs-endpoint.events.*/_delete_by_query?conflicts=proceed&refresh=true&wait_for_completion=true" \
  '{"query":{"term":{"labels.demo":"banking"}}}')" || die "event deletion failed"
log "events deleted: $(jq -r '.deleted // 0' <<<"$resp")"
AL_Q='{"query":{"bool":{"minimum_should_match":1,"should":[
  {"term":{"labels.demo":"banking"}},
  {"terms":{"host.name":["WIN-PAY-04","WIN-CARD-01","linux-synth-01","scanner01"]}},
  {"wildcard":{"host.name":"WIN-IT-*"}},{"wildcard":{"host.name":"WIN-DEPLOY-*"}},
  {"wildcard":{"host.name":"WIN-SRV-*"}},{"wildcard":{"host.name":"BKP-SRV-*"}},
  {"wildcard":{"host.name":"BLD-LNX-*"}}]}}}'
resp="$(es_post "/.alerts-security.alerts-*/_delete_by_query?conflicts=proceed&refresh=true&wait_for_completion=true" "$AL_Q")" \
  || die "alert deletion failed (if this is a permissions error, close the alerts in the Kibana UI instead)"
log "alerts deleted: $(jq -r '.deleted // 0' <<<"$resp")"
update_env_flag demo_executed false
if [ "$REGEN" = 1 ]; then
  exec "$SCRIPTS_DIR/run-demo.sh" --yes
fi
log "reset complete. Re-run with scripts/run-demo.sh"
