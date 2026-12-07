#!/usr/bin/env bash
# Post-deploy configuration of the Observability Serverless project via the Kibana API.
#
# Reads config/observability/ at runtime. Keys starting with "_" are documentation and are stripped.
# Core steps fail loudly; steps whose endpoint or payload shape is unverified warn and print the manual
# UI step instead of failing. Idempotent: existing objects (matched by id or name) are updated or skipped.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

use_project obs
OBS_CFG="$CONFIG_DIR/observability"
MANUAL=()
manual() { MANUAL+=("$1"); warn "$1"; }
mkdir -p "$RESULTS_DIR"
wait_for_kibana 600

# --------------------------------------------------------------- 1. Fleet packages and policy
log "STEP 1/8: Fleet packages"
need_config observability/fleet-packages.json
install_pkg() {
  local name="$1" ver="$2" resp
  if [ "$ver" = "latest" ]; then
    resp="$(kb_post "/api/fleet/epm/packages/$name" '{"force":true}' 2>"$_LIB_TMP/err")" || resp=""
    if [ -z "$resp" ]; then
      ver="$(kb_get "/api/fleet/epm/packages/$name" 2>/dev/null | jq -r '.item.version // .response.version // empty')" || ver=""
      [ -n "$ver" ] || { cat "$_LIB_TMP/err" >&2; die "failed to install package $name"; }
      resp="$(kb_post "/api/fleet/epm/packages/$name/$ver" '{"force":true}')" || die "failed to install package $name $ver"
    fi
  else
    resp="$(kb_post "/api/fleet/epm/packages/$name/$ver" '{"force":true}')" || die "failed to install package $name $ver"
  fi
  log "package $name $ver installed ($(jq -r '(.items // .response // []) | length' <<<"$resp") assets)"
}
while read -r pkg; do
  install_pkg "$(jq -r .name <<<"$pkg")" "$(jq -r '.version // "latest"' <<<"$pkg")"
done < <(jq -c 'if type=="array" then . else (.packages // []) end | .[] | if type=="string" then {name:.} else . end' "$OBS_CFG/fleet-packages.json")

log "STEP 2/8: logs/system package policy on the Observability agent policy"
[ -n "$POLICY_ID" ] || die "observability.agent_policy_id missing in infra.json"
strip_underscore_lines() { while read -r x; do strip_underscore <<<"$x"; done; }
existing_pp="$(kb_get "/api/fleet/package_policies?perPage=200")" || die "cannot list package policies"
add_pp() {
  local payload="$1" name
  name="$(jq -r .name <<<"$payload")"
  if jq -e --arg n "$name" --arg p "$POLICY_ID" '[.items[]? | select(.name==$n and (.policy_id==$p or ((.policy_ids // []) | index($p))))] | length > 0' <<<"$existing_pp" >/dev/null; then
    log "package policy '$name' already present; skipping"; return 0
  fi
  if kb_post /api/fleet/package_policies "$payload" >/dev/null 2>"$_LIB_TMP/err"; then
    log "added package policy '$name'"
  else
    tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-300 >&2; echo >&2
    manual "Could not add package policy '$name'. In Fleet > Agent policies, open the Observability policy and add the integration manually."
  fi
}
pkg_version() { kb_get "/api/fleet/epm/packages/$1" | jq -r '.item.installationInfo.version // .item.version // .response.version // empty'; }
if jq -e 'type=="object" and ((.package_policies // []) | length > 0)' "$OBS_CFG/fleet-packages.json" >/dev/null; then
  while read -r pp; do
    pkg="$(jq -r '.package.name' <<<"$pp")"
    ver="$(pkg_version "$pkg")"; [ -n "$ver" ] || die "cannot determine installed version of package $pkg"
    ph="__$(printf '%s' "$pkg" | tr '[:lower:]-' '[:upper:]_')_VERSION__"
    pp="$(sed -e "s/__POLICY_ID__/$POLICY_ID/g" -e "s/__AGENT_POLICY_ID__/$POLICY_ID/g" -e "s/$ph/$ver/g" -e "s#__KIBANA_URL__#$KBN_URL#g" <<<"$pp")"
    add_pp "$pp"
  done < <(jq -c '.package_policies[] | (.payload // .)' "$OBS_CFG/fleet-packages.json" | strip_underscore_lines)
