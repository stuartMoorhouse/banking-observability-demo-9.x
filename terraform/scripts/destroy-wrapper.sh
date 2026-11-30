#!/usr/bin/env bash
# Safe destroy: validates the Elastic Cloud key and AWS account, then runs terraform destroy.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TF_DIR=$(cd "$HERE/.." && pwd)
EXPECTED_ACCOUNT=461485115270

"$HERE/check-ec-api-key.sh"

ACCOUNT=$(aws sts get-caller-identity --profile company --query Account --output text)
if [ "$ACCOUNT" != "$EXPECTED_ACCOUNT" ]; then
  echo "ERROR: AWS account is $ACCOUNT, expected $EXPECTED_ACCOUNT (profile company)." >&2
  exit 1
fi

cd "$TF_DIR"
terraform destroy "$@"
