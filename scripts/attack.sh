#!/usr/bin/env bash
# Runs a benign Defend-detectable simulation on host B (Security) through SSM.
# Uses /opt/bank-sec/simulate.sh when present; otherwise an inline sequence of harmless commands that
# resemble attacker tradecraft (cron persistence, base64-decoded shell, shell /dev/tcp probe to localhost,
# backup directory listing). No data is deleted or sent anywhere. Cleanup: attack.sh --cleanup
set -euo pipefail
# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
aws_init
[ -n "$HOST_B_ID" ] || die "host_b.instance_id missing in infra.json"
ssm_wait_online "$HOST_B_ID"
if [ "${1:-}" = "--cleanup" ]; then
  ssm_run "$HOST_B_ID" 'rm -f /etc/cron.d/payments-sync /tmp/.pay_sync.sh; [ -x /opt/bank-sec/simulate.sh ] && /opt/bank-sec/simulate.sh --cleanup || true' 120
  log "cleanup done"; exit 0
fi
read -r -d '' SIM <<'SH' || true
if [ -x /opt/bank-sec/simulate.sh ]; then exec /opt/bank-sec/simulate.sh; fi
set +e
echo '*/5 * * * * root /bin/true # payments-sync (simulation)' > /etc/cron.d/payments-sync
printf '#!/bin/sh\nid\nhostname\n' > /tmp/.pay_sync.sh; chmod +x /tmp/.pay_sync.sh
echo 'aWQ7IHVuYW1lIC1hCg==' | base64 -d | sh
bash -c 'exec 3<>/dev/tcp/127.0.0.1/4444' 2>/dev/null
/tmp/.pay_sync.sh
ls -la /var/backups >/dev/null
cat /etc/passwd >/dev/null
echo simulation finished
SH
log "running simulation on $HOST_B_ID"
ssm_run "$HOST_B_ID" "$SIM" 180 || die "simulation did not finish successfully (see output above)"
log "simulation completed; Elastic Defend alerts should appear within a few minutes"