else
  sysver="$(pkg_version system)"
  [ -n "$sysver" ] || die "cannot determine installed system package version"
  add_pp "$(jq -cn --arg p "$POLICY_ID" --arg v "$sysver" \
    '{name:"banking-system-logs", namespace:"default", description:"Host logs and metrics", policy_ids:[$p],
      package:{name:"system", version:$v}}')"
fi

# --------------------------------------------------------------- 3. connector
log "STEP 2b/8: Streams: child stream logs.ecs.bank for the banking service logs (wired stream logs.ecs)"
S_H=(-H 'x-elastic-internal-origin: kibana')
if ! kb_get /api/streams/logs.ecs.bank >/dev/null 2>&1; then
  fork='{"stream":{"name":"logs.ecs.bank"},"status":"enabled","where":{"or":[{"field":"service.name","eq":"payments"},{"field":"service.name","eq":"accounts"},{"field":"service.name","eq":"card-auth"},{"field":"service.name","eq":"fraud-check"}]}}'
  if kb_post /api/streams/logs.ecs/_fork "$fork" >/dev/null 2>"$_LIB_TMP/err"; then
    log "created stream logs.ecs.bank"
  else
    tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-400 >&2; echo >&2
    manual "Could not fork logs.ecs. Enable wired streams (Kibana > Streams) and create child 'bank' under logs.ecs routing service.name to payments, accounts, card-auth, fraud-check."
  fi
fi
if child="$(kb_get /api/streams/logs.ecs.bank 2>/dev/null)"; then
  put="$(jq -c '{ingest: (.stream.ingest | .wired.fields += {"http.response.status_code":{type:"long"},"event.duration":{type:"long"},"error.message":{type:"match_only_text"},"transaction.id":{type:"keyword"}} | del(..|.updated_at?))}' <<<"$child")"
  if kb_put /api/streams/logs.ecs.bank/_ingest "$put" >/dev/null 2>"$_LIB_TMP/err"; then
    log "mapped http.response.status_code, event.duration, error.message, transaction.id on logs.ecs.bank"
  else
    tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-400 >&2; echo >&2
    warn "could not map extra fields on logs.ecs.bank; queries on http.response.status_code/event.duration will fail until mapped in Streams > bank > Schema"
  fi
fi

log "STEP 3/8: webhook connector"
need_config observability/connector-webhook.json
CONN_NAME="$(jq -r '(.payload // .) | .name' "$OBS_CFG/connector-webhook.json")"
CONN_WANT_ID="$(jq -r '._connector_id // empty' "$OBS_CFG/connector-webhook.json")"
CONNECTOR_ID="$(kb_get "/api/actions/connectors" | jq -r --arg n "$CONN_NAME" '[.[] | select(.name==$n)][0].id // empty')"
if [ -n "$CONNECTOR_ID" ]; then
  log "connector '$CONN_NAME' exists ($CONNECTOR_ID)"
else
  body="$(jq -c '(.payload // .)' "$OBS_CFG/connector-webhook.json" | strip_underscore)"
  path=/api/actions/connector; [ -n "$CONN_WANT_ID" ] && path="/api/actions/connector/$CONN_WANT_ID"
  resp="$(kb_post "$path" "$body")" || die "connector creation failed"
  CONNECTOR_ID="$(jq -r .id <<<"$resp")"
  log "created connector '$CONN_NAME' ($CONNECTOR_ID)"
fi

