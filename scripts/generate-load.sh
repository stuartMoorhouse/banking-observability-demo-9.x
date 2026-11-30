#!/usr/bin/env bash
# Controls the load generator on host A through SSM.
# Usage: generate-load.sh start | stop | rps N | status      (start uses RPS env var, default 20)
# Host A runs the docker compose bundle in $BANKING_DIR (default /opt/bank, config/host-a/docker-compose.yml)
# with a "loadgen" service. A rate change writes loadgen.override.yml with the new RPS and recreates the service.
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
DIR="${BANKING_DIR:-/opt/bank}"
cmd="${1:-}"
override() { # N -> shell snippet that writes the override file and recreates loadgen
  printf "cd %s && printf 'services:\\n  loadgen:\\n    environment:\\n      RPS: \"%s\"\\n' > loadgen.override.yml && docker compose -f docker-compose.yml -f loadgen.override.yml up -d --force-recreate loadgen" "$DIR" "$1"
}
case "$cmd" in
  start)  c="$(override "${RPS:-20}")"; log "starting loadgen at ${RPS:-20} rps" ;;
  stop)   c="cd $DIR && docker compose stop loadgen"; log "stopping loadgen" ;;
  rps)    n="${2:-}"; [[ "$n" =~ ^[0-9]+$ ]] || die "usage: generate-load.sh rps N"
          c="$(override "$n")"; log "setting loadgen to $n rps" ;;
  status) c="cd $DIR && docker compose ps" ;;
  -h|--help|"") sed -n '2,5p' "$0"; exit 0 ;;
  *) die "unknown command: $cmd (start|stop|rps N|status)" ;;
esac
aws_init
[ -n "$HOST_A_ID" ] || die "host_a.instance_id missing in infra.json"
ssm_wait_online "$HOST_A_ID"
ssm_run "$HOST_A_ID" "$c" 180 || die "loadgen command failed on host A (see output above)"
log "done at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
