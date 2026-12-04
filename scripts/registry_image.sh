#!/usr/bin/env bash
set -euo pipefail

# Print the manifest digest and its source revision. A missing tag is distinct
# from registry or credential errors, which must stop the job.
inspect_image() {
  local result
  if result="$(docker buildx imagetools inspect "$1" --format '{{json .}}' 2>&1)"; then
    jq -re '[.manifest.digest, .image.config.Labels["org.opencontainers.image.revision"]] | .[]' <<< "$result"
  elif [[ "$result" == *"not found"* || "$result" == *"manifest unknown"* ]]; then
    return 0
  else
    printf '%s\n' "$result" >&2
    return 1
  fi
}

publish() {
  local tag="$IMAGE:sha-$GITHUB_SHA" descriptor published_digest revision
  descriptor="$(inspect_image "$tag")"
  if [[ -z "$descriptor" ]]; then
    docker load -i image.tar.gz
    docker push "$tag"
    descriptor="$(inspect_image "$tag")"
  fi

  published_digest="$(sed -n '1p' <<< "$descriptor")"
  revision="$(sed -n '2p' <<< "$descriptor")"
  [[ "$published_digest" =~ ^sha256:[0-9a-f]{64}$ && "$revision" == "$GITHUB_SHA" ]]

  printf 'digest=%s\n' "$published_digest" >> "$GITHUB_OUTPUT"
  printf 'Source SHA %s\n\nImage %s@%s\n' "$GITHUB_SHA" "$IMAGE" "$published_digest" >> "$GITHUB_STEP_SUMMARY"
}

promote() {
  local tag="$IMAGE:$GITHUB_REF_NAME" descriptor previous actual
  git fetch --no-tags origin "$GITHUB_REF"
  if ! git merge-base --is-ancestor "$GITHUB_SHA" FETCH_HEAD; then
    printf 'Commit %s is outside the current branch history.\n' "$GITHUB_SHA"
    return
  fi

  descriptor="$(inspect_image "$tag")"
  previous="$(sed -n '2p' <<< "$descriptor")"
  if [[ -n "$previous" && "$previous" != "$GITHUB_SHA" ]] &&
    git merge-base --is-ancestor "$previous" FETCH_HEAD &&
    git merge-base --is-ancestor "$GITHUB_SHA" "$previous"; then
    printf 'The branch tag already has a newer revision %s.\n' "$previous"
    return
  fi

  docker buildx imagetools create --prefer-index=false --tag "$tag" "$IMAGE@$DIGEST"
  actual="$(inspect_image "$tag")"
  test "$(sed -n '1p' <<< "$actual")" = "$DIGEST"
}

printf '%s' "$GHCR_TOKEN" | docker login "${IMAGE%%/*}" --username "$GITHUB_ACTOR" --password-stdin
case "${1-}" in
  publish) publish ;;
  promote) promote ;;
  *) exit 2 ;;
esac
