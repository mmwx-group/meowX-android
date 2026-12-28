"""Small offline packaging tests. No Android toolchain or network required."""
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'scripts'))
import android_source as source


class SourceTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.apk = self.base/'example.apk'
        self.result = self.base/'android.zip'
        self.blobs = {p: b'test' for p in source.FILES | source.GENERATED}
        self.blobs.update({'pubspec.yaml':b'version: 0.7.8+71\n', 'lib/main.dart':b'void main() {}',
                           'android/app/src/main/AndroidManifest.xml':b'<manifest/>'})
        self.resource = 'assets/images/test.png'
        self.manifest = dict(coreNotices={n:source.sha(b'notice') for n in source.CORE_NOTICES},
                             version='0.7.8+71', clientCommit=None, coreCommit=source.PIN,
                             publicCoreCommit=source.PIN, nativeSHA256=source.sha(b'client'),
                             files={p:source.sha(b) for p,b in self.blobs.items()})
        self.manifest['files'][self.resource] = source.sha(b'asset')

    def fixture(self, asset=b'asset', native=b'client', notice=b'test'):
        compact = io.BytesIO()
        with ZipFile(compact,'w') as inner:
            for p,b in self.blobs.items():
                inner.writestr(p,b)
            inner.writestr('SOURCE.json',json.dumps(self.manifest))
        with ZipFile(self.apk, 'w') as apk:
            apk.writestr(source.ARCHIVE,compact.getvalue())
            apk.writestr(source.FLUTTER+self.resource,asset)
            apk.writestr(source.FLUTTER+'NOTICE.md',notice)
            apk.writestr(source.NATIVE,native)
            for name in self.manifest['coreNotices']:
                apk.writestr(source.FLUTTER+name,b'notice')

    def test_recovers_without_git(self):
        self.fixture()
        source.restore(self.apk,self.result)
        with ZipFile(self.result) as out:
            self.assertEqual(out.read(self.resource),b'asset')
            self.assertEqual(set(out.namelist()),set(self.manifest['files'])|{'SOURCE.json'})

    def test_no_server_keys_or_local_build_inputs(self):
        for name in ['core/src/lib.rs','apps/mmw-core/main.rs','services/helper/src/main.rs',
                     'scripts/publish_cdn.py','.git/config','android/local.properties','android/app/keystore.jks',
                     'test/meowx/fixtures/subfetch/key.pem','lib/../core/server.dart','/lib/a.dart',
                     'lib/apps/mmw-core/server.dart','plugins/unknown/lib/a.dart','lib/user.key','assets/.env']:
            self.assertFalse(source.allowed(name),name)
        self.blobs['apps/mmw-core/private.rs']=b'test'
        self.fixture()
        with self.assertRaises(ValueError):
            source.restore(self.apk,self.result)

    def test_no_symlinks_or_credential_content(self):
        (self.base/'lib').mkdir()
        data=self.base/'sample'
        data.write_bytes(b'local')
        link=self.base/'lib/main.dart'
        link.symlink_to(data)
        with self.assertRaises(ValueError):
            source.source_bytes(self.base,'lib/main.dart')
        link.unlink()
        link.write_bytes(b'-----BEGIN '+b'PRIVATE KEY-----')
        with self.assertRaises(ValueError):
            source.source_bytes(self.base,'lib/main.dart')

    def test_refuse_missing_or_changed_core_notices_and_extra_server_assets(self):
        notices = self.manifest['coreNotices']
        for edit in ('missing', 'changed', 'server'):
            self.manifest['coreNotices'] = notices.copy()
            if edit == 'missing':
                self.manifest['coreNotices'].pop('core/chromium-net/licenses/boringssl.txt')
            elif edit == 'changed':
                self.manifest['coreNotices']['core/NOTICE.md'] = source.sha(b'wrong')
            else:
                self.manifest['coreNotices']['core/apps/mmw-core/main.rs'] = source.sha(b'notice')
            self.fixture()
            with self.assertRaises(ValueError):
                source.restore(self.apk,self.result)

    def test_damage_rejected_without_overwriting_prior_output(self):
        self.result.write_bytes(b'previous')
        for edit in [{'asset':b'other'}, {'native':b'other'}, {'notice':b'other'}]:
            self.fixture(**edit)
            with self.assertRaises(ValueError):
                source.restore(self.apk,self.result)
            self.assertEqual(self.result.read_bytes(),b'previous')

    def test_reject_different_public_and_built_kernel(self):
        for built, public in [('a'*40,source.PIN), (source.PIN,'a'*40), ('a'*40,'a'*40)]:
            self.manifest.update(coreCommit=built, publicCoreCommit=public)
            self.fixture()
            with self.assertRaisesRegex(ValueError, 'unexpected core revision'):
                source.restore(self.apk,self.result)
            (self.base/'SOURCE.json').write_text(json.dumps(self.manifest))
            with self.assertRaisesRegex(ValueError, 'exported core revision mismatch'):
                source.inputs(self.base)

    def test_reject_mismatched_version_or_kernel(self):
        for field in ['version','coreCommit','publicCoreCommit']:
            old=self.manifest[field]
            self.manifest[field]='wrong'
            self.fixture()
            with self.assertRaises(ValueError):
                source.restore(self.apk,self.result)
            self.manifest[field]=old


if __name__ == '__main__':
    unittest.main()
