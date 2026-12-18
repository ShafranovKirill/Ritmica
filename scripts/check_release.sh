#!/usr/bin/env bash
set -euo pipefail

image=${1:?expected release image ID}
net="ritmica-check-$(openssl rand -hex 8)"
db=$net-db
web=$net-web
job=$net-job
password=$(openssl rand -hex 24)
secret=$(openssl rand -hex 48)
tmp=$(mktemp -d)

cleanup() {
  local status=$?
  set +e
  if (( status )); then
    { tail -60 "$tmp/job.log"; docker logs --tail 40 "$web"; docker logs --tail 15 "$db"; } 2>&1 |
      sed -e "s/$password/[redacted]/g" -e "s/$secret/[redacted]/g" >&2
  fi
  docker rm -fv "$web" "$job" "$db" >/dev/null 2>&1
  docker network rm "$net" >/dev/null
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

docker network create --internal "$net" >/dev/null
docker run -d --name "$db" --network "$net" -e POSTGRES_PASSWORD="$password" \
  -e POSTGRES_DB=ritmica_test postgres:17-alpine >/dev/null
timeout 45 docker exec "$db" sh -c 'until pg_isready -h 127.0.0.1 -U postgres -d ritmica_test; do sleep 1; done'
docker exec "$db" createdb -U postgres first_install

base="postgres://postgres:$password@$db:5432"
env_args=(--network "$net" -e PHX_HOST=example.test -e SECRET_KEY_BASE="$secret"
          -e RITMICA_PERMANENT_ADDRESS_MODE=wildcard)
evaluate() {
  echo "Checking $1: $2"
  timeout 180 docker run --name "$job" --rm "${env_args[@]}" -e DATABASE_URL="$base/$1" \
    -e PHX_SERVER=false "${4:-$image}" eval "$3" >"$tmp/job.log" 2>&1
}

evaluate ritmica_test 'previous platform schema' '
  Application.load(:ritmica)
  {:ok, _, _} = Ecto.Migrator.with_repo(Ritmica.Repo, fn repo ->
    Ecto.Migrator.run(repo, :up, to: 20261218110000)
    [[nil]] = repo.query!("SELECT to_regclass($1)", ["public.media_assets"]).rows
  end)'
evaluate ritmica_test 'upgrade' 'Ritmica.Release.migrate()'
evaluate ritmica_test 'repeat and verify' '
  Ritmica.Release.migrate()
  {:ok, _, _} = Ecto.Migrator.with_repo(Ritmica.Repo, fn repo ->
    [] = Enum.reject(Ecto.Migrator.migrations(repo), &(elem(&1, 0) == :up))
    repo.query!("SELECT id FROM public.media_assets LIMIT 0")
  end)'
evaluate first_install 'empty database and two studios' "
  Ritmica.Release.migrate()
  $(cat scripts/verify_first_install.exs)
  Ritmica.Release.migrate()
  [_, _] = Ritmica.Release.studio_migrations()"
if [[ -n "${2:-}" ]]; then
  evaluate first_install 'previous release reads upgraded studios' '
    Application.load(:ritmica)
    Application.put_env(:ritmica, Oban, Keyword.merge(Application.fetch_env!(:ritmica, Oban), queues: false, plugins: false))
    {:ok, _} = Application.ensure_all_started(:ritmica)
    :ok = Ritmica.readiness()
    [_, _] = routes = Ritmica.Release.studio_migrations()
    Enum.each(routes, fn [org, "studio", version, _, nil] ->
      true = Ritmica.OrganizationMigrator.target() >= version
      {:ok, "Main"} = Ritmica.OrganizationStorage.for_organization(org, fn context ->
        prefix = Ritmica.OrganizationStorage.prefix(context)
        [["Main"]] = Ritmica.Repo.query!("SELECT name FROM #{prefix}.branches WHERE id = 1").rows
        {:ok, "Main"}
      end)
    end)' "$2"
fi
evaluate ritmica_test 'ImageMagick and libvips' '
  {:ok, _} = Application.ensure_all_started(:vix)
  {jpeg, 0} = System.cmd("convert", ["-size", "4x3", "xc:red", "jpeg:-"])
  {:ok, {photo, _}} = Vix.Vips.Operation.jpegload_buffer(jpeg)
  {:ok, png} = Vix.Vips.Image.write_to_buffer(photo, ".png")
  true = byte_size(png) > 0'

docker run -d --name "$web" "${env_args[@]}" -e DATABASE_URL="$base/ritmica_test" "$image" >/dev/null
test "$(docker exec "$web" id -u)" = 65532
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$web")
http() {
  curl --noproxy '*' -s --max-time 3 -H 'Host: example.test' -o "$tmp/body" -w '%{http_code}' "http://$ip:4000/$1"
}
deadline=$((SECONDS + 45))
until [[ $(http health/ready) == 200 ]] && jq -e '.status == "ready"' "$tmp/body" >/dev/null; do
  if (( SECONDS >= deadline )) || [[ $(docker inspect -f '{{.State.Running}}' "$web") != true ]]; then
    echo "Release did not become ready" >&2
    exit 1
  fi
  sleep 1
done
test "$(http work-assets/vendor/cally.js)" = 200
cmp priv/static/vendor/cally.js "$tmp/body"
echo "Release ready, static asset matches"
