"""Embed Android build sources and reconstruct them from the signed APK, without Git history."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = 'assets/source/android-client.zip'
FLUTTER = 'assets/flutter_assets/'
PIN = 'de9cf4c0c441b7a2479c33566a0bb421a4b9ecee'
NATIVE = 'lib/arm64-v8a/libmeow_rust_tunnel.so'
CORE_NOTICES = {'core/LICENSE', 'core/NOTICE.md', 'core/THIRD_PARTY_LICENSES.txt',
                'core/chromium-net/LICENSE'} | {
    'core/chromium-net/licenses/'+name+'.txt'
    for name in ('abseil', 'boringssl', 'go', 'icu', 'modp_b64', 'quiche', 'url_parse')
}
GENERATED = {'lib/models/generated/meow.freezed.dart', 'lib/models/generated/meow.g.dart'}
FILES = {
    'LICENSE', 'NOTICE.md', 'SOURCE.md', 'CHANGES-FROM-BETTBOX.md',
    'pubspec.yaml', 'pubspec.lock', 'build.yaml', 'analysis_options.yaml',
    'android/build.gradle.kts', 'android/gradle.properties', 'android/settings.gradle.kts',
    'android/app/build.gradle.kts', 'android/app/proguard-rules.pro',
    'scripts/build-android.sh', 'scripts/android_source.py',
    'test/meowx/app/licenses_test.dart', 'test/android_source_test.py',
}
PLUGINS = {'code_forge', 'flutter_qjs', 'proxy', 'tray_manager', 'wifi_ssid', 'window_ext'}
PLUGIN_PARTS = {'LICENSE', 'pubspec.yaml', 'pubspec.lock', 'android', 'assets', 'cargokit',
                'cxx', 'lib', 'rust', 'flutter_rust_bridge.yaml', 'analysis_options.yaml',
                'analysis_options_base.yaml'}
BLOCKED = {'.git', '.github', '.gradle', '.dart_tool', 'build', 'target', 'dist', 'node_modules',
           'local.properties', 'key.properties', 'apps', 'mmw-core', 'mmw-agent', 'mmw-probe',
           'xwan_server', 'credentials.json', 'google-services.json'}


def check(ok, message):
    if not ok:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def allowed(name):
    """Allow only application build inputs. Never walk the submodule, services or release tooling."""
    parts = name.split('/')
    if any(not part or part.startswith('.') or part.lower() in BLOCKED for part in parts):
        return False
    if '\\' in name or ':' in name or re.search(r'\.(jks|keystore|pem|key|p12|pfx|apk|aar|so|dex)$', name, re.I):
        return False
    return (name in FILES or name.startswith(('android/app/src/', 'assets/', 'arb/', 'shaders/'))
            or (name.startswith('lib/') and name.endswith('.dart'))
            or (len(parts) >= 3 and parts[0] == 'plugins' and parts[1] in PLUGINS and parts[2] in PLUGIN_PARTS))


def git(root, *args):
    return subprocess.check_output(['git', '-C', str(root), *args], env=dict(
        os.environ, GIT_OPTIONAL_LOCKS='0', GIT_NO_LAZY_FETCH='1', GIT_ALLOW_PROTOCOL='file')).decode().rstrip('\n')


def inputs(root):
    # A recipient can build the exported tree without a private repository or .git.
    revision = None
    if (root/'.git').exists():
        check(git(root, 'rev-parse', 'HEAD:core') == PIN, 'core gitlink differs from NOTICE')
        names = set(git(root, 'ls-files', '-z').split('\0'))
        if not git(root, 'status', '--porcelain', '--ignore-submodules=all', '--untracked-files=no'):
            revision = git(root, 'rev-parse', 'HEAD')
        extra = git(root, 'ls-files', '-z', '--others', '--exclude-standard').split('\0')
        check(not any(allowed(n) for n in extra), 'untracked Android sources; track intended files first')
    else:
        exported = json.loads((root/'SOURCE.json').read_text())
        check(exported['coreCommit'] == exported['publicCoreCommit'] == PIN, 'exported core revision mismatch')
        names = set(exported['files'])
    names = {n for n in names if allowed(n)} | GENERATED
    check((FILES | {'lib/main.dart', 'android/app/src/main/AndroidManifest.xml'}) <= names, 'incomplete source tree')
    for plugin in PLUGINS:
        check('plugins/'+plugin+'/pubspec.yaml' in names, 'missing local plugin '+plugin)
    return sorted(names), revision


def source_bytes(root, name):
    path = root/name
    check(allowed(name) and path.is_file() and path.resolve() == path, 'unsafe or missing file: '+name)
    blob = path.read_bytes()
    check(not re.search(rb'-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pousr]_[A-Za-z0-9]{28,}', blob),
          'possible credential in '+name)
    return blob


def write_file(z, path, blob, executable=False):
    check(path == 'SOURCE.json' or allowed(path), 'unexpected output path '+path)
    info = ZipInfo(path, (2000, 1, 1, 0, 0, 0))
    info.create_system = 3
    info.external_attr = (0o100755 if executable else 0o100644) << 16
    z.writestr(info, blob, compress_type=ZIP_DEFLATED, compresslevel=6)


def atomic_zip(path, populate):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        output = Path(tmp)/'out.zip'
        with ZipFile(output, 'w') as z:
            populate(z)
        os.replace(output, path)


def version_of(pubspec):
    match = re.search(r'(?m)^version:\s*([^\s+]+)\+([0-9]+)\s*$', pubspec.decode())
    check(match, 'missing app version and build number')
    return match.group(1)+'+'+match.group(2)


def prepare(root, dest, version):
    root = root.resolve()
    paths, revision = inputs(root)
    check(version_of((root/'pubspec.yaml').read_bytes()) == version, 'Android version differs from pubspec')
    for name in ('NOTICE.md', 'SOURCE.md', 'lib/meowx/app/licenses.dart'):
        check('https://github.com/mmwx-group/meowX-rust-core/tree/'+PIN in (root/name).read_text(encoding='utf-8'),
              'incorrect public core source in '+name)
    core = root/'core'
    kernel = git(core, 'rev-parse', 'HEAD')
    check(Path(git(core, 'rev-parse', '--show-toplevel')).resolve() == core, 'missing core checkout')
    check(kernel == PIN, 'kernel does not match the documented sources')
    check(not git(core, 'status', '--porcelain'), 'modified core sources')
    check(not (core/'apps').exists(), 'unexpected server sources in core')
    with ZipFile(core/'build/MeowRustTunnel-arm64.aar') as aar:
        native = sha(aar.read(NATIVE.replace('lib/', 'jni/', 1)))
    licenses = {name: sha((root/name).read_bytes()) for name in sorted(CORE_NOTICES)}
    manifest = dict(coreNotices=licenses, version=version, clientCommit=revision, coreCommit=kernel,
                    publicCoreCommit=PIN, nativeSHA256=native, files={})

    def populate(z):
        for name in paths:
            blob = source_bytes(root, name)
            manifest['files'][name] = sha(blob)
            if not name.startswith('assets/'):
                write_file(z, name, blob, os.access(root/name, os.X_OK))
        write_file(z, 'SOURCE.json', (json.dumps(manifest, indent=2, sort_keys=True)+'\n').encode())
    output = dest/'source/android-client.zip'
    atomic_zip(output, populate)
    print(version, revision or 'local sources', kernel, len(paths), 'inputs')


def restore(apk, output):
    """Use only the APK. No network, checkout, signing material or Android SDK required."""
    check(apk.resolve() != output.resolve(), 'refusing to overwrite APK')
    with ZipFile(apk) as app, ZipFile(io.BytesIO(app.read(ARCHIVE))) as inner:
        check(len(set(app.namelist())) == len(app.namelist()), 'duplicate APK entry')
        check(len(set(inner.namelist())) == len(inner.namelist()), 'duplicate source entry')
        manifest = json.loads(inner.read('SOURCE.json'))
        files = manifest['files']
        check(all(allowed(n) for n in files) and (FILES | GENERATED | {'lib/main.dart', 'android/app/src/main/AndroidManifest.xml'}) <= set(files), 'invalid source manifest')
        check(set(inner.namelist()) == {'SOURCE.json'} | {p for p in files if not p.startswith('assets/')},
              'unexpected source archive contents')
        check(manifest['version'] == version_of(inner.read('pubspec.yaml')), 'wrong client version')
        check(manifest['coreCommit'] == manifest['publicCoreCommit'] == PIN,
              'unexpected core revision')
        check(sha(app.read(NATIVE)) == manifest['nativeSHA256'], 'wrong native library')
        check(app.read(FLUTTER+'NOTICE.md') == inner.read('NOTICE.md'), 'NOTICE mismatch')

        packaged = {n[len(FLUTTER):] for n in app.namelist()
                    if n.startswith(FLUTTER+'core/') and not n.endswith('/')}
        check(packaged == set(manifest['coreNotices']) == CORE_NOTICES, 'unexpected or missing core assets')
        for name in packaged:
            check(sha(app.read(FLUTTER+name)) == manifest['coreNotices'][name], 'license mismatch: '+name)

        def populate(z):
            write_file(z, 'SOURCE.json', inner.read('SOURCE.json'))
            for name, digest in sorted(files.items()):
                asset = name.startswith('assets/')
                blob = app.read(FLUTTER+name) if asset else inner.read(name)
                check(sha(blob) == digest, 'source mismatch: '+name)
                executable = not asset and bool((inner.getinfo(name).external_attr >> 16) & 0o111)
                write_file(z, name, blob, executable)
        atomic_zip(output, populate)
        print(manifest['version'], manifest['clientCommit'], manifest['coreCommit'], len(files), 'files verified')
        return manifest


def verify(apk):
    """Release gate. Check the actual package ID, name, build number and delivered sources."""
    with tempfile.TemporaryDirectory() as tmp:
        manifest = restore(apk, Path(tmp)/'sources.zip')
    sdk = Path(os.environ.get('ANDROID_HOME') or os.environ['ANDROID_SDK_ROOT'])
    binaries = sorted((sdk/'build-tools').glob('*/aapt*'))
    aapt = next(p for p in reversed(binaries) if p.name in ('aapt', 'aapt.exe'))
    info = subprocess.check_output([str(aapt), 'dump', 'badging', str(apk)], text=True)
    package = re.search(r"(?m)^package: name='([^']+)' versionCode='([0-9]+)' versionName='([^']+)'", info)
    check(package and package[1] == 'com.miaomiaowux.app.rust', 'wrong application ID')
    check(package[3]+'+'+package[2] == manifest['version'], 'APK version mismatch')
    names, commit = inputs(ROOT)
    check(set(names) == set(manifest['files']) and commit == manifest['clientCommit'], 'different checkout')
    for name in names:
        check(sha(source_bytes(ROOT, name)) == manifest['files'][name], 'changed source: '+name)
    check(git(ROOT/'core', 'rev-parse', 'HEAD') == manifest['coreCommit'], 'different core')
    for name, digest in manifest['coreNotices'].items():
        check(sha((ROOT/name).read_bytes()) == digest, 'changed core notice: '+name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    create = commands.add_parser('prepare')
    create.add_argument('dest', type=Path)
    create.add_argument('version')
    create.set_defaults(run=lambda a: prepare(ROOT, a.dest, a.version))
    recover = commands.add_parser('restore')
    recover.add_argument('apk', type=Path)
    recover.add_argument('output', type=Path)
    recover.set_defaults(run=lambda a: restore(a.apk, a.output))
    check_apk = commands.add_parser('verify')
    check_apk.add_argument('apk', type=Path)
    check_apk.set_defaults(run=lambda a: verify(a.apk))
    args = parser.parse_args()
    args.run(args)