# --------------------------------------------------------------- 4. workflow
log "STEP 4/8: Workflow"
WORKFLOW_ID="payments-remediation"
if [ -s "$OBS_CFG/workflow-payments-remediation.yaml" ]; then
  yaml="$(sed -e "s/__CONNECTOR_ID__/$CONNECTOR_ID/g" "$OBS_CFG/workflow-payments-remediation.yaml")"
  body="$(jq -cn --arg id "$WORKFLOW_ID" --arg y "$yaml" '{id:$id, yaml:$y}')"
  if kb_get "/api/workflows/workflow/$WORKFLOW_ID" >/dev/null 2>&1; then
    if kb_put "/api/workflows/workflow/$WORKFLOW_ID" "$(jq -cn --arg y "$yaml" '{yaml:$y}')" >/dev/null 2>"$_LIB_TMP/err"; then
      log "updated workflow $WORKFLOW_ID"
    else
      manual "Workflow $WORKFLOW_ID exists but could not be updated; edit it in Kibana > Workflows."
    fi
  elif resp="$(kb_post /api/workflows/workflow "$body" 2>"$_LIB_TMP/err")"; then
    WORKFLOW_ID="$(jq -r '.id // empty' <<<"$resp")"; WORKFLOW_ID="${WORKFLOW_ID:-payments-remediation}"
    log "created workflow $WORKFLOW_ID"
  else
    tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-300 >&2; echo >&2
    manual "Workflow creation failed (Workflows may need enabling: advanced setting workflows:ui:enabled). Create it in Kibana > Workflows by pasting config/observability/workflow-payments-remediation.yaml."
  fi
else
  manual "config/observability/workflow-payments-remediation.yaml missing; skipped"
fi

# --------------------------------------------------------------- 5. alerting rule
log "STEP 5/8: alerting rule"
need_config observability/alert-rule.json
RULE_NAME="$(jq -r '(.payload // .) | .name' "$OBS_CFG/alert-rule.json")"
RULE_WANT_ID="$(jq -r '._rule_id // empty' "$OBS_CFG/alert-rule.json")"
rule_found="$(kb_get "/api/alerting/rules/_find?per_page=100&search_fields=name&search=$(jq -rn --arg s "$RULE_NAME" '$s|@uri')" | jq -r --arg n "$RULE_NAME" '[.data[]? | select(.name==$n)][0].id // empty')" || rule_found=""
if [ -n "$rule_found" ]; then
  log "rule '$RULE_NAME' already exists ($rule_found)"
else
  WF_CONN="$(kb_get /api/actions/connectors 2>/dev/null | jq -r '[.[] | select(.connector_type_id==".workflows")][0].id // empty')" || WF_CONN=""
  base="$(jq -c '(.payload // .)' "$OBS_CFG/alert-rule.json" | strip_underscore \
        | sed -e "s/__WORKFLOW_ID__/$WORKFLOW_ID/g" -e "s/__WEBHOOK_CONNECTOR_ID__/$CONNECTOR_ID/g")"
  if [ -n "$WF_CONN" ]; then
    full="$(sed "s/__WORKFLOW_ACTION_CONNECTOR_ID__/$WF_CONN/g" <<<"$base")"
  else
    full="$base"
  fi
  rpath=/api/alerting/rule; [ -n "$RULE_WANT_ID" ] && rpath="/api/alerting/rule/$RULE_WANT_ID"
  if [ -z "$WF_CONN" ] || ! kb_post "$rpath" "$full" >/dev/null 2>"$_LIB_TMP/err"; then
    [ -s "$_LIB_TMP/err" ] && { tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-300 >&2; echo >&2; }
    # Retry without the unverified Workflows action; the webhook action is kept.
    slim="$(jq -c '.actions |= map(select(.id | startswith("__") | not))' <<<"$base")"
    if kb_post "$rpath" "$slim" >/dev/null 2>"$_LIB_TMP/err"; then
      log "created rule '$RULE_NAME' with the webhook action only"
      manual "Attach the workflow to the rule: Kibana > Observability > Alerts > Manage rules > '$RULE_NAME' > Actions > Add action > Workflows > $WORKFLOW_ID."
    else
      tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-400 >&2; echo >&2
      manual "Rule creation failed. Create '$RULE_NAME' in Kibana > Observability > Alerts > Manage rules from config/observability/alert-rule.json, then attach workflow $WORKFLOW_ID."
    fi
  else
    log "created rule '$RULE_NAME' with the Workflows action"
  fi
fi

