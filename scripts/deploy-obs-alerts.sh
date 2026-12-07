#!/usr/bin/env bash
# Creates the Observability alerts on the Observability project (idempotent):
#   00 data view for logs.ecs.bank, 01-02 custom threshold rules, 03 SLO, 04 SLO burn rate rule, 05 Prometheus 5xx ratio rule (TS query).
# Files: config/observability/alerts/. Rules are recreated by id (delete then create); the SLO is updated if present.
# Usage: deploy-obs-alerts.sh [--only FILE_PREFIX]   (e.g. --only 01; 04 needs 03 deployed first)
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
ONLY=""; [ "${1:-}" = "--only" ] && ONLY="${2:?--only needs a file prefix}"
D="$CONFIG_DIR/observability/alerts"
use_project obs; wait_for_kibana 120

for f in "$D"/${ONLY}*.json; do
  [ -e "$f" ] || die "no files match '${ONLY}*' in $D"
  base="$(basename "$f")"; body="$(strip_underscore < "$f")"
  case "$base" in
    00-*)
      kb_post /api/data_views/data_view "$body" >/dev/null 2>"$_LIB_TMP/err" || { cat "$_LIB_TMP/err" >&2; die "data view failed"; }
      log "data view ok: $(jq -r .data_view.title <<<"$body")" ;;
    03-*)
      id="$(jq -r .id <<<"$body")"
      if kb_get "/api/observability/slos/$id" >/dev/null 2>&1; then
        kb_put "/api/observability/slos/$id" "$(jq -c 'del(.id)' <<<"$body")" >/dev/null 2>"$_LIB_TMP/err" || { cat "$_LIB_TMP/err" >&2; die "SLO update failed"; }
        log "SLO updated: $id"
      else
        kb_post /api/observability/slos "$body" >/dev/null 2>"$_LIB_TMP/err" || { cat "$_LIB_TMP/err" >&2; die "SLO create failed"; }
        log "SLO created: $id"
      fi ;;
    *)
      rid="$(jq -r '._id' "$f")"
      slo="$(jq -r .id "$D/03-slo-payments-availability.json")"
      body="$(sed "s/__SLO_ID__/$slo/g" <<<"$body" | jq -c .)"
      kb_delete "/api/alerting/rule/$rid" >/dev/null 2>&1 || true
      kb_post "/api/alerting/rule/$rid" "$(jq -c 'del(._id)' <<<"$body")" >/dev/null 2>"$_LIB_TMP/err" \
        || { cat "$_LIB_TMP/err" >&2; die "rule $rid failed"; }
      log "rule ok: $(jq -r .name <<<"$body")" ;;
  esac
done
