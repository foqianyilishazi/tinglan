#!/bin/bash
# Check a final, signed ARM64 APK. Never accept an unsigned build as a release.
set -euo pipefail
fail() { echo "$*" >&2; exit 1; }
[[ $# == 1 && -f "$1" ]] || fail 'Usage: bash tool/verify-android-release.sh path/to/app-release.apk'
apk=$1
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}
tools="$sdk/build-tools/${ANDROID_BUILD_TOOLS:-36.0.0}"
version=$(awk '$1 == "version:" {print $2}' "$(dirname "$0")/../pubspec.yaml")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]] || fail 'Invalid pubspec version'
badging=$("$tools/aapt" dump badging "$apk")
[[ $badging == *"package: name='app.openm.openm' versionCode='${version#*+}' versionName='${version%+*}'"* ]] || fail 'Package or version mismatch'
[[ $badging != *application-debuggable* ]] || fail 'Debuggable APK'
"$tools/zipalign" -c -P 16 4 "$apk"
unzip -tq "$apk"
entries=$(unzip -Z1 "$apk")
if grep '^lib/' <<< "$entries" | grep -Ev '^lib/arm64-v8a/' >/dev/null; then
  fail 'Unexpected ABI in ARM64 APK'
fi
for lib in libapp.so libflutter.so libopenm_core.so; do
  grep -Fxq "lib/arm64-v8a/$lib" <<< "$entries" || fail "Missing ARM64 $lib"
done
cert=$("$tools/apksigner" verify --verbose --print-certs "$apk") || fail 'Invalid or unsigned APK'
[[ $cert != *'CN=Android Debug'* ]] || fail 'Debug certificate'
grep -Fxq 'Number of signers: 1' <<< "$cert" || fail 'Expected one signer'
grep -Eq '^Verified using v(2|3) scheme .*: true$' <<< "$cert" || fail 'Missing v2/v3 signature'
expected=${OPENM_ANDROID_CERT_SHA256:-}
[[ $expected =~ ^[[:xdigit:]]{64}$ ]] || fail 'Set OPENM_ANDROID_CERT_SHA256 to the trusted release certificate digest (64 hex digits)'
actual=$(awk '/^Signer #1 certificate SHA-256 digest:/ {print $NF}' <<< "$cert")
[[ $actual == "$(tr 'A-F' 'a-f' <<< "$expected")" ]] || fail 'Unexpected release certificate'
shasum -a 256 "$apk"
