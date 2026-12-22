#!/usr/bin/env bash
# Generate the reference schema from migrations, never from an existing database.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:---write}
case "$mode" in
  --write|--check) ;;
  *) echo "Usage: $0 [--write|--check]" >&2; exit 2 ;;
esac

dest=docs/engineering/database
tmp=$(mktemp -d)
container=
cleanup() {
  if [[ -n "$container" ]]; then docker stop "$container" >/dev/null || true; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

version=1.97.0
if ! command -v tbls >/dev/null || [[ $(tbls version) != "$version" ]]; then
  [[ $(uname -sm) == 'Linux x86_64' ]] || { echo "Install tbls $version" >&2; exit 1; }
  archive="tbls_v${version}_linux_amd64.tar.gz"
  digest=43c81f408495d9b626d0265a6ebb57c6d1c4a5e072d3eecc3e88825cc6c64e9a
  curl -fsSL --retry 3 "https://github.com/k1LoW/tbls/releases/download/v$version/$archive" -o "$tmp/$archive"
  echo "$digest  $tmp/$archive" | sha256sum --check
  tar -xzf "$tmp/$archive" -C "$tmp" tbls
  export PATH="$tmp:$PATH"
fi

export MIX_ENV=test POSTGRES_HOST=127.0.0.1 POSTGRES_DB=ritmica_test POSTGRES_USER=postgres
export POSTGRES_PASSWORD
POSTGRES_PASSWORD=$(openssl rand -hex 18)
container=$(docker run --rm -d --tmpfs /var/lib/postgresql/data -p 127.0.0.1::5432 \
  -e POSTGRES_DB -e POSTGRES_USER -e POSTGRES_PASSWORD postgres:17-alpine)
for _ in {1..60}; do
  if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres -d ritmica_test >/dev/null; then break; fi
  sleep 1
done
docker exec "$container" pg_isready -h 127.0.0.1 -U postgres -d ritmica_test
export POSTGRES_PORT
POSTGRES_PORT=$(docker port "$container" 5432/tcp)
[[ $POSTGRES_PORT =~ ^127\.0\.0\.1:[0-9]+$ ]]
POSTGRES_PORT=${POSTGRES_PORT##*:}

mix run --no-start -e 'Logger.configure(level: :warning); Ritmica.Release.migrate()'
TBLS_TEST_PORT="$POSTGRES_PORT" mix run --no-compile scripts/db_diagram.exs "$tmp"
for file in schema.js diagrams.md; do
  if [[ "$mode" == --check ]]; then
    cmp "$dest/$file" "$tmp/$file" || {
      echo "Database documentation differs. Run scripts/db_diagram.sh and review the diff." >&2
      exit 1
    }
  else
    install -m 644 "$tmp/$file" "$dest/$file"
  fi
done