# --------------------------------------------------------------- 6. Agent Builder
log "STEP 6/8: Agent Builder tools and agent"
upsert_ab() { # kind(tools|agents) file
  local kind="$1" f="$2" body id
  body="$(jq -c '(.payload // .)' "$f" | strip_underscore | sed "s/__WORKFLOW_ID__/$WORKFLOW_ID/g")"
  id="$(jq -r .id <<<"$body")"
  [ -n "$id" ] && [ "$id" != null ] || { warn "$f has no id; skipped"; return 0; }
  if kb_get "/api/agent_builder/$kind/$id" >/dev/null 2>&1; then
    if kb_put "/api/agent_builder/$kind/$id" "$(jq -c 'del(.id, .type, .readonly)' <<<"$body")" >/dev/null 2>"$_LIB_TMP/err"; then
      log "updated $kind/$id"
    else
      warn "update of $kind/$id failed: $(tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-250)"
    fi
  elif kb_post "/api/agent_builder/$kind" "$body" >/dev/null 2>"$_LIB_TMP/err"; then
    log "created $kind/$id"
  else
    tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-400 >&2; echo >&2
    manual "Agent Builder $kind/$id could not be created via API. Create it in Kibana > Agent Builder from $f."
  fi
}
if [ -d "$OBS_CFG/agent-builder/tools" ]; then
  for f in "$OBS_CFG"/agent-builder/tools/*.json; do [ -e "$f" ] && upsert_ab tools "$f"; done
else
  manual "config/observability/agent-builder/tools missing"
fi
[ -s "$OBS_CFG/agent-builder/agent.json" ] && upsert_ab agents "$OBS_CFG/agent-builder/agent.json" \
  || manual "config/observability/agent-builder/agent.json missing"

# --------------------------------------------------------------- 7. dashboard
log "STEP 7/8: dashboard"
# Lookup index used by the "Peak burn rate with owning team" panel (LOOKUP JOIN). Index creation is a no-op if it exists.
es_curl -o /dev/null -X PUT -H 'Content-Type: application/json' "$ES_URL/bank-service-owners" \
  -d '{"settings":{"index.mode":"lookup"},"mappings":{"properties":{"service":{"type":"keyword"},"team":{"type":"keyword"},"tier":{"type":"keyword"}}}}' 2>/dev/null || true
if es_curl -o /dev/null -X POST -H 'Content-Type: application/x-ndjson' "$ES_URL/_bulk?refresh=true" --data-binary \
  $'{"index":{"_index":"bank-service-owners","_id":"payments"}}\n{"service":"payments","team":"Payments Platform","tier":"tier-1"}\n{"index":{"_index":"bank-service-owners","_id":"accounts"}}\n{"service":"accounts","team":"Core Banking","tier":"tier-1"}\n{"index":{"_index":"bank-service-owners","_id":"card-auth"}}\n{"service":"card-auth","team":"Cards","tier":"tier-1"}\n{"index":{"_index":"bank-service-owners","_id":"fraud-check"}}\n{"service":"fraud-check","team":"Financial Crime","tier":"tier-2"}\n'; then
  log "service owner lookup index bank-service-owners loaded"
else
  warn "could not load bank-service-owners; the owning-team panel will be empty"
fi
dash=""
for c in dashboard.ndjson dashboard.json; do [ -s "$OBS_CFG/$c" ] && { dash="$OBS_CFG/$c"; break; }; done
if [ -z "$dash" ]; then
  manual "No dashboard file in config/observability/ (expected dashboard.ndjson or dashboard.json)"
elif [[ "$dash" == *.ndjson ]]; then
  resp="$(kb_curl -X POST "$KBN_URL/api/saved_objects/_import?overwrite=true" -F "file=@$dash" 2>"$_LIB_TMP/err")" || resp=""
  if [ "$(jq -r '.success // false' <<<"${resp:-{\}}" 2>/dev/null)" = true ]; then
    log "dashboard imported ($(jq -r '.successCount' <<<"$resp") objects)"
  else
    printf '%s\n' "${resp:0:600}" >&2
    manual "Dashboard import failed. Import $dash in Kibana > Stack Management > Saved Objects > Import."
  fi
else
  dtitle="$(jq -r '.title' "$dash")"
  have="$(kb_get "/api/saved_objects/_find?type=dashboard&per_page=100" 2>/dev/null | jq -r --arg t "$dtitle" '[.saved_objects[]? | select(.attributes.title==$t)] | length' 2>/dev/null || echo 0)"
  if [ "${have:-0}" -gt 0 ]; then
    log "dashboard '$dtitle' already exists; skipping"
  elif kb_post /api/dashboards "$(strip_underscore < "$dash")" >/dev/null 2>"$_LIB_TMP/err"; then
    log "created dashboard '$dtitle' via POST /api/dashboards"
  else
    tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-400 >&2; echo >&2
    manual "Dashboard API rejected config/observability/dashboard.json (panel schema is unverified). Build the panels in Dashboards from the queries in config/observability/promql-queries.md and save as '$dtitle'."
  fi
fi

# --------------------------------------------------------------- 8. PROMQL probe
log "STEP 8/8: verifying the PROMQL ES|QL command"
iso_ago() { date -u -v-"$1"M +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "$1 minutes ago" +%Y-%m-%dT%H:%M:%SZ; }
START="$(iso_ago 30)"; END="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
probe() { jq -cn --arg q "$1" '{query:$q}' | curl -sS -K "$CURL_CFG" -H 'Content-Type: application/json' --max-time 60 \
          -w '\n%{http_code}' -X POST "$ES_URL/_query?format=json" --data-binary @- 2>/dev/null || printf '\n000'; }
PQ="PROMQL index=metrics-*.prometheus-* start=\"$START\" end=\"$END\" step=1m n=(count(up))"
out="$(probe "$PQ")"; code="${out##*$'\n'}"; resp="${out%$'\n'*}"
MODE=unknown
if [ "$code" = 200 ]; then
  MODE=PROMQL
  log "PROMQL command works (rows: $(jq -r '.values|length' <<<"$resp" 2>/dev/null || echo '?'))"
elif grep -qiE 'no such index|index_not_found|unknown index|Unknown column|verification' <<<"$resp" && ! grep -qiE 'mismatched input|unknown command|no viable|parsing_exception' <<<"$resp"; then
  MODE=PROMQL-unconfirmed
  warn "PROMQL parsed but no Prometheus data yet (HTTP $code). Re-run after remote write starts: scripts/validate.sh checks it."
elif [ "$code" = 000 ]; then
  die "cannot reach $ES_URL"
else
  fb="$(probe "TS metrics-*.prometheus-* | WHERE @timestamp > NOW() - 30 minutes | STATS n=COUNT(*)")"
  fcode="${fb##*$'\n'}"
  if [ "$fcode" = 200 ]; then MODE=TS-fallback; else MODE=none; fi
  warn "PROMQL command rejected (HTTP $code): ${resp:0:300}"
fi
echo "$MODE" > "$RESULTS_DIR/promql-mode.txt"
update_env_flag promql_mode "$MODE"
case "$MODE" in
  PROMQL|PROMQL-unconfirmed) echo "Query form for dashboards and runbook: PROMQL (PROMQL index=metrics-*.prometheus-* ...)" >&2 ;;
  TS-fallback) echo "Query form for dashboards and runbook: FALLBACK (TS metrics-*.prometheus-* | STATS ... BY BUCKET(@timestamp, 1m)). config/observability/promql-queries.md lists PromQL equivalents for reference." >&2 ;;
  *) echo "Neither PROMQL nor TS worked yet; re-run once metrics are flowing." >&2 ;;
esac

# --------------------------------------------------------------- finish
update_env_flag elasticsearch_url "$ES_URL"
update_env_flag kibana_url "$KBN_URL"
echo >&2
echo "================================ MANUAL STEPS ================================" >&2
echo "  Observability Kibana: $KBN_URL" >&2
if [ "${#MANUAL[@]}" -gt 0 ]; then
  for m in "${MANUAL[@]}"; do echo "  - $m" >&2; done
fi
echo "  NightShift (no documented API; Observability Serverless Complete tier, default space):" >&2
if [ -s "$OBS_CFG/nightshift.md" ]; then
  sed 's/^/    /' "$OBS_CFG/nightshift.md" >&2
else
  echo "    Open NightShift in Kibana, connect the Local Elasticsearch connector, turn detection on for the service logs." >&2
  echo "    Detection needs 40 minutes to 2.5 hours to warm up: start the payments fault early (scripts/trigger-incidents.sh start)." >&2
fi
echo "==============================================================================" >&2
log "observability configuration finished"
