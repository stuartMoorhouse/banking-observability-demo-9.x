#!/usr/bin/env bash
# Creates or updates the custom detection rules in config/security/custom-rules/*.json on the Security project.
# Idempotent: rules are keyed by rule_id (PUT if present, POST if not).
# Usage: deploy-custom-rules.sh [--only FILE_PREFIX]   (e.g. --only 01 to deploy a single rule)
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ONLY=""
[ "${1:-}" = "--only" ] && ONLY="${2:?--only needs a file prefix}"

use_project sec
wait_for_kibana 120
fail=0
for f in "$CONFIG_DIR"/security/custom-rules/${ONLY}*.json; do
  [ -e "$f" ] || die "no rule files match '${ONLY}*' in config/security/custom-rules/"
  body="$(strip_underscore < "$f")"
  rid="$(jq -r .rule_id <<<"$body")"
  if kb_get "/api/detection_engine/rules?rule_id=$rid" >/dev/null 2>&1; then
    verb=PUT; resp="$(kb_put /api/detection_engine/rules "$body" 2>"$_LIB_TMP/err")" || resp=""
  else
    verb=POST; resp="$(kb_post /api/detection_engine/rules "$body" 2>"$_LIB_TMP/err")" || resp=""
  fi
  if [ -z "$resp" ]; then
    cat "$_LIB_TMP/err" >&2; warn "FAILED ($verb): $rid"; fail=1; continue
  fi
  log "$verb ok: $(jq -r '.name + " [" + .type + ", enabled=" + (.enabled|tostring) + "]"' <<<"$resp")"
done
[ "$fail" -eq 0 ] || die "one or more rules failed; see errors above"
