#!/usr/bin/env bash
# Detection tuning step: creates the rule exceptions in config/security/exceptions.json and attaches them to
# their rules on the Security project. Prints alert counts per rule so the effect can be shown.
# Idempotent. Usage: tune-rules.sh [--revert]   (--revert detaches and deletes the exceptions)
# Note: exceptions apply to future rule executions; existing alerts are not removed.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

REVERT=0
[ "${1:-}" = "--revert" ] && REVERT=1
use_project sec
kb_patch() { _http PATCH "$KBN_URL$1" "$2"; }
wait_for_kibana 120
need() { [ -s "$CONFIG_DIR/$1" ] || die "missing config/$1"; }
need security/exceptions.json

alert_counts() {
  es_post "/.alerts-security.alerts-default/_search" \
    '{"size":0,"query":{"bool":{"filter":[{"term":{"kibana.alert.workflow_status":"open"}},{"range":{"@timestamp":{"gte":"now-24h"}}}]}},"aggs":{"r":{"terms":{"field":"kibana.alert.rule.name","size":200}}}}' \
    | jq -r '.aggregations.r.buckets[] | "\(.doc_count)\t\(.key)"'
}

while read -r e; do
  list_id="$(jq -r .list_id <<<"$e")"
  rid="$(jq -r '.rule_id // empty' <<<"$e")"
  pname="$(jq -r '.prebuilt_name // empty' <<<"$e")"
  if [ -n "$rid" ]; then
    rule="$(kb_get "/api/detection_engine/rules?rule_id=$rid")" || die "rule $rid not found; run deploy-custom-rules.sh"
  else
    rule="$(kb_get "/api/detection_engine/rules/_find?per_page=5&filter=$(jq -rn --arg n "alert.attributes.name:\"$pname\"" '$n|@uri')" | jq -c '.data[0] // empty')"
    [ -n "$rule" ] || { warn "prebuilt rule not found: $pname"; continue; }
  fi
  rule_uuid="$(jq -r .id <<<"$rule")"; rname="$(jq -r .name <<<"$rule")"

  # Detach first, then drop any existing list with this id (makes both modes idempotent).
  kb_patch /api/detection_engine/rules "$(jq -cn --arg id "$rule_uuid" '{id:$id, exceptions_list:[]}')" >/dev/null 2>"$_LIB_TMP/err" \
    || { cat "$_LIB_TMP/err" >&2; die "could not detach exceptions from '$rname'"; }
  kb_delete "/api/exception_lists?list_id=$list_id&namespace_type=single" >/dev/null 2>&1 || true
  if [ "$REVERT" = 1 ]; then log "reverted: '$rname'"; continue; fi

  list_body="$(jq -c '{list_id, name, description, type:"detection", namespace_type:"single", tags:["Bank Demo","tuning"]}' <<<"$e")"
  list="$(kb_post /api/exception_lists "$list_body")" || die "create exception list $list_id failed"
  while read -r it; do
    kb_post /api/exception_lists/items "$(jq -c --arg l "$list_id" '{list_id:$l, item_id:(($l)+"-"+(.name|ascii_downcase|gsub("[^a-z0-9]+";"-"))), name, description:.name, type:"simple", namespace_type:"single", entries}' <<<"$it")" >/dev/null \
      || die "create exception item for $list_id failed"
  done < <(jq -c '.items[]' <<<"$e")
  kb_patch /api/detection_engine/rules "$(jq -cn --arg id "$rule_uuid" --arg lid "$(jq -r .id <<<"$list")" --arg l "$list_id" '{id:$id, exceptions_list:[{id:$lid, list_id:$l, type:"detection", namespace_type:"single"}]}')" >/dev/null 2>"$_LIB_TMP/err" \
    || { cat "$_LIB_TMP/err" >&2; die "attach exception to '$rname' failed"; }
  log "exception attached: '$rname' <- $list_id"
done < <(jq -c '.exceptions[] ' "$CONFIG_DIR/security/exceptions.json" | while read -r x; do echo "$x" | jq -c 'with_entries(select(.key|startswith("_")|not))'; done)

echo; echo "open alerts per rule, last 24h (count<TAB>rule):"; alert_counts
