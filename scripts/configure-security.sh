#!/usr/bin/env bash
# Post-deploy configuration of the Serverless Security project via the Kibana API (AlertZero settings,
# Fleet packages, Elastic Defend on the Security agent policy, prebuilt rules).
#
# Reads config/security/ at runtime. Keys starting with "_" are documentation and are
# stripped before sending. Settings: only `changes`. Defend policy: only `payload`, placeholders
# __AGENT_POLICY_ID__, __POLICY_NAME__, __PACKAGE_VERSION__ (read from the installed endpoint package).
# Core steps fail loudly with the response body; unverified endpoints fall back and WARN.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

use_project sec
wait_for_kibana 600
SETTINGS_MANUAL=0
mkdir -p "$RESULTS_DIR"

# ---------------------------------------------------------------- 1. advanced settings
log "STEP 1/7: advanced settings"
need_config security/advanced-settings.json
body="$(jq -c '{changes: (.changes | with_entries(select(.key | startswith("_") | not)))}' "$CONFIG_DIR/security/advanced-settings.json")"
[ "$(jq '.changes|length' <<<"$body")" -gt 0 ] || die "advanced-settings.json has no usable .changes"
# Alert Triage needs the Alert analysis workflow enabled with a connector that exists on this project.
aa_conn="$(jq -r '.changes["securitySolution:alertAnalysisWorkflowConnectorId"] // empty' <<<"$body")"
if [ -n "$aa_conn" ] && ! es_get "/_inference/$aa_conn" >/dev/null 2>&1; then
  warn "Alert analysis connector '$aa_conn' not found as an inference endpoint on this project; Alert Triage will fail."
  warn "pick one from: GET $ES_URL/_inference/_all and set securitySolution:alertAnalysisWorkflowConnectorId in config/advanced-settings.json"
fi
if kb_post /api/kibana/settings "$body" >/dev/null 2>"$_LIB_TMP/err"; then
  log "settings applied via /api/kibana/settings"
else
  warn "public settings API failed: $(tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-250)"
  if kb_post /internal/kibana/settings "$body" >/dev/null 2>"$_LIB_TMP/err"; then
    log "settings applied via /internal/kibana/settings"
  else
    warn "internal settings API failed: $(tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-250)"
    warn "set these manually in Kibana > Management > Advanced Settings:"
    jq -r '.changes | to_entries[] | "    " + .key + " = " + (.value|tostring)' <<<"$body" >&2
    SETTINGS_MANUAL=1
  fi
fi

# ---------------------------------------------------------------- 2. Fleet packages
log "STEP 2/7: Fleet packages (order as listed in fleet-packages.json)"
need_config security/fleet-packages.json
while read -r pkg; do
  name="$(jq -r .name <<<"$pkg")"
  ver="$(jq -r '.version // "latest"' <<<"$pkg")"
  if [ "$ver" = "latest" ]; then
    resp="$(kb_post "/api/fleet/epm/packages/$name" '{"force":true}' 2>"$_LIB_TMP/err")" || resp=""
    if [ -z "$resp" ]; then
      # Unversioned form unsupported: look up the latest version and retry.
      ver="$(kb_get "/api/fleet/epm/packages/$name" 2>/dev/null | jq -r '.item.version // .response.version // empty')" || ver=""
      [ -n "$ver" ] || { cat "$_LIB_TMP/err" >&2; die "failed to install package $name"; }
      resp="$(kb_post "/api/fleet/epm/packages/$name/$ver" '{"force":true}')" || die "failed to install package $name $ver"
    fi
  else
    resp="$(kb_post "/api/fleet/epm/packages/$name/$ver" '{"force":true}')" || die "failed to install package $name $ver"
  fi
  log "package $name $ver: installed ($(jq -r '(.items // .response // []) | length' <<<"$resp") assets)"
done < <(jq -c 'if type=="array" then . else (.packages // []) end | .[]' "$CONFIG_DIR/security/fleet-packages.json")

# ---------------------------------------------------------------- 3. Elastic Defend
log "STEP 3/7: Elastic Defend on agent policy"
need_config security/defend-package-policy.json
[ -n "$POLICY_ID" ] || die "agent_policy_id missing in infra.json"
POLICY_NAME="${POLICY_NAME:-banking-defend}"
pkg_ver="$(kb_get /api/fleet/epm/packages/endpoint | jq -r '.item.installationInfo.version // .item.version // .response.version // empty')"
[ -n "$pkg_ver" ] || die "cannot determine installed endpoint package version"
tmpl="$(jq -c '.payload' "$CONFIG_DIR/security/defend-package-policy.json" \
  | sed -e "s/__AGENT_POLICY_ID__/$POLICY_ID/g" -e "s/__POLICY_NAME__/$POLICY_NAME/g" -e "s/__PACKAGE_VERSION__/$pkg_ver/g")"
