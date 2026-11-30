#!/usr/bin/env bash
# Shared helpers. Source this file; do not execute it.
#
# shared/infra.json (written by the infrastructure step):
#   {region, observability:{project_id,elasticsearch_url,kibana_url,fleet_url,username,password,agent_policy_id},
#    security:{same keys}, host_a:{instance_id,private_ip,public_ip}, host_b:{...}, s3_bucket}
# shared/env.json holds flags: infra_ready, config_ready, demo_executed, elasticsearch_url, kibana_url.
# Credentials are passed to curl through mode-600 temp config files and are never printed.

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPTS_DIR/.." && pwd)"
INFRA_JSON="$ROOT_DIR/shared/infra.json"
ENV_JSON="$ROOT_DIR/shared/env.json"
CONFIG_DIR="$ROOT_DIR/config"
RESULTS_DIR="$ROOT_DIR/results"

_LIB_TMP="$(mktemp -d)"
_lib_cleanup() { rm -rf "$_LIB_TMP"; }
trap _lib_cleanup EXIT
CURL_CFG=""

log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
warn() { printf '[%s] WARN: %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date +%H:%M:%S)" "$*" >&2; exit 1; }

require_cmd() { local c; for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "required command not found: $c"; done; }

# _ij JQ_PATH: read a string from infra.json (empty when absent).
_ij() { jq -r "$1 // empty" "$INFRA_JSON"; }

# load_infra: validate infra.json and export region and host/instance values.
load_infra() {
  require_cmd jq curl
  [ -s "$INFRA_JSON" ] || die "$INFRA_JSON not found. Run the infrastructure apply first (see docs/runbook.md)."
  jq -e . "$INFRA_JSON" >/dev/null 2>&1 || die "$INFRA_JSON is not valid JSON"
  AWS_REGION_D="$(_ij .region)"; AWS_REGION_D="${AWS_REGION_D:-us-east-1}"
  HOST_A_ID="$(_ij .host_a.instance_id)"
  HOST_B_ID="$(_ij .host_b.instance_id)"
  S3_BUCKET="$(_ij .s3_bucket)"
  export AWS_REGION_D HOST_A_ID HOST_B_ID S3_BUCKET
}

# use_project obs|sec: select a project. Sets ES_URL KBN_URL FLEET_URL POLICY_ID PROJECT_KEY and a
# mode-600 curl config holding the credentials. Call again to switch projects.
use_project() {
  local key="$1" k u p
  case "$key" in obs) k=observability ;; sec) k=security ;; *) die "use_project: obs|sec" ;; esac
  load_infra
  ES_URL="$(_ij ".$k.elasticsearch_url")"; ES_URL="${ES_URL%/}"
  KBN_URL="$(_ij ".$k.kibana_url")";       KBN_URL="${KBN_URL%/}"
  FLEET_URL="$(_ij ".$k.fleet_url")"
  POLICY_ID="$(_ij ".$k.agent_policy_id")"
  u="$(_ij ".$k.username")"; p="$(_ij ".$k.password")"
  [ -n "$ES_URL" ]  || die "$k.elasticsearch_url empty in infra.json"
  [ -n "$KBN_URL" ] || die "$k.kibana_url empty in infra.json"
  [ -n "$u" ] && [ -n "$p" ] || die "$k.username/password missing in infra.json"
  CURL_CFG="$_LIB_TMP/curl-$key.cfg"
  ( umask 077; : > "$CURL_CFG" )
  u="${u//\\/\\\\}:${p//\\/\\\\}"; u="${u//\"/\\\"}"
  printf 'user = "%s"\n' "$u" >> "$CURL_CFG"
  chmod 600 "$CURL_CFG"
  PROJECT_KEY="$key"
  export ES_URL KBN_URL FLEET_URL POLICY_ID PROJECT_KEY
}

# _http METHOD URL [BODY]: body on stdout; on non-2xx prints status and body to stderr and returns 1.
_http() {
  local method="$1" url="$2" body="${3:-}" out code rc=0
  [ -n "$CURL_CFG" ] || die "call use_project first"
  out="$_LIB_TMP/resp.$$.$RANDOM"
  local args=(-sS -K "$CURL_CFG" -X "$method" -o "$out" -w '%{http_code}'
              -H 'kbn-xsrf: true' -H 'x-elastic-internal-origin: kibana'
              -H 'Content-Type: application/json' --max-time "${HTTP_MAX_TIME:-120}")
  if [ -n "$body" ]; then
    code="$(printf '%s' "$body" | curl "${args[@]}" --data-binary @- "$url")" || rc=$?
  else
    code="$(curl "${args[@]}" "$url")" || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    rm -f "$out"
    echo "ERROR: cannot reach $url (curl exit $rc). Check that the project is up and infra.json URLs are correct." >&2
    return 1
  fi
  if [[ ! "$code" =~ ^2 ]]; then
    echo "ERROR: $method $url -> HTTP $code" >&2
    head -c 2000 "$out" >&2; echo >&2
    rm -f "$out"
    return 1
  fi
  cat "$out"; rm -f "$out"
}

