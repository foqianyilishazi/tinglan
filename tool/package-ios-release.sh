#!/bin/bash
# Export locally only. Only the explicit build mode permits provisioning updates.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
fail() { echo "$*" >&2; exit 2; }
mode=${1:-preflight}
case $mode in
  preflight|build) [[ $# -le 1 ]] || fail 'Unexpected arguments' ;;
  rehearse) [[ $# == 2 && -d $2 && $2 == *.xcarchive ]] || fail 'Expected an existing .xcarchive' ;;
  *) fail 'Usage: bash tool/package-ios-release.sh [preflight|rehearse path.xcarchive|build]' ;;
esac
version=$(awk '$1=="version:" {print $2}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]] || fail 'Invalid version'
out="build/candidates/OpenM-${version%+*}-ios-app-store.ipa"
for cmd in flutter python3 openssl; do command -v "$cmd" >/dev/null || fail "Missing $cmd"; done
for cmd in xcodebuild vtool nm; do xcrun --find "$cmd" >/dev/null; done
teams=$(security find-identity -v -p codesigning | sed -nE 's/.*Apple Distribution: .*\(([A-Z0-9]{10})\)".*/\1/p' | sort -u)
team=${OPENM_IOS_TEAM_ID:-$teams}
[[ $team =~ ^[A-Z0-9]{10}$ ]] && grep -Fxq "$team" <<< "$teams" || fail 'Select one available Apple Distribution team with OPENM_IOS_TEAM_ID'
export OPENM_IOS_TEAM_ID="$team"
echo "iOS $version: local tools and distribution identity available; provisioning not tested"
[[ $mode != preflight ]] || exit 0
stage=$(mktemp -d "${PI_SCRATCH_DIR:-${TMPDIR:-/tmp}}/ios.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
log="$stage/build.log"
execute() {
  "$@" >> "$log" 2>&1 || {
    grep -iE 'error:|error export|failed to|denied|expired|not found' "$log" | tail -8 | sed -E "s/$team/TEAM/g;s/[[:alnum:]._%+-]+@[[:alnum:].-]+/[account]/g" >&2 || :
    fail "iOS step failed: $1"
  }
}
archive="$stage/Tinglan.xcarchive"
options=()
if [[ $mode == build ]]; then
  [[ ! -e $out && ! -L $out && ! -e build/candidates/${version%+*}/${out##*/} ]] || fail 'IPA already exists; refusing duplicate build'
  options=(-allowProvisioningUpdates)
  execute flutter build ios --release --config-only --no-pub --no-codesign
  execute xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic archive
else
  archive=$(cd "$2" && pwd)
fi
python3 - "$archive" "$version" "$stage/export.plist" <<'PY'
import os, pathlib, plistlib, sys
archive, version, dest = sys.argv[1:]
team = os.environ['OPENM_IOS_TEAM_ID']
info = plistlib.loads((pathlib.Path(archive) / 'Info.plist').read_bytes())['ApplicationProperties']
if (info['CFBundleIdentifier'] != 'com.fengshang.openm' or info.get('Team') != team or
        info['CFBundleShortVersionString'] + '+' + info['CFBundleVersion'] != version):
    sys.exit('Wrong archive ID, team or version')
options = dict(method='app-store-connect', destination='export', teamID=team, signingStyle='automatic',
               manageAppVersionAndBuildNumber=False, uploadSymbols=False)
pathlib.Path(dest).write_bytes(plistlib.dumps(options))
PY
execute xcodebuild -exportArchive -archivePath "$archive" -exportPath "$stage/ipa" \
  -exportOptionsPlist "$stage/export.plist" ${options[@]+"${options[@]}"}
files=("$stage/ipa/"*.ipa)
[[ ${#files[@]} == 1 && -f ${files[0]} ]] || fail 'Expected exactly one IPA'
bash tool/verify-ios-release.sh "${files[0]}"
if [[ $mode == rehearse ]]; then
  echo 'Local export verified; discarding temporary IPA.'
  exit 0
fi
mkdir -p build/candidates
(set -C; cat "${files[0]}" > "$out")
cmp "${files[0]}" "$out"
shasum -a 256 "$out"
