#!/bin/bash
# Build the actual app entry point, not a local widget or audio harness.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(--debug --no-pub -t lib/main.dart)
if [[ -n "${OPENM_DEFAULT_METING_URL:-}" ]]; then
  if [[ ! "$OPENM_DEFAULT_METING_URL" =~ ^https://[^/@?#[:space:]]+(/api/?)?$ ]]; then
    echo 'Expected an HTTPS Meting host or /api endpoint without credentials' >&2
    exit 2
  fi
  flags+=("--dart-define=OPENM_DEFAULT_METING_URL=$OPENM_DEFAULT_METING_URL")
fi
flutter build macos "${flags[@]}"
flutter build ios --no-codesign "${flags[@]}"
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Debug -sdk iphonesimulator -destination "generic/platform=iOS Simulator" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES BUILD_DIR="$PWD/build/ios" -quiet build
flutter build apk --target-platform android-arm64 "${flags[@]}"
bash tool/package-client.sh