kb_get()    { _http GET    "$KBN_URL$1"; }
kb_post()   { _http POST   "$KBN_URL$1" "${2:-{\}}"; }
kb_put()    { _http PUT    "$KBN_URL$1" "${2:-{\}}"; }
kb_delete() { _http DELETE "$KBN_URL$1"; }
es_get()    { _http GET    "$ES_URL$1"; }
es_post()   { _http POST   "$ES_URL$1" "${2:-{\}}"; }
kb_curl()   { curl -sS -K "$CURL_CFG" -H 'kbn-xsrf: true' -H 'x-elastic-internal-origin: kibana' "$@"; }
es_curl()   { curl -sS -K "$CURL_CFG" "$@"; }

# strip_underscore: stdin JSON -> stdout JSON without keys that start with "_" (documentation-only).
strip_underscore() {
  jq -c 'walk(if type=="object" then with_entries(select(.key | startswith("_") | not)) else . end)'
}

# retry N SLEEP cmd...: run until success.
retry() {
  local n="$1" s="$2" i; shift 2
  for i in $(seq 1 "$n"); do
    "$@" && return 0
    [ "$i" -lt "$n" ] && sleep "$s"
  done
  return 1
}

wait_for_kibana() {
  local timeout="${1:-300}" waited=0 c
  log "waiting for Kibana at $KBN_URL (up to ${timeout}s)"
  while [ "$waited" -lt "$timeout" ]; do
    c="$(curl -sS -K "$CURL_CFG" -o /dev/null -w '%{http_code}' --max-time 15 "$KBN_URL/api/status" 2>/dev/null || true)"
    [ "$c" = 200 ] && { log "Kibana is reachable"; return 0; }
    sleep 10; waited=$((waited + 10))
  done
  die "Kibana not reachable at $KBN_URL after ${timeout}s"
}

# update_env_flag KEY VALUE: VALUE parsed as JSON when valid (true/false/number), else stored as string.
update_env_flag() {
  local key="$1" val="$2" tmp
  mkdir -p "$(dirname "$ENV_JSON")"
  [ -s "$ENV_JSON" ] || echo '{}' > "$ENV_JSON"
  tmp="$(mktemp)"
  if printf '%s' "$val" | jq -e . >/dev/null 2>&1; then
    jq --arg k "$key" --argjson v "$val" '.[$k]=$v' "$ENV_JSON" > "$tmp"
  else
    jq --arg k "$key" --arg v "$val" '.[$k]=$v' "$ENV_JSON" > "$tmp"
  fi
  mv "$tmp" "$ENV_JSON"
}

need_config() { [ -s "$CONFIG_DIR/$1" ] || die "missing config/$1 (expected from the config step)"; }

# ---- AWS / SSM helpers -------------------------------------------------------------------------
aws_init() {
  require_cmd aws
  load_infra
  AWS_PROFILE_D="${AWS_PROFILE:-company}"
  AWS=(aws --profile "$AWS_PROFILE_D" --region "$AWS_REGION_D")
  local acct
  acct="$("${AWS[@]}" sts get-caller-identity --query Account --output text 2>/dev/null)" \
    || die "aws sts get-caller-identity failed (profile $AWS_PROFILE_D). Log in and unset AWS_ACCESS_KEY_ID etc."
  [ "$acct" = "461485115270" ] || die "wrong AWS account $acct; expected 461485115270 (profile company)"
}

# ssm_wait_online INSTANCE_ID
ssm_wait_online() {
  local id="$1" ping i
  [ -n "$id" ] || die "instance id empty in infra.json"
  for i in $(seq 1 18); do
    ping="$("${AWS[@]}" ssm describe-instance-information --filters "Key=InstanceIds,Values=$id" \
            --query 'InstanceInformationList[0].PingStatus' --output text 2>/dev/null || echo None)"
    [ "$ping" = "Online" ] && return 0
    log "  SSM status of $id: $ping; retry in 10s ($i/18)"; sleep 10
  done
  die "instance $id is not SSM-online after 3 minutes; check user-data and the instance profile"
}

# ssm_run INSTANCE_ID "shell command" [timeout_s]: runs as root, prints output to stderr, returns 0 on Success.
ssm_run() {
  local id="$1" cmd="$2" tmo="${3:-300}" cid status="Pending" i params err
  params="$(jq -cn --arg c "$cmd" '{commands:[$c]}')"
  cid="$("${AWS[@]}" ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
        --parameters "$params" --query 'Command.CommandId' --output text)" || die "ssm send-command failed"
  for i in $(seq 1 $((tmo / 5))); do
    sleep 3
    status="$("${AWS[@]}" ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query Status --output text 2>/dev/null || echo Pending)"
    case "$status" in Success|Failed|Cancelled|TimedOut|Cancelling) break ;; esac
    sleep 2
  done
  "${AWS[@]}" ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query StandardOutputContent --output text >&2 || true
  err="$("${AWS[@]}" ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query StandardErrorContent --output text 2>/dev/null || true)"
  if [ -n "$err" ] && [ "$err" != "None" ]; then printf '%s\n' "$err" >&2; fi
  [ "$status" = "Success" ]
}
