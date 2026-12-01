#!/usr/bin/env bash
# Creates or updates the demo dashboards via the Kibana Dashboards API (inline ES|QL panels).
#   Security project:      config/security/dashboard-soc-overview.json        (Bank SOC Overview)
#   Observability project: config/observability/dashboard-payments-health.json (Bank Payments Service Health)
# Idempotent: an existing dashboard with the same title is updated in place (PUT), otherwise created (POST).
# Usage: deploy-dashboards.sh [sec|obs]   (default: both)
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

kb_put_raw() { _http PUT "$KBN_URL$1" "$2"; }

deploy() {  # deploy PROJECT FILE
  local proj="$1" file="$2" body title id resp
  [ -s "$file" ] || die "missing $file"
  use_project "$proj"; wait_for_kibana 120
  body="$(strip_underscore < "$file")"; title="$(jq -r .title <<<"$body")"
  id="$(kb_get "/api/saved_objects/_find?type=dashboard&per_page=100&search_fields=title&search=$(jq -rn --arg t "\"$title\"" '$t|@uri')" \
        | jq -r --arg t "$title" '[.saved_objects[] | select(.attributes.title==$t)][0].id // empty')"
  if [ -n "$id" ]; then
    resp="$(kb_put_raw "/api/dashboards/$id" "$body" 2>"$_LIB_TMP/err")" || { cat "$_LIB_TMP/err" >&2; die "update '$title' failed"; }
    log "updated '$title' ($id): $KBN_URL/app/dashboards#/view/$id"
  else
    resp="$(kb_post /api/dashboards "$body" 2>"$_LIB_TMP/err")" || { cat "$_LIB_TMP/err" >&2; die "create '$title' failed"; }
    id="$(jq -r '.id // .data.id // empty' <<<"$resp")"
    log "created '$title' ($id): $KBN_URL/app/dashboards#/view/$id"
  fi
}

want="${1:-both}"
[ "$want" = sec  ] || [ "$want" = both ] && deploy sec "$CONFIG_DIR/security/dashboard-soc-overview.json" || true
[ "$want" = obs  ] || [ "$want" = both ] && deploy obs "$CONFIG_DIR/observability/dashboard-payments-health.json" || true
