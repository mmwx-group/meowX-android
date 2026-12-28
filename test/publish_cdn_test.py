"""Offline checks for the Rust desktop release manifest."""
import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import publish_cdn as cdn


def entry(suffix):
    name = 'MeowX-Rust-0.8.0-' + suffix
    return dict(cdn.classify(name), name=name, url='https://example.invalid/' + name,
                size=1, sha256='0' * 64)


WINDOWS = [entry('windows-amd64-' + f) for f in ('setup.exe', 'portable.zip')]
LINUX = [entry(f'linux-{arch}.{ext}') for arch in ('amd64', 'arm64') for ext in ('deb', 'AppImage')]


class PublishTest(unittest.TestCase):
    def test_complete_platforms_preserve_other_channels(self):
        others = {key: {'version': '0.7.0', 'files': []}
                  for key in ('android', 'windows', 'linux', 'android-tv', 'android-rust')}
        doc = cdn.merge({'platforms': copy.deepcopy(others)}, WINDOWS, '72', 'first')
        doc = cdn.merge(doc, LINUX, '72', 'second')
        for key, previous in others.items():
            self.assertEqual(doc['platforms'][key], previous)
        for key, files in [('windows-rust', WINDOWS), ('linux-rust', LINUX)]:
            self.assertCountEqual([f['name'] for f in doc['platforms'][key]['files']],
                                  [f['name'] for f in files])

    def test_incomplete_batch_stops_before_replacing_any_platform(self):
        previous = cdn.merge({}, WINDOWS + LINUX, '72', 'first')
        for files, missing in [(WINDOWS[:1], 'portable'), (WINDOWS + LINUX[:2], 'arm64')]:
            with self.subTest(missing=missing):
                doc = copy.deepcopy(previous)
                with self.assertRaisesRegex(SystemExit, missing):
                    cdn.merge(doc, files, '72', 'second')
                self.assertEqual(doc, previous)


if __name__ == '__main__':
    unittest.main()
