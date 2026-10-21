#!/bin/sh
# Create release tarballs (dist/onnxruntime-ep-neuropilot-<version>-<platform>.tar.gz)
# from CI build artifacts.
#
# Sources:
#   github (default)  Artifacts of the GitHub Actions build workflow in
#                     github-artifacts/, either as zips downloaded from the
#                     run page or as directories created by
#                     `gh run download <run-id> --dir github-artifacts`.
#                     The artifact name carries the base image; the
#                     debian:bookworm build is selected for linux-aarch64.
#   local             Packaged artifact directories left in the repo root by
#                     an `act --bind` run. NOTE: the directory name does not
#                     say which BASE_IMAGE built it, so make sure the
#                     linux-aarch64 directory comes from the debian:bookworm
#                     job, not trixie.
#
# The version is an explicit parameter (not parsed from artifact names) so a
# release can be cut from artifacts of any pipeline, tagged or not.
set -eu

# Both libraries are needed at runtime: the EP dlopen()s the op-capability one.
LIBS="libonnxruntime_providers_neuropilot.so libneuron_op_capability.so"

usage() {
  cat <<EOF
usage: $0 --version <vX.Y.Z> [options]

options:
  --version VERSION    release version, e.g. v0.1.0 (required)
  --source github|local
                       where to take the .so files from (default: github)
  --platform PLATFORM  limit to one platform; repeatable
                       (default: linux-aarch64 android-arm64-v8a)
  --artifacts-dir DIR  zip/download directory for --source github
                       (default: github-artifacts)
  --output DIR         output directory (default: dist)
  --force              overwrite existing tarballs
EOF
  exit "${1:-0}"
}

version=""
source="github"
platforms=""
artifacts_dir="github-artifacts"
output_dir="dist"
force=0

while [ $# -gt 0 ]; do
  case "$1" in
    --version) version="$2"; shift 2 ;;
    --source) source="$2"; shift 2 ;;
    --platform) platforms="$platforms $2"; shift 2 ;;
    --artifacts-dir) artifacts_dir="$2"; shift 2 ;;
    --output) output_dir="$2"; shift 2 ;;
    --force) force=1; shift ;;
    -h|--help) usage ;;
    *) echo "ERROR: unknown argument: $1" >&2; usage 1 ;;
  esac
done

[ -n "$version" ] || { echo "ERROR: --version is required" >&2; usage 1; }
case "$source" in github|local) ;; *)
  echo "ERROR: --source must be 'github' or 'local'" >&2; exit 1 ;;
esac
[ -n "$platforms" ] || platforms="linux-aarch64 android-arm64-v8a"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

# Prints the directory holding the built libraries for $1 (platform), or fails.
find_artifact_dir() {
  platform="$1"
  case "$source" in
    github)
      # Artifact names end in the base image; linux-aarch64 is built on both
      # bookworm and trixie, the release ships the bookworm (older glibc) one.
      case "$platform" in
        linux-aarch64) pattern="*-$platform-bookworm" ;;
        *) pattern="*-$platform-*" ;;
      esac
      set -- "$artifacts_dir"/$pattern.zip
      if [ -e "$1" ]; then
        [ $# -eq 1 ] || { echo "ERROR: multiple zips for $platform: $*" >&2; return 1; }
        unzip -qo "$1" -d "$tmpdir/unzip-$platform"
        printf '%s\n' "$tmpdir/unzip-$platform"
        return 0
      fi
      # No zip; try a directory from `gh run download`.
      set -- "$artifacts_dir"/$pattern/
      [ -e "$1" ] || { echo "ERROR: no $artifacts_dir/$pattern[.zip]" >&2; return 1; }
      [ $# -eq 1 ] || { echo "ERROR: multiple directories for $platform: $*" >&2; return 1; }
      printf '%s\n' "$1"
      ;;
    local)
      # An `act --bind` run leaves the packaged directory from the "Package
      # artifact" step in the repo root; the artifact upload itself is
      # skipped under act.
      set -- onnxruntime-ep-neuropilot-*-"$platform"/
      [ -e "$1" ] || { echo "ERROR: no onnxruntime-ep-neuropilot-*-$platform directory in the repo root" >&2; return 1; }
      [ $# -eq 1 ] || { echo "ERROR: multiple directories for $platform: $*" >&2; return 1; }
      printf '%s\n' "$1"
      ;;
  esac
}

# Prints the path of the single $2 (library) under $1 (directory), or fails.
find_lib() {
  search_dir="$1"
  lib="$2"
  so="$(find "$search_dir" -name "$lib")"
  [ -n "$so" ] || { echo "ERROR: no $lib under $search_dir" >&2; return 1; }
  [ "$(printf '%s\n' "$so" | wc -l)" -eq 1 ] || {
    echo "ERROR: multiple $lib files under $search_dir:" >&2
    printf '%s\n' "$so" >&2
    return 1
  }
  printf '%s\n' "$so"
}

mkdir -p "$output_dir"
for platform in $platforms; do
  name="onnxruntime-ep-neuropilot-$version-$platform"
  tarball="$output_dir/$name.tar.gz"
  if [ -e "$tarball" ] && [ "$force" -ne 1 ]; then
    echo "ERROR: $tarball exists (use --force to overwrite)" >&2
    exit 1
  fi
  artifact_dir="$(find_artifact_dir "$platform")"
  mkdir -p "$tmpdir/stage/$name"
  for lib in $LIBS; do
    so="$(find_lib "$artifact_dir" "$lib")"
    install -m 644 "$so" "$tmpdir/stage/$name/$lib"
  done
  # --owner/--group=0 strips the local unix user from the archive.
  tar --owner=0 --group=0 -czf "$tarball" -C "$tmpdir/stage" "$name/"
  echo "Created $tarball from $artifact_dir:"
  tar -tvzf "$tarball"
done
