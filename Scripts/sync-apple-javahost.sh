#!/bin/bash
# Refresh the Java host (host.jar and its libraries) in packaged Apple runtimes without rebuilding
# the native JVM. Run after Scripts/build-java-host.sh; Xcode copies the result into each app.
# Usage: Scripts/sync-apple-javahost.sh [platform...]   (default: every packaged platform)
set -euo pipefail
cd "$(dirname "$0")/.."
test -f build/JavaHost/host.jar || { echo "Run Scripts/build-java-host.sh first" >&2; exit 1; }
if [ $# -eq 0 ]; then
  set --
  for dir in build/AppleRuntime/*/; do [ -d "$dir/Resources/JavaHost" ] && set -- "$@" "$(basename "$dir")"; done
fi
for platform in "$@"; do
  OUT="build/AppleRuntime/$platform/Resources/JavaHost"
  mkdir -p "$OUT/lib"
  cp build/JavaHost/host.jar "$OUT/"
  python3 Scripts/package-java-libraries.py build/JavaHost/lib "$OUT/lib" --embedded
  echo "Synced Java host: $OUT"
done
