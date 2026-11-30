#!/usr/bin/env bash
# Terraform `external` data source: ensure a Fleet agent policy exists and return enrollment info.
#
# NOTE: Serverless behaviour is UNVERIFIED until deploy. This logic was proven on Elastic Cloud
# Hosted. On Serverless Security projects Fleet server hosts may not be listed, or Fleet may need
# an explicit setup call; this script handles those cases with clear stderr messages and a
# Fleet URL fallback derived from the Kibana URL (".kb." -> ".fleet.").
#
# Input  (stdin JSON): kibana_url, username, password, policy_name, description (optional)
# Output (stdout JSON): {"fleet_url": "...", "enrollment_token": "...", "policy_id": "..."}
# All logging goes to stderr.
#
# Integrations (Elastic Defend, custom log files) are added to the policy later by the
# scripts/ configuration step via POST /api/fleet/package_policies. Used for both the
# Observability and Security projects.
set -euo pipefail

log() { echo "[setup-fleet-policy] $*" >&2; }
die() { log "ERROR: $*"; exit 1; }

command -v jq >/dev/null || die "jq is required"
command -v curl >/dev/null || die "curl is required"

INPUT=$(cat)
KIBANA_URL=$(jq -r '.kibana_url' <<<"$INPUT"); KIBANA_URL=${KIBANA_URL%/}
USERNAME=$(jq -r '.username' <<<"$INPUT")
PASSWORD=$(jq -r '.password' <<<"$INPUT")
POLICY_NAME=$(jq -r '.policy_name' <<<"$INPUT")
POLICY_DESC=$(jq -r '.description // "Banking demo Linux host"' <<<"$INPUT")
[ -n "$KIBANA_URL" ] && [ "$KIBANA_URL" != "null" ] || die "kibana_url missing"

# Credentials via a mode-600 curl config file (never on the command line)
CURL_CFG=$(mktemp)
chmod 600 "$CURL_CFG"
trap 'rm -f "$CURL_CFG"' EXIT
# Escape backslashes and quotes for curl config syntax
esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
printf 'user = "%s:%s"\n' "$(esc "$USERNAME")" "$(esc "$PASSWORD")" >"$CURL_CFG"

kb() { # method path [data]
  local method=$1 path=$2 data=${3:-}
  if [ -n "$data" ]; then
    curl -sS -K "$CURL_CFG" -X "$method" -H 'kbn-xsrf: true' -H 'Content-Type: application/json' \
      -d "$data" -w '\n%{http_code}' "${KIBANA_URL}${path}"
  else
    curl -sS -K "$CURL_CFG" -X "$method" -H 'kbn-xsrf: true' -w '\n%{http_code}' "${KIBANA_URL}${path}"
  fi
}
# kb_ok: prints body on 2xx, returns 1 otherwise (logs status)
kb_ok() {
  local out code body
  out=$(kb "$@" 2>/dev/null) || return 1
  code=${out##*$'\n'}; body=${out%$'\n'*}
  if [[ "$code" =~ ^2 ]]; then printf '%s' "$body"; return 0; fi
  log "$1 $2 -> HTTP $code: $(printf '%s' "$body" | head -c 300)"
  return 1
}

# 1. Wait for Kibana
log "Waiting for Kibana at $KIBANA_URL (up to 15 min)"
ready=0
for i in $(seq 1 90); do
  if curl -sS -K "$CURL_CFG" -o /dev/null -f -H 'kbn-xsrf: true' "${KIBANA_URL}/api/status" 2>/dev/null; then
    ready=1; break
  fi
  sleep 10
done
[ "$ready" = 1 ] || die "Kibana /api/status not available after 15 min"
log "Kibana is up"

# 2. Fleet setup (harmless if already done; may be absent on some deployments)
kb_ok POST /api/fleet/setup >/dev/null || log "WARN: POST /api/fleet/setup failed; continuing"

# 3. Find or create policy (idempotent)
find_policy() {
  kb_ok GET "/api/fleet/agent_policies?perPage=100&kuery=ingest-agent-policies.name:%22${POLICY_NAME}%22" 2>/dev/null \
    | jq -r --arg n "$POLICY_NAME" '[.items[]? | select(.name==$n)][0].id // empty'
}
POLICY_ID=$(find_policy || true)
if [ -z "$POLICY_ID" ]; then
  log "Creating agent policy '$POLICY_NAME'"
  BODY=$(jq -n --arg n "$POLICY_NAME" --arg d "$POLICY_DESC" '{name:$n, namespace:"default", description:$d, monitoring_enabled:["logs","metrics"]}')
  created=""
  for i in $(seq 1 12); do
    if created=$(kb_ok POST "/api/fleet/agent_policies?sys_monitoring=true" "$BODY"); then break; fi
    created=""
    # Another run may have created it meanwhile
    POLICY_ID=$(find_policy || true); [ -n "$POLICY_ID" ] && break
    log "Retrying policy creation in 15s ($i/12)"; sleep 15
  done
  [ -n "$POLICY_ID" ] || POLICY_ID=$(jq -r '.item.id // empty' <<<"${created:-null}")
fi
[ -n "$POLICY_ID" ] || die "could not find or create agent policy '$POLICY_NAME' (is Fleet available on this project?)"
log "Policy id: $POLICY_ID"

# 4. Enrollment token (poll: key creation can lag policy creation)
TOKEN=""
for i in $(seq 1 30); do
  resp=$(kb_ok GET "/api/fleet/enrollment_api_keys?perPage=100&kuery=policy_id:%22${POLICY_ID}%22" 2>/dev/null || true)
  TOKEN=$(jq -r --arg p "$POLICY_ID" '[.items[]? | select(.policy_id==$p and .active==true)][0].api_key // empty' <<<"${resp:-null}" 2>/dev/null || true)
  [ -n "$TOKEN" ] && break
  sleep 5
done
[ -n "$TOKEN" ] || die "no active enrollment key for policy $POLICY_ID after 150s"
log "Got enrollment token"

# 5. Fleet URL: default fleet server host, else first, else derive from Kibana URL (Serverless)
FLEET_URL=""
resp=$(kb_ok GET /api/fleet/fleet_server_hosts 2>/dev/null || true)
if [ -n "$resp" ]; then
  FLEET_URL=$(jq -r '([.items[]? | select(.is_default==true)][0].host_urls[0]) // (.items[0].host_urls[0]) // empty' <<<"$resp" 2>/dev/null || true)
fi
if [ -z "$FLEET_URL" ]; then
  log "WARN: no Fleet server host listed (expected on Serverless); deriving from Kibana URL"
  FLEET_URL=$(sed -E 's#^(https://[^.]+)\.kb\.#\1.fleet.#' <<<"$KIBANA_URL")
  # Serverless Kibana URLs include a port-less host; Fleet listens on 443
  if [ "$FLEET_URL" = "$KIBANA_URL" ]; then
    die "could not determine Fleet URL (no fleet_server_hosts and Kibana URL has no .kb. segment). Set it manually."
  fi
  FLEET_URL=$(sed -E 's#:443$##' <<<"$FLEET_URL")
  log "Derived Fleet URL: $FLEET_URL (UNVERIFIED; check Fleet > Settings in Kibana)"
fi
log "Fleet URL: $FLEET_URL"

jq -n --arg f "$FLEET_URL" --arg t "$TOKEN" --arg p "$POLICY_ID" \
  '{fleet_url:$f, enrollment_token:$t, policy_id:$p}'
