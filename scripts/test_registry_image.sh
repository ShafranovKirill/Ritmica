#!/usr/bin/env bash
# Exercise the publish entry point with a fake Docker CLI. Never contact a registry.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export IMAGE=example.invalid/ritmica GITHUB_ACTOR=ci GHCR_TOKEN=fake
export GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary"
export GITHUB_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export CANDIDATE="sha256:$(printf '%064d' 1)"
export digest="sha256:$(printf '%064d' 2)"
export other="sha256:$(printf '%064d' 3)"
export trace="$tmp/calls"

docker() {
  echo "$1" >> "$trace"
  case "$1" in
    login) cat >/dev/null ;;
    load|pull) ;;
    buildx)
      if [[ $scenario == new ]] && ! grep -qx push "$trace"; then
        echo "manifest unknown" >&2
        return 1
      fi
      printf '{"manifest":{"digest":"%s"},"image":{"config":{"Labels":{"org.opencontainers.image.revision":"%s"}}}}\n' "$digest" "$GITHUB_SHA"
      ;;
    image|save)
      local id=$CANDIDATE revision=$GITHUB_SHA
      case "${!#}" in
        "$IMAGE:sha-$GITHUB_SHA")
          if [[ $scenario == bad_archive ]]; then id=$other; fi
          if [[ $scenario == bad_label ]]; then revision=wrong; fi ;;
        "$IMAGE@$digest")
          if [[ $scenario == collision ]]; then id=$other; fi ;;
        *) return 1 ;;
      esac
      if [[ $1 == image ]]; then
        echo "$revision"
      else
        local dir
        dir=$(mktemp -d)
        printf '[{"Config":"blobs/sha256/%s"}]' "${id#sha256:}" > "$dir/manifest.json"
        tar -C "$dir" -cf - manifest.json
        rm -r "$dir"
      fi ;;
    push) test "$scenario" = new ;;
    *) return 1 ;;
  esac
}
export -f docker
export scenario
for scenario in new existing bad_archive bad_label collision; do
  : > "$trace"
  : > "$GITHUB_OUTPUT"
  if bash scripts/registry_image.sh publish; then
    [[ $scenario == new || $scenario == existing ]]
    grep -qx "digest=$digest" "$GITHUB_OUTPUT"
    grep -qx pull "$trace"
  else
    [[ $scenario == bad_* || $scenario == collision ]]
    test ! -s "$GITHUB_OUTPUT"
  fi
  if [[ $scenario == new ]]; then
    grep -qx push "$trace"
  else
    test "$(grep -c '^push$' "$trace")" = 0
  fi
  echo "Passed: $scenario"
done
