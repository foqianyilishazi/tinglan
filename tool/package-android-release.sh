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
case ${1:-apk} in
  apk) target=apk; file=build/app/outputs/flutter-apk/app-release.apk; verify=tool/verify-android-release.sh ;;
  aab) target=appbundle; file=build/app/outputs/bundle/release/app-release.aab; verify=tool/verify-android-bundle.sh ;;
  *) echo 'Usage: package-android-release.sh [apk|aab]' >&2; exit 2 ;;
esac
out="build/candidates/OpenM-${version%+*}-android-arm64-release.${file##*.}"
[[ ! -e $out && ! -L $out ]] || { echo 'Candidate already exists; archive it first' >&2; exit 2; }
flutter build "$target" --release --target-platform android-arm64 --no-pub
unset OPENM_ANDROID_STORE_PASSWORD OPENM_ANDROID_KEY_PASSWORD
bash "$verify" "$file"
mkdir -p build/candidates
install -m 600 "$file" "$out"
cmp "$file" "$out"
shasum -a 256 "$out"
