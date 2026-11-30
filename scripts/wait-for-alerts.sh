#!/usr/bin/env bash
# Polls the Security project until total alerts in .alerts-security.alerts-* >= threshold or timeout.
# Usage: wait-for-alerts.sh [--threshold N] [--timeout SECONDS]   (defaults 60, 900)
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
THRESHOLD=60; TIMEOUT=900
while [ $# -gt 0 ]; do
  case "$1" in
    --threshold) THRESHOLD="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
use_project sec
Q='{"size":0,"track_total_hits":true,"query":{"match_all":{}},"aggs":{
  "rules":{"terms":{"field":"kibana.alert.rule.name","size":30}},
  "hosts":{"terms":{"field":"host.name","size":30}},
  "fp":{"terms":{"field":"labels.fp_group","size":10}}}}'
elapsed=0; total=0; resp='{}'
while :; do
  resp="$(es_post "/.alerts-security.alerts-*/_search" "$Q")" || die "alert search failed (see response above)"
  total="$(jq -r '.hits.total.value // .hits.total // 0' <<<"$resp")"
  log "alerts: $total (target $THRESHOLD), elapsed ${elapsed}s"
  [ "$total" -ge "$THRESHOLD" ] && break
  [ "$elapsed" -ge "$TIMEOUT" ] && break
  sleep 30; elapsed=$((elapsed + 30))
done
echo "Alerts by rule:"; jq -r '.aggregations.rules.buckets[]? | "  \(.doc_count)\t\(.key)"' <<<"$resp"
echo "Alerts by host:"; jq -r '.aggregations.hosts.buckets[]? | "  \(.doc_count)\t\(.key)"' <<<"$resp"
echo "Alerts by false-positive group:"; jq -r '.aggregations.fp.buckets[]? | "  \(.doc_count)\t\(.key)"' <<<"$resp"
echo "actual=$total target=$THRESHOLD"
if [ "$total" -lt "$THRESHOLD" ]; then
  warn "only $total alerts after ${TIMEOUT}s (target $THRESHOLD). Rules run about every 5 minutes; check rules are enabled and data was indexed."
  exit 1
fi
log "alert threshold reached"
