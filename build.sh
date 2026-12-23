#!/usr/bin/env bash

# Usage: build.sh [makepkg|manifest|ai-sandbox]...
#
#   makepkg     build the makepkg image for a single architecture (ARCH=amd64|arm64, defaults to the host's)
#   manifest    combine the pushed single-architecture images into the multi-platform image (default branch only)
#   ai-sandbox  build the ai-sandbox image (amd64 only) on top of the makepkg image
#
# Without arguments makepkg and ai-sandbox are built locally.

set -euo pipefail

repo_name="ghcr.io/pschichtel/makepkg"
architectures=(amd64 arm64)

case "${ARCH:-$(uname -m)}" in
  amd64|x86_64) arch="amd64" ;;
  arm64|aarch64) arch="arm64" ;;
  *) echo "unsupported architecture: ${ARCH:-$(uname -m)}" >&2; exit 1 ;;
esac

is_default_branch() {
  [ -n "${GITHUB_DEFAULT_BRANCH:-}" ] && [ "${GITHUB_REF:-}" = "refs/heads/${GITHUB_DEFAULT_BRANCH}" ]
}

build_makepkg() {
  local image="$repo_name:latest-$arch"
  # TARGETARCH is passed explicitly, because podman (seen with 6.2.1) otherwise uses the host's architecture to decide
  # which stages are needed and then fails to cross-build.
  podman build --pull=always --platform "linux/$arch" --build-arg "TARGETARCH=$arch" --iidfile "makepkg.iid" -t "$image" .
  if is_default_branch
  then
    podman push "$(< "makepkg.iid")" "docker://$image"
  fi
}

push_manifest() {
  if ! is_default_branch
  then
    echo "not on the default branch, nothing to publish" >&2
    return
  fi

  local manifest="$repo_name:latest" a version major_version tag
  podman manifest rm "$manifest" 2>/dev/null || true
  podman manifest create "$manifest"
  for a in "${architectures[@]}"
  do
    podman manifest add "$manifest" "docker://$repo_name:latest-$a"
  done

  version="$(podman run --rm --pull=always --platform "linux/$arch" "$repo_name:latest-$arch" yay --version | cut -d' ' -f2)"
  major_version="$(echo "$version" | cut -d'.' -f1)"
  for tag in "$version" "$major_version" latest
  do
    podman manifest push --all "$manifest" "docker://$repo_name:$tag"
  done
}

build_ai_sandbox() {
  local base_image="$repo_name:latest-amd64"
  if [ "$arch" != "amd64" ]
  then
    echo "the ai-sandbox image is only supported on amd64, skipping" >&2
    return
  fi
  if is_default_branch
  then
    podman pull "$base_image"
  elif ! podman image exists "$base_image"
  then
    build_makepkg
  fi

  local_makepkg="$repo_name@$(podman inspect --format '{{.Digest}}' "$base_image")"
  sandbox_repo_name="ghcr.io/pschichtel/ai-sandbox"
  sandbox_tmp_image_name="$sandbox_repo_name:latest"

  podman build --iidfile ai-sandbox.iid --build-arg "BASE_IMAGE=$local_makepkg" -t "$sandbox_tmp_image_name" -f Dockerfile.ai-sandbox .
  if is_default_branch
  then
    sandbox_version="$(podman run --rm "$sandbox_tmp_image_name" yay --version | cut -d' ' -f2)"
    sandbox_major_version="$(echo "$sandbox_version" | cut -d'.' -f1)"
    podman push "$(< "ai-sandbox.iid")" "docker://$sandbox_tmp_image_name"
    podman push "$(< "ai-sandbox.iid")" "docker://$sandbox_repo_name:$sandbox_version"
    podman push "$(< "ai-sandbox.iid")" "docker://$sandbox_repo_name:$sandbox_major_version"
  fi
}

if [ "$#" -eq 0 ]
then
  set -- makepkg ai-sandbox
fi

for target in "$@"
do
  case "$target" in
    makepkg) build_makepkg ;;
    manifest) push_manifest ;;
    ai-sandbox) build_ai_sandbox ;;
    *) echo "unknown target: $target" >&2; exit 1 ;;
  esac
done
