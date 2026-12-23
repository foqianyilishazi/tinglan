#!/bin/bash
# Only notarize submits to Apple. Preflight checks local configuration only.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "$*" >&2; exit 2; }
mode=${1:-}
arch=${2:-arm64}
[[ $arch == arm64 || $arch == universal ]] || fail 'Expected arm64 or universal'
case "$mode" in
  local)
    identity=-
    timestamp=--timestamp=none
    label=local-adhoc
    ;;
  preflight|notarize)
    xcrun --find notarytool >/dev/null
    xcrun --find stapler >/dev/null
    identity=${OPENM_MAC_CERT_SHA1:-}
    [[ $identity =~ ^[[:xdigit:]]{40}$ ]] || fail 'Set OPENM_MAC_CERT_SHA1 to the Developer ID Application identity fingerprint'
    [[ -n ${OPENM_NOTARY_PROFILE:-} ]] || fail 'Set OPENM_NOTARY_PROFILE to the notarytool Keychain profile name'
    security find-identity -v -p codesigning | awk -v id="$identity" 'toupper($2)==toupper(id) && /"Developer ID Application: / { found=1 } END { exit !found }' || fail 'No matching Developer ID Application identity'
    if [[ $mode == preflight ]]; then
      echo 'Identity and profile name configured; credentials not tested online.'
      exit 0
    fi
    timestamp=--timestamp
    label=notarized
    ;;
  *) fail 'Usage: bash tool/package-macos-release.sh local|preflight|notarize [arm64|universal]' ;;
esac
version=$(awk '$1=="version:" {print $2}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]] || fail 'Invalid version'
out="build/candidates/OpenM-${version%+*}-macos-$arch-$label.zip"
[[ ! -e $out && ! -L $out ]] || fail 'Candidate already exists; archive it first'
stage=$(mktemp -d "${PI_SCRATCH_DIR:-${TMPDIR:-/tmp}}/mac.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/听澜.app"
ditto 'build/macos/Build/Products/Release/听澜.app' "$app"
plist="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == app.openm.openm ]] || fail 'Wrong bundle'
[[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "${version%+*}" && $(plutil -extract CFBundleVersion raw "$plist") == "${version#*+}" ]] || fail 'Stale build'
frameworks="$app/Contents/Frameworks"
bash tool/verify-macos-arch.sh "$app" "$arch"
# Ad hoc signatures have no Team ID. Hardened library validation would reject
# our embedded frameworks at launch even though codesign --verify succeeds.
sign=(codesign --force "$timestamp" --sign "$identity")
if [[ $mode == notarize ]]; then sign+=(--options runtime); fi
for framework in "$frameworks"/*.framework; do
  "${sign[@]}" "$framework"
done
"${sign[@]}" --entitlements macos/Runner/Release.entitlements "$app"
bash tool/verify-macos-signing.sh "$app" "$mode"
if [[ $mode == notarize ]]; then
  codesign -dv --verbose=4 "$app" 2>&1 | grep -q '^Authority=Developer ID Application:' || fail 'Incorrect signer'
  ditto -c -k --keepParent "$app" "$stage/submit.zip"
  xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$OPENM_NOTARY_PROFILE" --wait --output-format plist > "$stage/result.plist"
  plutil -extract id raw "$stage/result.plist"
  [[ $(plutil -extract status raw "$stage/result.plist") == Accepted ]] || fail 'Not accepted by Apple'
  xcrun stapler staple "$app"
fi
ditto -c -k --keepParent "$app" "$stage/final.zip"
unzip -tq "$stage/final.zip"
ditto -x -k "$stage/final.zip" "$stage/check"
restored="$stage/check/听澜.app"
bash tool/verify-macos-signing.sh "$restored" "$mode"
bash tool/verify-macos-arch.sh "$restored" "$arch"
if [[ $mode == notarize ]]; then
  xcrun stapler validate "$restored"
  spctl --assess --type execute --verbose "$restored"
else
  echo 'Ad hoc test build only. Not Developer ID signed or notarized.'
fi
mkdir -p build/candidates
install -m 600 "$stage/final.zip" "$out"
cmp "$stage/final.zip" "$out"
shasum -a 256 "$out"
