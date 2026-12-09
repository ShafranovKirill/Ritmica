#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p tmp/demo-mail
exec 9>tmp/demo.lock
flock -n 9 || { echo "Демо уже запущено в этой рабочей папке." >&2; exit 1; }

container=ritmica-demo-postgres
if ! docker container inspect "$container" >/dev/null 2>&1; then
  docker run -d --name "$container" -p 127.0.0.1::5432 \
    -v ritmica-demo-data:/var/lib/postgresql/data \
    -e POSTGRES_PASSWORD=postgres postgres:17-alpine >/dev/null
else
  docker start "$container" >/dev/null
fi

export MIX_ENV=dev POSTGRES_HOST=127.0.0.1 POSTGRES_DB=ritmica_demo
export POSTGRES_USER=postgres POSTGRES_PASSWORD=postgres
binding=$(docker port "$container" 5432/tcp)
[[ "$binding" == 127.0.0.1:* ]]
export POSTGRES_PORT="${binding##*:}"
for ((i=0; i<60; i++)); do
  if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres >/dev/null; then break; fi
  sleep 1
done
docker exec "$container" pg_isready -h 127.0.0.1 -U postgres
mix deps.loadpaths || mix deps.get --check-locked
mix ecto.create
mix run --no-start -e "Ritmica.Release.migrate()"
exec mix run --no-start --no-halt scripts/demo.exs
