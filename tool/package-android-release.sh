#!/bin/bash
# Do not generate keys or fall back to debug/unsigned output.
set -euo pipefail
cd "$(dirname "$0")/.."
for key in OPENM_ANDROID_STORE_FILE OPENM_ANDROID_STORE_PASSWORD OPENM_ANDROID_KEY_ALIAS OPENM_ANDROID_KEY_PASSWORD OPENM_ANDROID_CERT_SHA256; do
  [[ -n ${!key:-} ]] || { echo "Missing $key" >&2; exit 2; }
done
[[ $OPENM_ANDROID_STORE_FILE == /* && -f $OPENM_ANDROID_STORE_FILE ]] || { echo 'Expected absolute keystore path' >&2; exit 2; }
[[ $OPENM_ANDROID_CERT_SHA256 =~ ^[[:xdigit:]]{64}$ ]] || { echo 'Expected trusted certificate SHA-256' >&2; exit 2; }
version=$(awk '$1=="version:" {print $2}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
out="build/candidates/OpenM-${version%+*}-android-arm64-release.apk"
[[ ! -e $out ]] || { echo 'Candidate already exists; archive it first' >&2; exit 2; }
flutter build apk --release --target-platform android-arm64 --no-pub
unset OPENM_ANDROID_STORE_PASSWORD OPENM_ANDROID_KEY_PASSWORD
apk=build/app/outputs/flutter-apk/app-release.apk
bash tool/verify-android-release.sh "$apk"
mkdir -p build/candidates
install -m 600 "$apk" "$out"
cmp "$apk" "$out"
shasum -a 256 "$out"
