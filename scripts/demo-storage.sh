#!/usr/bin/env bash
# Execute to initialize the demo identity or source for host-side S3 tests.
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
storage_config="$project_root/tmp/demo-s3.json"
mkdir -p "$project_root/tmp"
if [[ ! -f "$storage_config" ]]; then
  (
    umask 077
    secret=$(openssl rand -hex 32)
    cat > "$storage_config" <<JSON
{"identities":[{"name":"ritmica-demo","credentials":[{"accessKey":"ritmica-demo","secretKey":"$secret"}],"actions":["Admin","Read","Write","List"]}]}
JSON
  )
fi

export AWS_ACCESS_KEY_ID
AWS_ACCESS_KEY_ID="$(sed -n 's/.*"accessKey":[[:space:]]*"\([^"]*\)".*/\1/p' "$storage_config")"
export AWS_SECRET_ACCESS_KEY
AWS_SECRET_ACCESS_KEY="$(sed -n 's/.*"secretKey":[[:space:]]*"\([^"]*\)".*/\1/p' "$storage_config")"
[[ -n "$AWS_ACCESS_KEY_ID" && -n "$AWS_SECRET_ACCESS_KEY" ]]
export AWS_REGION=us-east-1 RITMICA_S3_BUCKET=ritmica-demo-media RITMICA_S3_VIRTUAL_HOST=false
unset AWS_SESSION_TOKEN
export RITMICA_S3_ENDPOINT="http://127.0.0.1:${RITMICA_DEMO_S3_PORT:-32771}"
export RITMICA_S3_BROWSER_ENDPOINT="$RITMICA_S3_ENDPOINT"
