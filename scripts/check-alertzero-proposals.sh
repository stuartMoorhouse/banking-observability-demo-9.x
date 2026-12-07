#!/usr/bin/env bash
# Reports what AlertZero has proposed on the Security project, and whether any proposal changes a detection rule
# (the Rule Tuning Worker). Read-only: reads the proposal store and the alerts index.
# Rule Tuning learns from alerts analysts closed as False Positive (mark-false-positives.sh) and runs when you start
# it: Workflows > View > Managed (advanced setting Show managed workflows) > Rule Tuning > Run. There is no API for that step.
# Usage: check-alertzero-proposals.sh [--require]   (--require exits 1 when no tuning proposal exists yet)
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
REQUIRE=0; [ "${1:-}" = "--require" ] && REQUIRE=1
use_project sec

fp="$(es_post "/.alerts-security.alerts-default/_search" '{"size":0,"query":{"term":{"kibana.alert.workflow_tags":"False Positive"}},"aggs":{"r":{"terms":{"field":"kibana.alert.rule.name","size":10}}}}' 2>/dev/null \
  | jq -r '[.aggregations.r.buckets[]? | "\(.key) (\(.doc_count))"] | if length==0 then "none" else join("; ") end' || echo unknown)"
echo "Alerts marked False Positive, by rule: $fp"

resp="$(es_post "/.kibana-proposals-*/_search" '{"size":200,"sort":[{"createdAt":"desc"}]}' 2>/dev/null)" \
  || { echo "Proposal store not found: AlertZero has not produced any proposals on this project yet."; exit $((REQUIRE)); }
docs="$(jq -c '[.hits.hits[]._source | {status, category, worker:((.createdBy.fullName // .createdBy // "unknown")|tostring), wf:(.actionWorkflowId // ""), title, comment:(.comment // ""), expires:(.expiresAt // "")}]' <<<"$resp")"

echo "Proposals (all statuses):"
jq -r 'group_by([.worker,.category,.status]) | map("  \(length)\t\(.[0].worker) / \(.[0].category // "?") / \(.[0].status)") | .[]' <<<"$docs"

tuning="$(jq -c '[.[] | select(.status=="pending") | select((.worker|test("tuning";"i")) or .category=="configure" or (.wf|test("exception|tuning|rule-";"i")))]' <<<"$docs")"
n="$(jq length <<<"$tuning")"
echo
if [ "$n" -gt 0 ]; then
  echo "Rule changes proposed by AlertZero (pending your approval in Proposed actions > Configure): $n"
  jq -r '.[] | "  - \(.title)\n    \(.comment[0:300])\n    expires \(.expires)"' <<<"$tuning"
else
  echo "No rule-change proposal yet."
  echo "Next: Workflows > View > Managed > Rule Tuning > Run (turn on Show managed workflows first), after marking false positives."
  echo "Output is LLM-driven; if it is empty, run the Worker once more."
  [ "$REQUIRE" = 1 ] && exit 1
fi
exit 0