tmpl="$(jq -c 'walk(if type=="object" then with_entries(select(.key | startswith("_") | not)) else . end)' <<<"$tmpl")" \
  || die "defend-package-policy.json payload invalid after substitution"
pname="$(jq -r '.name' <<<"$tmpl")"
existing="$(kb_get "/api/fleet/package_policies?perPage=200" | jq -r --arg n "$pname" --arg p "$POLICY_ID" \
  '[.items[] | select(.name==$n and ((.policy_id==$p) or ((.policy_ids // []) | index($p))))] | length')"
if [ "$existing" -gt 0 ]; then
  log "package policy '$pname' already on policy $POLICY_ID; skipping"
elif kb_post /api/fleet/package_policies "$tmpl" >/dev/null 2>"$_LIB_TMP/err"; then
  log "added Elastic Defend package policy '$pname' (endpoint $pkg_ver)"
else
  cat "$_LIB_TMP/err" >&2
  warn "payload rejected (inner shape is unverified); trying initialize flow init-endpoint-protection"
  kb_post /api/security_solution/initialize '{"flows":["init-endpoint-protection"]}' >/dev/null \
    || die "could not add Elastic Defend. Add the Elastic Defend integration to the agent policy in Fleet manually."
  warn "init-endpoint-protection ran; verify Elastic Defend is on policy $POLICY_ID in Fleet"
fi

# ---------------------------------------------------------------- 4. prebuilt rules
log "STEP 4/7: prebuilt detection rules"
kb_post /api/security_solution/initialize '{"flows":["init-prebuilt-rules","init-endpoint-protection","security-data-views","create-list-indices"]}' >/dev/null 2>"$_LIB_TMP/err" \
  || warn "initialize call failed (continuing): $(tr '\n' ' ' < "$_LIB_TMP/err" | cut -c1-250)"
not_installed="$(kb_get /api/detection_engine/rules/prepackaged/_status 2>/dev/null | jq -r '.rules_not_installed // empty' || true)"
if [ "${not_installed:-x}" = 0 ]; then
  log "prebuilt rules already installed"
else
  HTTP_MAX_TIME=900 kb_put /api/detection_engine/rules/prepackaged '{}' >/dev/null || die "prebuilt rule installation (PUT /api/detection_engine/rules/prepackaged) failed"
fi
log "prebuilt rules installed"

fetch_rules() {
  # Responses are large; pass them to jq through files, not argv (argv hit "Argument list too long").
  local page=1 total n all_f resp_f
  all_f="$(mktemp "$_LIB_TMP/rules-all.XXXXXX")"
  resp_f="$(mktemp "$_LIB_TMP/rules-resp.XXXXXX")"
  printf '[]' >"$all_f"
  while :; do
    kb_get "/api/detection_engine/rules/_find?per_page=500&page=$page&sort_field=name&sort_order=asc" >"$resp_f" || die "rules _find failed"
    jq -c -s '.[0] + (.[1].data | map({id, rule_id, name, enabled, tags}))' "$all_f" "$resp_f" >"$all_f.new" && mv "$all_f.new" "$all_f"
    total="$(jq -r '.total' "$resp_f")"
    n="$(jq -r '.data | length' "$resp_f")"
    # stop when all rules are collected, or a page comes back empty
    [ "$(jq length "$all_f")" -ge "$total" ] && break
    [ "$n" -eq 0 ] && break
    page=$((page + 1))
  done
  cat "$all_f"
  rm -f "$all_f" "$resp_f"
}
rules_all="$(fetch_rules)"
log "rules visible: $(jq length <<<"$rules_all")"

