#!/usr/bin/env bash
# Verify EC_API_KEY is set and valid against the Elastic Cloud API.
set -uo pipefail

if [ -z "${EC_API_KEY:-}" ]; then
  echo "ERROR: EC_API_KEY is not set." >&2
  code=000
else
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: ApiKey $EC_API_KEY" https://api.elastic-cloud.com/api/v1/deployments)
fi

if [ "$code" != "200" ]; then
  echo "ERROR: Elastic Cloud API key check failed (HTTP $code)." >&2
  echo "Create a new key at https://cloud.elastic.co/account/keys (Cloud API key with Admin role)," >&2
  echo "then run: export EC_API_KEY=<new key>" >&2
  exit 1
fi
echo "EC_API_KEY OK"
