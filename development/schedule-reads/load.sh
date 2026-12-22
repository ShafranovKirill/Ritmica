#!/usr/bin/env bash
set -euo pipefail
export MIX_ENV=test POSTGRES_HOST=127.0.0.1 POSTGRES_DB=ritmica_test POSTGRES_USER=postgres
export POSTGRES_PASSWORD="$(openssl rand -hex 16)" ERL_FLAGS="+S 4:4"
unset PHX_SERVER RITMICA_BROWSER
container=$(docker run --rm -d --cpus=4 --memory=2g -p 127.0.0.1::5432 -e POSTGRES_PASSWORD -e POSTGRES_DB postgres:17-alpine -c log_lock_waits=on -c deadlock_timeout=1ms)
dir=$(mktemp -d)
trap 'docker stop "$container" >/dev/null; echo "Profiles in $dir"' EXIT
export POSTGRES_PORT=$(docker port "$container" 5432/tcp | cut -d: -f2)
until docker exec "$container" pg_isready -h 127.0.0.1 -U postgres >/dev/null; do sleep 1; done
mix ecto.migrate --quiet
for i in 1 2; do
  timeout 240 mix run --no-start --no-compile development/schedule-reads/load.exs "$i" "$dir" &
  pids[$i]=$!
done
wait "${pids[1]}"
wait "${pids[2]}"
docker logs "$container" 2>&1 | python3 -c '
import re,sys,math
ms=sorted(float(m[1]) for line in sys.stdin if (m:=re.search(r"acquired .* after ([0-9.]+) ms",line)))
print("lock waits >=1ms: count, conditional p95",len(ms),ms[math.ceil(.95*len(ms))-1] if ms else None)'
python3 development/schedule-reads/profile.py "$dir"
