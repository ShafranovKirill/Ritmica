#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p tmp/demo-mail
bash scripts/demo-storage.sh
docker volume create ritmica-demo-data >/dev/null
docker volume create ritmica-demo-media-data >/dev/null
docker compose up --build --wait --wait-timeout 300
echo "Демо готово: http://127.0.0.1:4000/admin"
booking_path="$(docker compose exec -T app cat /tmp/ritmica-demo-ready)"
if [[ -n "$booking_path" ]]; then
  echo "Sorella Space · Центр: http://127.0.0.1:4000$booking_path"
fi
