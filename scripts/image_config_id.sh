#!/usr/bin/env bash
set -euo pipefail

# With the containerd image store .Id can be an OCI index digest. Compare
# the platform config referenced by the single-image Docker archive instead.
docker save "$1" | tar -xOf - manifest.json | jq -er '
  if length != 1 then error("expected one image") else .[0].Config end
  | capture("^(?:blobs/sha256/)?(?<hash>[0-9a-f]{64})(?:\\.json)?$")
  | "sha256:" + .hash'
