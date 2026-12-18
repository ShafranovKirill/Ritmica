#!/usr/bin/env bash
set -euo pipefail
cd /app

[[ "${MIX_ENV:-}" == dev && "${POSTGRES_HOST:-}" == postgres && "${POSTGRES_DB:-}" == ritmica_demo ]]
[[ "${RITMICA_S3_ENDPOINT:-}" == http://storage:8333 && "${RITMICA_S3_BUCKET:-}" == ritmica-demo-media ]]

# Compose mounts the same local-only credentials into SeaweedFS and the app.
storage_config=/run/secrets/ritmica_s3_identity
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
AWS_ACCESS_KEY_ID="$(sed -n 's/.*"accessKey":[[:space:]]*"\([^"]*\)".*/\1/p' "$storage_config")"
AWS_SECRET_ACCESS_KEY="$(sed -n 's/.*"secretKey":[[:space:]]*"\([^"]*\)".*/\1/p' "$storage_config")"
[[ -n "$AWS_ACCESS_KEY_ID" && -n "$AWS_SECRET_ACCESS_KEY" ]]

rm -f /tmp/ritmica-demo-ready
mkdir -p tmp/demo-mail
mix ecto.create
mix run --no-start --no-compile -e "Ritmica.Release.migrate()"
mix run --no-start --no-compile -e '
Application.ensure_all_started(:inets)
Application.ensure_all_started(:ssl)

:ok =
  Enum.reduce_while(1..20, {:error, :storage_unavailable}, fn _, _ ->
    case Ritmica.Media.S3.ensure_bucket() do
      :ok -> {:halt, :ok}
      error -> Process.sleep(1000); {:cont, error}
    end
  end)
'
exec mix run --no-start --no-compile --no-halt scripts/demo.exs
