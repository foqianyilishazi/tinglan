#!/bin/sh
set -eu
case "${ARCHS:-}" in
  *[![:space:]]*) ;;
  *) echo "error: No target architectures were specified" >&2; exit 1 ;;
esac

# Device and simulator can both be arm64. Check the Mach-O platform as well.
case "$PLATFORM_NAME" in
  iphoneos) expected=IOS ;;
  iphonesimulator) expected=IOSSIMULATOR ;;
  *) echo "error: Unsupported iOS platform: $PLATFORM_NAME" >&2; exit 1 ;;
esac

matches_sdk() {
  for name in openm_core objective_c; do
    binary="$1/$name.framework/$name"
    [ -f "$binary" ] || return 1
    for arch in $ARCHS; do
      # Rust may target an older iOS deployment version and use the legacy
      # load command instead of LC_BUILD_VERSION. Only ARM64 denotes a device.
      platform=$(xcrun vtool -arch "$arch" -show-build "$binary" 2>/dev/null |
        awk -v arch="$arch" '
          $1 == "platform" {print $2}
          $2 == "LC_VERSION_MIN_IPHONEOS" && arch == "arm64" {print "IOS"}
          $2 == "LC_VERSION_MIN_IPHONEOS" && arch == "x86_64" {print "IOSSIMULATOR"}
        ')
      [ "$platform" = "$expected" ] || return 1
    done
  done
}

project=${FLUTTER_APPLICATION_PATH:-"$SRCROOT/.."}
assets="$project/${FLUTTER_BUILD_DIR:-build}/native_assets/ios"
if [ "$1" = build ] && ! matches_sdk "$assets"; then
  # Flutter 3.38 caches the install stamp per target but stages both SDKs
  # in one directory. Invalidate only iOS install stamps, not hook outputs.
  for stamp in "$project"/.dart_tool/flutter_build/*/install_code_assets.stamp; do
    [ -f "$stamp" ] || continue
    if grep -q '"ios_' "${stamp%/*}/native_assets.json" 2>/dev/null; then
      mv "$stamp" "$stamp.openm-previous"
    fi
  done
fi

/bin/sh "$FLUTTER_ROOT/packages/flutter_tools/bin/xcode_backend.sh" "$@"

case "$1" in
  build) destination="$assets" ;;
  embed_and_thin) destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH" ;;
  *) exit 0 ;;
esac
if ! matches_sdk "$destination"; then
  echo "error: Native assets missing or built for a different SDK ($PLATFORM_NAME, $ARCHS)." >&2
  exit 1
fi
