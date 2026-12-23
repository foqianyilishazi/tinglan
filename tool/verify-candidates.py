"""Verify a local candidate set on macOS; never publish or install anything."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import tempfile
import zipfile

REPO = 'foqianyilishazi/tinglan'


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def output(*cmd, **kwargs):
    return subprocess.check_output(cmd, **kwargs)


def run(*cmd):
    subprocess.run(cmd, check=True)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def desktop(args, files, version):
    def api(route):
        return output('gh', 'api', f'repos/{REPO}/actions/{route}')

    route = f'runs/{args.run}'
    info = json.loads(api(route))
    require(info['head_sha'] == args.sha and info['head_branch'] == 'main'
            and info['path'] == '.github/workflows/desktop.yml'
            and info['conclusion'] == 'success', 'Unexpected desktop run')
    log = output('gh', 'run', 'view', str(args.run), '--repo', REPO, '--log').decode(errors='replace')
    artifacts = json.loads(api(route + '/artifacts'))['artifacts']
    for platform, path in files.items():
        for stage in ('seed', 'installed', 'started', 'removed'):
            require(any(line.startswith(f'build ({platform})\t') and line.rstrip().endswith(
                'Library verified: ' + stage) for line in log.splitlines()), platform + ': ' + stage)
        artifact, = [a for a in artifacts if a['name'] == f'Tinglan-{platform}-{args.sha}']
        aid = int(artifact['id'])
        cache = args.cache / f'{aid}.zip' if args.cache else None
        data = cache.read_bytes() if cache and cache.exists() else api(f'artifacts/{aid}/zip')
        require(len(data) == artifact['size_in_bytes'] and 'sha256:' + digest(data) == artifact['digest'],
                'Invalid archive: ' + platform)
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            require(archive.namelist() == [path.name] and archive.read(path.name) == path.read_bytes(),
                    'Installer differs from Actions: ' + platform)
        if path.suffix == '.exe':
            require(path.read_bytes().startswith(b'MZ'), 'Invalid Windows installer')
        else:
            control = output('tar', '-xOf', '-', './control', input=output('ar', '-p', path, 'control.tar.zst'))
            require({'Package: tinglan', 'Architecture: amd64', 'Version: ' + version}
                    <= set(control.decode().splitlines()), 'Wrong Debian metadata')
            entries = output('tar', '-tf', '-', input=output('ar', '-p', path, 'data.tar.zst')).decode().splitlines()
            for lib in ('app', 'flutter_linux_gtk', 'openm_core'):
                require(f'./opt/tinglan/lib/lib{lib}.so' in entries, 'Missing Debian library: ' + lib)
        print(platform, 'CI archive and lifecycle verified', flush=True)


def macos(path, arch, version, *, notarized=False):
    with tempfile.TemporaryDirectory(dir=os.getenv('PI_SCRATCH_DIR')) as tmp:
        run('ditto', '-x', '-k', path, tmp)
        app = Path(tmp) / '听澜.app'
        info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
        require(info['CFBundleIdentifier'] == 'app.openm.openm' and
                info['CFBundleShortVersionString'] + '+' + info['CFBundleVersion'] == version, 'Wrong Mac build')
        run('bash', 'tool/verify-macos-signing.sh', app, 'notarize' if notarized else 'local')
        details = output('codesign', '-dv', '--verbose=4', app, stderr=subprocess.STDOUT)
        if notarized:
            require(b'Authority=Developer ID Application:' in details, 'Expected Developer ID Application')
            for cpu in ('arm64', 'x86_64'):
                prefix = str(Path(tmp) / cpu)
                run('codesign', '-d', '--arch', cpu, '--extract-certificates=' + prefix, app)
                # Match the signing identity selector used by package-macos-release.sh.
                identity = hashlib.sha1(Path(prefix + '0').read_bytes()).hexdigest()
                require(identity == os.environ['OPENM_MAC_CERT_SHA1'].lower(), 'Unexpected Developer ID')
            run('xcrun', 'stapler', 'validate', app)
            run('spctl', '--assess', '--type', 'execute', '--verbose', app)
        else:
            require(b'Signature=adhoc' in details, 'Expected ad hoc')
        run('bash', 'tool/verify-macos-arch.sh', app, arch)


def windows_payload(original, signed, verified_hash):
    # Windows verifies Authenticode. Bind its independently recorded result to
    # the exact CI payload; only checksum, security directory and padding change.
    require(digest(signed) == verified_hash.lower(), 'Windows verified digest mismatch')
    require(len(original) >= 64 and original[:2] == b'MZ', 'Invalid PE header')
    pe = struct.unpack_from('<I', original, 60)[0]
    header = pe + 24
    require(pe >= 64 and header + 136 <= len(original) and original[pe:pe+4] == b'PE\0\0'
            and original[header:header+2] == b'\x0b\x01', 'Expected Inno PE32 bootstrapper')
    checksum, security = header + 64, header + 128
    require(original[security:security+8] == bytes(8) and len(signed) > len(original), 'Expected newly signed setup')
    offset, size = struct.unpack_from('<II', signed, security)
    require(offset == (len(original) + 7) // 8 * 8 and size >= 8 and offset + size == len(signed),
            'Invalid Windows certificate table')
    require(signed[:checksum] == original[:checksum]
            and signed[checksum+4:security] == original[checksum+4:security]
            and signed[security+8:offset] == original[security+8:] + bytes(offset - len(original)),
            'Signed setup differs from tested CI payload')


def release_inputs(root, setup, sha):
    required = {'OPENM_IOS_TEAM_ID': '[A-Z0-9]{10}', 'OPENM_MAC_CERT_SHA1': '[a-fA-F0-9]{40}',
                'OPENM_WINDOWS_VERIFIED_SHA256': '[a-fA-F0-9]{64}', 'OPENM_ANDROID_CERT_SHA256': '[a-fA-F0-9]{64}'}
    errors = ['Missing or invalid ' + key for key, pattern in required.items()
              if not re.fullmatch(pattern, os.getenv(key, ''))]
    if output('git', 'rev-parse', 'HEAD').decode().strip() != sha:
        errors.append('Desktop run does not match HEAD')
    if output('git', 'status', '--porcelain'):
        errors.append('Release requires a clean checkout')
    folder = root / 'signed'
    mac = folder / f'OpenM-{root.name}-macos-universal-notarized.zip'
    windows = folder / setup.name
    for path in (mac, windows):
        if not path.is_file() or path.is_symlink() or folder.is_symlink():
            errors.append('Missing or linked signed file: ' + str(path))
    require(not errors, 'Release check blocked:\n' + '\n'.join(errors))
    windows_payload(setup.read_bytes(), windows.read_bytes(), os.environ['OPENM_WINDOWS_VERIFIED_SHA256'])
    return mac, windows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run', type=int, help='desktop Actions run ID')
    parser.add_argument('sha', help='trusted desktop commit (full SHA)')
    parser.add_argument('--cache', type=Path, help='read existing <artifact-id>.zip files')
    parser.add_argument('--release', action='store_true', help='also require Windows signing evidence and notarized Mac ZIP')
    args = parser.parse_args()
    require(re.fullmatch('[a-f0-9]{40}', args.sha), 'Expected full desktop commit')
    version = re.search(r'^version: (\d+\.\d+\.\d+\+\d+)$', Path('pubspec.yaml').read_text(), re.M)[1]
    v, build = version.split('+')
    root = Path('build/candidates') / v
    prefix = f'OpenM-{v}-'
    android = prefix + 'android-arm64-'
    migration = root / (android + 'migration-debug.apk')
    apk = root / (android + 'release.apk')
    aab = apk.with_suffix('.aab')
    ipa = root / (prefix + 'ios-app-store.ipa')
    macs = {a: root / (prefix + f'macos-{a}-local-adhoc.zip') for a in ('arm64', 'universal')}
    files = {'ubuntu-24.04': root / f'Tinglan-{version}-amd64.deb',
             'windows-2022': root / f'Tinglan-{v}.{build}-windows-x64-setup.exe'}
    paths = [migration, apk, aab, ipa, *macs.values(), *files.values()]
    require(all(p.is_file() and not p.is_symlink() for p in paths), 'Missing or linked candidate')
    lines = [digest(p.read_bytes()) + '  ' + p.name for p in paths]
    require(sorted(lines) == sorted((root / 'SHA256SUMS').read_text().splitlines()), 'Candidate checksum mismatch')
    if args.release:
        mac, windows = release_inputs(root, files['windows-2022'], args.sha)
    run('bash', 'tool/verify-android-release.sh', apk)
    run('bash', 'tool/verify-android-bundle.sh', aab)
    sdk = os.getenv('ANDROID_HOME') or os.getenv('ANDROID_SDK_ROOT') or '~/Library/Android/sdk'
    tools = Path(sdk).expanduser() / 'build-tools' / os.getenv('ANDROID_BUILD_TOOLS', '36.0.0')
    old = Path('build/deliverables/OpenM-0.1.7-android-arm64-debug.apk')
    require(digest(old.read_bytes()) == 'd2dfa174aefac8396c22596c8644de15e960e46c41367fd01363d6c0caca80d1',
            'Wrong migration baseline')
    def signer(path):
        cert = output(tools / 'apksigner', 'verify', '--print-certs', path)
        value, = re.findall(rb'^Signer #\d+ certificate SHA-256 digest: ([0-9a-f]{64})$', cert, re.M)
        return value
    meta = output(tools / 'aapt', 'dump', 'badging', migration).decode()
    require(signer(migration) == signer(old) and 'application-debuggable' in meta
            and f"name='app.openm.openm' versionCode='{build}' versionName='{v}'" in meta
            and "native-code: 'arm64-v8a'" in meta.splitlines(), 'Wrong migration APK')
    run('bash', 'tool/verify-ios-release.sh', ipa)
    for arch, path in macs.items():
        macos(path, arch, version)
    desktop(args, files, version)
    if args.release:
        macos(mac, 'universal', version, notarized=True)
        print('Release file checks passed; device acceptance and publication are separate.')
        for path in (apk, aab, ipa, mac, windows, files['ubuntu-24.04']):
            print(digest(path.read_bytes()), ' ', path.name, sep='')
    else:
        print(version, 'candidate set verified; not published')


if __name__ == '__main__':
    main()
