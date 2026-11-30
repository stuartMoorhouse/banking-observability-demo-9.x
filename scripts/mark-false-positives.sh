#!/usr/bin/env bash
# Tags (False Positive) and closes (reason false_positive) open Security alerts of the groups listed in
# config/security/false-positive-actions.json "selected_groups" (each group has a "kql" string), so Rule Tuning
# has input. Without that file, falls back to labels.fp_group admin-scripts and backup-jobs.
# Idempotent: only open alerts are selected.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
use_project sec
CFG="$CONFIG_DIR/security/false-positive-actions.json"
SCANNER_IP="${SCANNER_IP:-198.51.100.77}"
to_lucene() { sed -E -e 's/ and / AND /g' -e 's/ or / OR /g' -e 's/ not / NOT /g' -e "s/__SCANNER_IP__/$SCANNER_IP/g" <<<"$1"; }

declare -a NAMES=() QUERIES=()
if [ -s "$CFG" ]; then
  while read -r g; do
    kql="$(jq -r --arg g "$g" '.groups[$g].kql // empty' "$CFG")"
    [ -n "$kql" ] || { warn "group $g has no kql; skipping"; continue; }
    NAMES+=("$g"); QUERIES+=("$(to_lucene "$kql")")
  done < <(jq -r '.selected_groups[]?' "$CFG")
else
  warn "config/security/false-positive-actions.json missing; using label fallback"
  NAMES=(admin-scripts backup-jobs)
  QUERIES=('labels.fp_group:"admin-scripts"' 'labels.fp_group:"backup-jobs"')
fi

total=0
for i in "${!NAMES[@]}"; do
  g="${NAMES[$i]}"; lucene="${QUERIES[$i]}"
  body="$(jq -cn --arg q "$lucene" '{size:1000,_source:false,query:{bool:{filter:[{term:{"kibana.alert.workflow_status":"open"}},{query_string:{query:$q}}]}}}')"
  resp="$(kb_post /api/detection_engine/signals/search "$body")" || die "alert search failed for group $g"
  ids="$(jq -c '[.hits.hits[]._id]' <<<"$resp")"; n="$(jq length <<<"$ids")"
  log "group $g: $n open alert(s)"
  [ "$n" -gt 0 ] || continue
  for off in $(seq 0 500 $((n - 1))); do
    chunk="$(jq -c --argjson o "$off" '.[$o:$o+500]' <<<"$ids")"
    kb_post /api/detection_engine/signals/tags "$(jq -c '{ids:., tags:{tags_to_add:["False Positive"], tags_to_remove:[]}}' <<<"$chunk")" >/dev/null || die "tagging failed for $g"
    kb_post /api/detection_engine/signals/status "$(jq -c '{signal_ids:., status:"closed", reason:"false_positive"}' <<<"$chunk")" >/dev/null || die "closing failed for $g"
  done
  total=$((total + n))
done
log "done: $total alert(s) marked as false positives"
[ "$total" -gt 0 ] || warn "nothing marked; already done or no alerts yet for the selected groups"
