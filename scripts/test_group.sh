#!/usr/bin/env bash
set -euo pipefail

group="${1:?Usage: scripts/test_group.sh GROUP [EXPECTED_FILE_COUNT]}"
export MIX_ENV=test
files="$(elixir scripts/test_groups.exs files "$group")"
mapfile -t paths <<< "$files"
if [[ -z "$files" || "${#paths[@]}" != "${2:-${#paths[@]}}" ]]; then
  echo "Unexpected test file count for $group" >&2
  exit 1
fi

export RITMICA_BROWSER=0
if [[ "$group" == browser ]]; then
  export RITMICA_BROWSER=1
fi

report="$(mktemp)"
trap 'rm -f "$report"' EXIT
export RITMICA_TEST_REPORT="$report"
printf 'Group: %s\nmix test --warnings-as-errors' "$group"
printf ' %q' "${paths[@]}"
printf '\n'
status=0
mix test --warnings-as-errors "${paths[@]}" || status=$?
if [[ ! -s "$report" ]]; then
  echo "Missing ExUnit report for $group" >&2
  exit 1
fi
summary="$(jq -r '"Tests: \(.total), failures: \(.failures), skipped: \(.skipped), excluded: \(.excluded)"' "$report")"
echo "$summary"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  printf '### %s (%s files)\n%s\n' "$group" "${#paths[@]}" "$summary" >> "$GITHUB_STEP_SUMMARY"
fi
jq -e '.total > 0 and .failures == 0 and .skipped == 0 and .excluded == 0' "$report" >/dev/null
exit "$status"
