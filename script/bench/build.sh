#!/bin/bash
# build.sh <git-ref> <out-dir> [<git-ref> <out-dir>]...
# A release-configuration, ad hoc signed Waves.app of each ref at <out-dir>/Waves.app.
# `build_and_run.sh --build-only` packages a debug binary, so the release
# binaries are swapped in afterwards. Build both sides of a comparison with this;
# one source tree is reused, so the second ref builds incrementally.
set -euo pipefail

[ $# -ge 2 ] && [ $(($# % 2)) -eq 0 ] || { echo "usage: $0 <git-ref> <out-dir>..." >&2; exit 2; }
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
sdk=${SWIFT_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk}
jobs=${JOBS:-4}
caller=$PWD
src=$(mktemp -d "${TMPDIR:-/tmp}/waves-bench-src.XXXXXX")
trap 'git -C "$root" worktree remove --force "$src" >/dev/null 2>&1 || true' EXIT
git -C "$root" worktree add --detach "$src" "$1" >/dev/null

while [ $# -gt 0 ]; do
  # Resolve here: HEAD must mean the caller's HEAD, not the build tree's.
  ref=$(git -C "$root" rev-parse --verify "$1^{commit}")
  case $2 in /*) out=$2 ;; *) out=$caller/$2 ;; esac
  shift 2
  cd "$src"
  git checkout --quiet --detach "$ref"
  # Debug first, with the job limit, so the packaging script finds it already built.
  swift build --sdk "$sdk" -j "$jobs"
  swift build --sdk "$sdk" -j "$jobs" -c release
  SWIFT_SDK="$sdk" ./script/build_and_run.sh --build-only

  bin=$(swift build --sdk "$sdk" -c release --show-bin-path)
  app=dist/Waves.app
  codesign -d --entitlements - --xml "$app" >"$src/.bench-entitlements" 2>/dev/null
  cp "$bin/Waves" "$app/Contents/MacOS/Waves"
  cp "$bin/wavesctl" "$app/Contents/Helpers/wavesctl"
  install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/Waves"
  plutil -insert WavesBenchConfiguration -string release "$app/Contents/Info.plist"
  codesign --force --sign - "$app/Contents/Helpers/wavesctl"
  codesign --force --sign - --entitlements "$src/.bench-entitlements" "$app"
  codesign --verify --deep --strict "$app"

  mkdir -p "$out"
  rm -rf "$out/Waves.app"
  cp -R "$app" "$out/Waves.app"
  echo "built $out/Waves.app"
done
