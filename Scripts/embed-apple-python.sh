#!/bin/bash
# Xcode build phase of the iOS and tvOS apps: embeds build/ApplePython/$PLATFORM_NAME, made by
# Scripts/build-apple-python.sh, and signs its frameworks before Xcode signs the app. A build without it
# still works: ApplePython.c then reports Python as missing and the app offers no Python sources.
set -euo pipefail
SOURCE="$SRCROOT/build/ApplePython/$PLATFORM_NAME"
APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
# Skip copying, stripping and signing while the source, the embed script and the embedded copy are unchanged.
STAMP="${DERIVED_FILE_DIR:-$TARGET_TEMP_DIR}/embed-apple-python.stamp"
if [ ! -d "$SOURCE" ]; then
  case "$PLATFORM_NAME" in
    iphoneos) target=ios ;; iphonesimulator) target=ios-simulator ;; appletvos) target=tvos ;; *) target=tvos-simulator ;;
  esac
  echo "warning: This build has no Python runtime, so Python sources won't run. Run Scripts/build-apple-python.sh $target first."
  rm -rf "$APP/python" "$APP/PythonHost" "$APP/Frameworks/Python.framework" "$STAMP"
  exit 0
fi
SIGN=
if [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then SIGN=yes; fi
KEY=$({
  echo "$APP|$SIGN|${EXPANDED_CODE_SIGN_IDENTITY:-}|${OTHER_CODE_SIGN_FLAGS:-}"
  shasum "$0"
  find "$SOURCE" -exec /usr/bin/stat -f '%m %z %N' {} +
} | md5 -q)
embedded() {
  [ -d "$APP/python" ] && [ -d "$APP/PythonHost" ] || return 1
  for framework in "$SOURCE/Frameworks/"*.framework; do
    local copy="$APP/Frameworks/$(basename "$framework")"
    [ -d "$copy" ] || return 1
    [ -z "$SIGN" ] || [ -d "$copy/_CodeSignature" ] || return 1
  done
}
if [ "$(cat "$STAMP" 2>/dev/null)" = "$KEY" ] && embedded; then
  echo "Python runtime already embedded and signed"
  exit 0
fi
rm -f "$STAMP"
rsync -a --delete "$SOURCE/python/" "$APP/python/"
rsync -a --delete "$SOURCE/PythonHost/" "$APP/PythonHost/"
mkdir -p "$APP/Frameworks"
for framework in "$SOURCE/Frameworks/"*.framework; do
  COPY="$APP/Frameworks/$(basename "$framework")"
  rsync -a --delete "$framework/" "$COPY/"
  BINARY="$COPY/$(plutil -extract CFBundleExecutable raw "$COPY/Info.plist")"
  # CPython's C API and PyInit/ctypes symbols must remain available to the host and its extensions.
  xcrun strip -x "$BINARY"
  if [ -n "$SIGN" ]; then
    /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} -o runtime --timestamp=none \
      --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$COPY"
  else
    /usr/bin/codesign --force --sign - "$COPY"
  fi
done
mkdir -p "$(dirname "$STAMP")"
echo "$KEY" > "$STAMP"
