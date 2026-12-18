#!/usr/bin/env bash
set -euo pipefail

otp=$(awk '$1 == "erlang" {print $2}' .tool-versions)
elixir=$(awk '$1 == "elixir" {print $2}' .tool-versions)
[[ -n "$otp" && "$elixir" == *-otp-${otp%%.*} ]] || {
  echo "Incompatible .tool-versions: Elixir $elixir, OTP $otp" >&2
  exit 1
}

for stage in demo build; do
  image=$(awk -v stage="$stage" '$1 == "FROM" && $3 == "AS" && $4 == stage {print $2}' Dockerfile)
  [[ "$image" == "hexpm/elixir:${elixir%-otp-*}-erlang-$otp-"* ]] || {
    echo "$stage: expected Elixir $elixir and OTP $otp, got $image" >&2
    exit 1
  }
done