need_config security/prebuilt-rules.json
never="$(jq -c '.never_enable_names_containing // []' "$CONFIG_DIR/security/prebuilt-rules.json")"
wanted="$(jq -c 'if type=="array" then . else (.rules // []) end | map(if type=="string" then {name:.} else . end)' "$CONFIG_DIR/security/prebuilt-rules.json")"
# Resolve names to saved-object ids, never including rules whose name contains a forbidden fragment.
rules_f="$(mktemp "$_LIB_TMP/rules-set.XXXXXX")"; printf '%s' "$rules_all" >"$rules_f"
ids="$(jq -c --slurpfile allf "$rules_f" --argjson never "$never" '
  ($allf[0]) as $all | [ .[] as $w | ($all | map(select(((($w.rule_id // "") != "") and .rule_id==$w.rule_id) or ((($w.name // "") != "") and .name==$w.name))) | .[0]) ]
  | map(select(. != null))
  | map(select(.name as $n | all($never[]; . as $x | ($n | ascii_downcase | contains($x | ascii_downcase)) | not)))
  | map(.id) | unique' <<<"$wanted")"
while read -r m; do
  [ -n "$m" ] && warn "rule not found among installed prebuilt rules: $m"
done < <(jq -r --slurpfile allf "$rules_f" '($allf[0]) as $all | .[] | select(. as $w | ($all | map(select(.name==$w.name)) | length) == 0) | .name' <<<"$wanted")
nres="$(jq length <<<"$ids")"
log "resolved $nres of $(jq length <<<"$wanted") named rules"
if [ "$nres" -gt 0 ]; then
  kb_post /api/detection_engine/rules/_bulk_action "$(jq -c '{action:"enable", ids:.}' <<<"$ids")" >/dev/null || die "bulk enable of named rules failed"
  log "enabled $nres named rule(s)"
fi
if [ "$nres" -lt 5 ]; then
  warn "fewer than 5 named rules resolved; falling back to enable_all_for_tags"
  tq='alert.attributes.tags:"Data Source: Elastic Defend" AND (alert.attributes.tags:"OS: Windows" OR alert.attributes.tags:"OS: Linux")'
  kb_post /api/detection_engine/rules/_bulk_action "$(jq -cn --arg q "$tq" '{action:"enable", query:$q}')" >/dev/null || warn "tag-based enable failed"
fi
# Keep the hunt a detection gap: disable any rule matching never_enable_names_containing.
off="$(fetch_rules | jq -c --argjson never "$never" '[ .[] | select(.enabled) | select(.name as $n | any($never[]; . as $x | ($n | ascii_downcase | contains($x | ascii_downcase)))) | .id ]')"
if [ "$(jq length <<<"$off")" -gt 0 ]; then
  kb_post /api/detection_engine/rules/_bulk_action "$(jq -c '{action:"disable", ids:.}' <<<"$off")" >/dev/null || warn "could not disable BITS/CertUtil rules"
  log "disabled $(jq length <<<"$off") BITS/CertUtil rule(s) to keep the hunt a detection gap"
fi
log "enabled rules now: $(fetch_rules | jq '[.[] | select(.enabled)] | length')"

# ---------------------------------------------------------------- 5. AlertZero prerequisites
log "STEP 5/7: AlertZero / Attack Discovery prerequisites"
cur="$({ kb_get /internal/kibana/settings || kb_get /api/kibana/settings; } 2>/dev/null | jq -c '.settings // {}' 2>/dev/null || echo '{}')"
for k in $(jq -r '.changes | keys[] | select(startswith("_")|not)' "$CONFIG_DIR/security/advanced-settings.json"); do
  log "  $k = $(jq -c --arg k "$k" '.[$k].userValue // "unset"' <<<"$cur")"
done
if [ "$(jq -c '.["securitySolution:enableAlertZero"].userValue // false' <<<"$cur")" != "true" ]; then
  warn "could not confirm securitySolution:enableAlertZero is true; check Advanced Settings (see manual steps)"
fi

# ---------------------------------------------------------------- 6. agent health
log "STEP 6/7: waiting for the EC2 agent to be Healthy (up to 5 minutes)"
agent_status="unknown"
for _ in $(seq 1 30); do
  resp="$(kb_get "/api/fleet/agents?perPage=50&kuery=policy_id:%22$POLICY_ID%22" 2>/dev/null || echo '{}')"
  agent_status="$(jq -r '[.items[]? | .status] | if length==0 then "no-agents" else (if index("online") then "online" else .[0] end) end' <<<"$resp" 2>/dev/null || echo unknown)"
  [ "$agent_status" = "online" ] && break
  sleep 10
done
if [ "$agent_status" = "online" ]; then
  log "Fleet agent Healthy (online)"
else
  warn "agent status after 5 min: $agent_status (host may still be booting; re-run validate.sh later)"
fi

# ---------------------------------------------------------------- 7. finish
log "STEP 7/7: security configuration finished (configure.sh sets config_ready)"

echo
echo "+------------------------------------------------------------------------------+"
echo "| MANUAL STEPS REQUIRED in the Security project (no API was found)             |"
echo "+------------------------------------------------------------------------------+"
echo "  Kibana: $KBN_URL"
[ "$SETTINGS_MANUAL" = 1 ] && echo "  0. Advanced settings could not be set by API: set them manually (listed above)."
cat <<'MANUAL'
  1. AlertZero onboarding: open AlertZero in the Security navigation, keep ALL SIX
     Workers on and leave autonomy on "Manual". Keep the Elastic Managed LLM models.
  2. Alert analysis workflow: enabled through the securitySolution:alertAnalysisWorkflow*
     advanced settings above. If AlertZero says Alert Triage needs Alert Analysis,
     re-run scripts/configure-security.sh.
  3. Continuous Threat Hunt (optional): needs a default embedding endpoint and outbound
     HTTPS from Kibana to the threat feeds. Output is not guaranteed.
  4. Then run scripts/run-demo.sh. Proposed actions expire after 72 hours and Workers
     consume managed LLM tokens.
MANUAL
