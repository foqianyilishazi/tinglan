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
import datetime, os, pathlib, plistlib, re, subprocess, sys
root = pathlib.Path(sys.argv[1])
version, build = sys.argv[2].split('+')
app, = (root/'Payload').glob('*.app')
widget, = (app/'PlugIns').glob('*.appex')
team = None

def require(ok, message):
    if not ok:
        sys.exit('IPA check failed: ' + message)

def device_binary(binary):
    require(binary.is_file(), 'missing ' + binary.name)
    archs = subprocess.check_output(['lipo', '-archs', binary], text=True).split()
    require(archs == ['arm64'], 'expected arm64: ' + binary.name)
    commands = subprocess.check_output(['xcrun', 'vtool', '-show-build', binary], text=True)
    require(re.search(r'^\s*(platform\s+IOS|cmd\s+LC_VERSION_MIN_IPHONEOS)\s*$', commands, re.M),
            'expected iOS device: ' + binary.name)

for bundle, identifier in [(app, 'app.openm.openm'), (widget, 'app.openm.openm.ListeningWidget')]:
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(bundle)], check=True)
    info = plistlib.loads((bundle/'Info.plist').read_bytes())
    require(info['CFBundleIdentifier'] == identifier, 'bundle identifier')
    require(info['CFBundleShortVersionString'] == version and info['CFBundleVersion'] == build, 'version')
    if bundle == app:
        configs = info.get('UIApplicationSceneManifest', {}).get('UISceneConfigurations', {})
        scenes = configs.get('UIWindowSceneSessionRoleApplication', [])
        require(scenes and scenes[0].get('UISceneDelegateClassName') == 'FlutterSceneDelegate'
                and scenes[0].get('UISceneStoryboardFile') == 'Main'
                and any(p.is_dir() for p in [app/'Main.storyboardc', app/'Base.lproj/Main.storyboardc']),
                'missing Flutter window scene or Main storyboard (required for iOS 27 launch)')
    device_binary(bundle / info['CFBundleExecutable'])
    profile = plistlib.loads(subprocess.check_output(['security','cms','-D','-i',str(bundle/'embedded.mobileprovision')]))
    require(profile['ExpirationDate'] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None), 'expired profile')
    require('ProvisionedDevices' not in profile and not profile.get('ProvisionsAllDevices'), 'non-store profile')
    team = team or profile['TeamIdentifier'][0]
    require(profile['TeamIdentifier'] == [team], 'inconsistent team')
    require(os.environ.get('OPENM_IOS_TEAM_ID', team) == team, 'unexpected distribution team')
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
    expiry = subprocess.run(['openssl','x509','-inform','DER','-noout','-checkend','0'],
                            input=cert, stdout=subprocess.DEVNULL)
    require(expiry.returncode == 0, 'expired distribution certificate')
    print(identifier, version+'+'+build, 'distribution signature verified')
for name in ('App', 'Flutter', 'openm_core'):
    device_binary(app / 'Frameworks' / (name + '.framework') / name)
core = app / 'Frameworks/openm_core.framework/openm_core'
symbols = subprocess.check_output(['xcrun', 'nm', '-gU', core], text=True)
for symbol in ('openm_call', 'openm_free'):
    require(re.search(r' _' + symbol + '$', symbols, re.M), 'missing Rust symbol: ' + symbol)
print('iOS device binaries and Rust exports verified')
PY
shasum -a 256 "$1"
