#!/bin/bash
# Verify a locally exported App Store IPA, not a development or ad hoc build.
set -euo pipefail
[[ $# == 1 && -f "$1" ]] || { echo 'Usage: bash tool/verify-ios-release.sh app.ipa' >&2; exit 2; }
version=$(awk '$1=="version:" {print $2}' "$(dirname "$0")/../pubspec.yaml")
stage=$(mktemp -d "${PI_SCRATCH_DIR:-${TMPDIR:-/tmp}}/ipa.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
unzip -tq "$1"
ditto -x -k "$1" "$stage"
python3 - "$stage" "$version" <<'PY'
import datetime, pathlib, plistlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
version, build = sys.argv[2].split('+')
app, = (root/'Payload').glob('*.app')
widget, = (app/'PlugIns').glob('*.appex')
team = None

def require(ok, message):
    if not ok:
        sys.exit('IPA check failed: ' + message)

for bundle, identifier in [(app, 'app.openm.openm'), (widget, 'app.openm.openm.ListeningWidget')]:
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(bundle)], check=True)
    info = plistlib.loads((bundle/'Info.plist').read_bytes())
    require(info['CFBundleIdentifier'] == identifier, 'bundle identifier')
    require(info['CFBundleShortVersionString'] == version and info['CFBundleVersion'] == build, 'version')
    profile = plistlib.loads(subprocess.check_output(['security','cms','-D','-i',str(bundle/'embedded.mobileprovision')]))
    require(profile['ExpirationDate'] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None), 'expired profile')
    require('ProvisionedDevices' not in profile and not profile.get('ProvisionsAllDevices'), 'non-store profile')
    team = team or profile['TeamIdentifier'][0]
    require(profile['TeamIdentifier'] == [team], 'inconsistent team')
    signed = plistlib.loads(subprocess.check_output(['codesign','-d','--entitlements',':-',str(bundle)],stderr=subprocess.DEVNULL))
    for ent in [signed, profile['Entitlements']]:
        require(ent['application-identifier'] == profile['ApplicationIdentifierPrefix'][0]+'.'+identifier, 'explicit ID')
        require(ent['com.apple.developer.team-identifier'] == team, 'team')
        require(not ent.get('get-task-allow'), 'debugging enabled')
    prefix = str(root / identifier)
    subprocess.run(['codesign','-d','--extract-certificates='+prefix,str(bundle)],check=True,stderr=subprocess.DEVNULL)
    cert = pathlib.Path(prefix+'0').read_bytes()
    require(cert in profile['DeveloperCertificates'], 'signer not in profile')
    subject = subprocess.check_output(['openssl','x509','-inform','DER','-noout','-subject'],input=cert)
    require(b'Apple Distribution:' in subject, 'missing distribution certificate')
    print(identifier, version+'+'+build, 'distribution signature verified')
require((app/'Frameworks/openm_core.framework/openm_core').is_file(), 'missing Rust core')
PY
shasum -a 256 "$1"
