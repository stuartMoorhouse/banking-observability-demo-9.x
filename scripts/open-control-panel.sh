#!/usr/bin/env bash
# Opens the demo control panel on host A through an SSM port-forward and keeps the session open.
# The panel listens on 127.0.0.1:8090 on the host only; Ctrl-C closes the tunnel.
# Usage: open-control-panel.sh [LOCAL_PORT]   (default 8090)
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
LOCAL="${1:-8090}"
[[ "$LOCAL" =~ ^[0-9]+$ ]] || die "usage: open-control-panel.sh [LOCAL_PORT]"
aws_init
[ -n "$HOST_A_ID" ] || die "host_a.instance_id missing in infra.json"
require_cmd session-manager-plugin
ssm_wait_online "$HOST_A_ID"
log "control panel: http://localhost:$LOCAL  (Ctrl-C to close the tunnel)"
exec "${AWS[@]}" ssm start-session --target "$HOST_A_ID" --document-name AWS-StartPortForwardingSession \
  --parameters "portNumber=8090,localPortNumber=$LOCAL"
