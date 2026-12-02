#!/usr/bin/env bash
# Pulls the current host A bundle and environment file from S3 (written by terraform apply) onto the live host
# and rebuilds the changed containers, so config/host-a changes reach the running demo without recreating the host.
# Restarting the banking services resets the in-memory payments fault: re-run trigger-incidents.sh start afterwards,
# or name only the services that changed (for example loadgen) to leave the others, and the fault, running.
# Usage: refresh-host-a.sh [SERVICE...]
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
DIR="${BANKING_DIR:-/opt/bank}"
for svc in "$@"; do [[ "$svc" =~ ^[a-z0-9-]+$ ]] || die "invalid service name: $svc"; done
SERVICES="$*"; NODEPS=""; [ -z "$SERVICES" ] || NODEPS="--no-deps"   # named services only: do not touch their dependencies
aws_init
[ -n "$HOST_A_ID" ] || die "host_a.instance_id missing in infra.json"
[ -n "$S3_BUCKET" ] || die "s3_bucket missing in infra.json"
ssm_wait_online "$HOST_A_ID"
log "refreshing host A from s3://$S3_BUCKET (build can take a few minutes)"
ssm_run "$HOST_A_ID" "set -e
aws s3 cp --region $AWS_REGION_D s3://$S3_BUCKET/host-a-bundle.zip /tmp/host-a-bundle.zip
unzip -o -q /tmp/host-a-bundle.zip -d $DIR && rm -f /tmp/host-a-bundle.zip
aws s3 cp --region $AWS_REGION_D s3://$S3_BUCKET/host-a.env $DIR/.env && chmod 600 $DIR/.env
cd $DIR && docker compose up -d --build --remove-orphans $NODEPS $SERVICES 2>&1 | tail -25
docker compose ps --format '{{.Name}} {{.Status}}'" 900 || die "refresh failed on host A (see output above)"
log "host A refreshed at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
