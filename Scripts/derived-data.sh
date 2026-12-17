#!/bin/bash
# Shared Xcode DerivedData layout and locking.
#
#   Scripts/derived-data.sh path <debug|release> <mac|ios|tvos>
#   Scripts/derived-data.sh xcodebuild <debug|release> <mac|ios|tvos> [xcodebuild args...]
#   Scripts/derived-data.sh run <debug|release> <mac|ios|tvos> <command> [args...]
#
# Each configuration/platform pair reuses one cache under build/DerivedData. Concurrent builds for the same
# cache wait for the lock, so verify and QA scripts can share modules without racing.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
  echo "usage: $0 path|xcodebuild|run <debug|release> <mac|ios|tvos> [args...]" >&2
  exit 2
}

[[ $# -ge 3 ]] || usage
action=$1
configuration=$2
cache_platform=$3
shift 3

case "$configuration" in
  debug|release) ;;
  *) echo "unknown configuration: $configuration (expected debug or release)" >&2; exit 2 ;;
esac
case "$cache_platform" in
  mac|ios|tvos) ;;
  *) echo "unknown platform: $cache_platform (expected mac, ios or tvos)" >&2; exit 2 ;;
esac

derived="$root/build/DerivedData/$configuration-$cache_platform"
if [[ "${AETHER:-1}" == 0 ]]; then derived="$derived-noaether"; fi
if [[ "$action" == path ]]; then
  printf '%s\n' "$derived"
  exit 0
fi

if [[ "$action" == xcodebuild ]]; then
  set -- xcodebuild -derivedDataPath "$derived" "$@"
elif [[ "$action" == run ]]; then
  [[ $# -gt 0 ]] || usage
else
  usage
fi

mkdir -p "$derived" "$root/build/.derived-data-locks"
exec lockf -k -s "$root/build/.derived-data-locks/$configuration-$cache_platform.lock" "$@"
