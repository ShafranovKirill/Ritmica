#!/usr/bin/env bash
set -euo pipefail
dir=docs/modules/relations
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
base=${1:?missing base revision}
git cat-file -e "$base^{commit}"
git ls-tree -r --name-only "$base" -- "$dir" > "$tmp/files"
while read -r path; do
  if [[ $path == *.json ]]; then
    test -f "$path"
    git show "$base:$path" > "$tmp/${path##*/}"
  fi
done < "$tmp/files"
for owner in access audit campaigns catalog crm customers delivery identity money network operations organizations public publication reports setup spaces visit_data visits; do
  args=()
  if [[ -s "$tmp/$owner.json" ]]; then
    args=(--base "$tmp/$owner.json")
  elif grep -qx "$dir/$owner.md" "$tmp/files" || [[ -e "$tmp/$owner.json" ]]; then
    echo "Missing base manifest for $owner" >&2
    exit 1
  fi
  mix relations --registry "$owner" --check "${args[@]}"
done
mix relations --registry catalog --entity service
mix relations --registry catalog --graph
mix run --no-start scripts/relation_directories.exs
for pass in 1 2; do
  mix run --no-start scripts/relation_directories.exs --write
  git diff --exit-code -- "$dir"
  test -z "$(git ls-files --others --exclude-standard -- "$dir")"
done
