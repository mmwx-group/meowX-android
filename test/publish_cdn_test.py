"""Offline checks for the Rust desktop release manifest."""
import copy
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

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

    def test_late_writer_keeps_newer_manifest_time(self):
        earlier, later = '2026-12-28T00:00:00Z', '2026-12-28T00:00:01Z'
        doc = cdn.merge({'updatedAt': later}, WINDOWS, '72', earlier)
        self.assertEqual(doc['updatedAt'], later)
        self.assertEqual(doc['platforms']['windows-rust']['releasedAt'], earlier)

    def test_incomplete_batch_stops_before_replacing_any_platform(self):
        previous = cdn.merge({}, WINDOWS + LINUX, '72', 'first')
        for files, missing in [(WINDOWS[:1], 'portable'), (WINDOWS + LINUX[:2], 'arm64')]:
            with self.subTest(missing=missing):
                doc = copy.deepcopy(previous)
                with self.assertRaisesRegex(SystemExit, missing):
                    cdn.merge(doc, files, '72', 'second')
                self.assertEqual(doc, previous)


def response(status, doc=None, etag=None):
    body = doc if isinstance(doc, bytes) else json.dumps(doc).encode()
    return Mock(status=status, read=Mock(return_value=body), getheader=Mock(return_value=etag))


class ConditionalPublishTest(unittest.TestCase):
    def setUp(self):
        self.settings = dict(R2_ACCOUNT_ID='offline', R2_ACCESS_KEY_ID='fixture',
                             R2_SECRET_ACCESS_KEY='fixture', R2_BUCKET='example')
        self.store = cdn.R2(self.settings)
        https = patch('http.client.HTTPSConnection')
        self.conn = https.start().return_value
        self.addCleanup(https.stop)
        sleep = patch('time.sleep')
        self.sleep = sleep.start()
        self.addCleanup(sleep.stop)

    def test_conflict_reloads_body_and_etag_including_concurrent_create(self):
        other = {'platforms': {'android': {'build': '66'}, 'android-tv': {'build': '200'},
                               'linux-rust': {'build': '72'}}, 'extra': 'keep'}
        for first, conflict, condition in [
            (response(200, {'platforms': {}}, '"old"'), 412, {'if-match': '"old"'}),
            (response(404, b'<Error><Code>NoSuchKey</Code></Error>'), 409, {'if-none-match': '*'}),
        ]:
            with self.subTest(conflict=conflict):
                self.conn.reset_mock()
                self.conn.getresponse.side_effect = [
                    first, response(conflict), response(200, other, '"fresh-2"'), response(200),
                ]
                sent = cdn.update_manifest(self.store, WINDOWS, '72')
                calls = self.conn.request.call_args_list
                self.assertEqual([c.args[0] for c in calls], ['GET', 'PUT', 'GET', 'PUT'])
                for call, expected in [(calls[1], condition), (calls[3], {'if-match': '"fresh-2"'})]:
                    self.assertEqual(call.args[1], '/example/meowx/latest.json')
                    headers = call.kwargs['headers']
                    self.assertEqual({k: v for k, v in headers.items() if k.startswith('if-')}, expected)
                    self.assertIn('SignedHeaders=host;' + next(iter(expected)) + ';', headers['authorization'])
                    self.assertEqual(headers['x-amz-content-sha256'], hashlib.sha256(call.kwargs['body']).hexdigest())
                self.assertEqual(json.loads(calls[3].kwargs['body']), sent)
                self.assertEqual(sent, cdn.merge(other, WINDOWS, '72', sent['updatedAt']))

    def test_invalid_etag_or_unknown_bucket_never_writes(self):
        for first in [response(200, {}), response(200, {}, '*'),
                      response(404, b'<Error><Code>NoSuchBucket</Code></Error>')]:
            self.conn.reset_mock()
            self.conn.getresponse.return_value = first
            with self.assertRaises(SystemExit):
                cdn.update_manifest(self.store, WINDOWS, '72')
            self.assertEqual([c.args[0] for c in self.conn.request.call_args_list], ['GET'])

    def test_conflict_rechecks_newer_version(self):
        self.conn.getresponse.side_effect = [
            response(200, {}, '"a"'), response(412),
            response(200, {'platforms': {'windows-rust': {'version': '0.9.0'}}}, '"b"'),
        ]
        with self.assertRaisesRegex(SystemExit, '0.9.0'):
            cdn.update_manifest(self.store, WINDOWS, '72')
        self.assertEqual([c.args[0] for c in self.conn.request.call_args_list], ['GET', 'PUT', 'GET'])

    def test_readback_accepts_only_confirmed_other_channel_updates(self):
        mine = {'windows-rust'}
        sent = {'windows-rust': {'build': '72'}, 'android-tv': {'build': '199'}}
        fresh = {**sent, 'android-tv': {'build': '200'}}
        self.conn.getresponse.return_value = response(200, {'platforms': fresh}, '"latest"')
        for live, changes in [
            (fresh, []),
            ({**sent, 'android-tv': {'build': '198'}}, ['android-tv']),
            ({'windows-rust': sent['windows-rust']}, ['android-tv']),
            ({**sent, 'windows-rust': {'build': '71'}}, ['windows-rust']),
        ]:
            with self.subTest(live=live):
                self.assertEqual(cdn.unexpected_changes(self.store, sent, live, mine), changes)
        self.assertEqual([c.args[0] for c in self.conn.request.call_args_list], ['GET', 'GET'])

    def test_existing_asset_is_read_back_even_if_its_size_matches(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / WINDOWS[0]['name']
            path.write_bytes(b'abc')
            item = dict(WINDOWS[0], path=path, sha256=cdn.sha256(path), size=3)
            for existing in (b'abc', b'xyz'):
                self.conn.reset_mock()
                body = response(200, etag='"opaque"')
                body.read.side_effect = [existing, b'']
                self.conn.getresponse.side_effect = [response(409), body]
                if existing == b'abc':
                    cdn.put_once(self.store, item, 'application/octet-stream')
                else:
                    with self.assertRaisesRegex(SystemExit, '拒绝覆盖'):
                        cdn.put_once(self.store, item, 'application/octet-stream')
                calls = self.conn.request.call_args_list
                self.assertEqual([c.args[0] for c in calls], ['PUT', 'GET'])
                self.assertEqual(calls[0].kwargs['headers']['if-none-match'], '*')

    def test_conflict_limit_does_not_repeat_upload_or_clean_staging(self):
        limit = cdn.MANIFEST_ATTEMPTS
        self.assertGreaterEqual(limit, 11)
        self.conn.getresponse.side_effect = [response(200, {}, '"before"'), response(200), response(200)] + [
            item for i in range(limit) for item in (response(200, {}, f'"rev-{i}"'), response(412))
        ]
        with tempfile.TemporaryDirectory() as tmp:
            paths = [Path(tmp) / e['name'] for e in WINDOWS]
            for path in paths:
                path.write_bytes(b'example')
            with patch.dict(cdn.os.environ, self.settings, clear=True), patch.object(cdn, 'env_file', return_value={}), \
                    patch.object(sys, 'argv', ['publish_cdn.py', '--run', 'fixture']), \
                    patch.object(tempfile, 'mkdtemp', return_value=tmp), patch.object(cdn, 'download', return_value=paths), \
                    patch.object(cdn, 'rclone') as rclone, patch.object(cdn.subprocess, 'run') as external:
                with self.assertRaisesRegex(SystemExit, f'{limit} 次条件写冲突'):
                    cdn.main()
                external.assert_not_called()
                rclone.assert_not_called()
        puts = [c for c in self.conn.request.call_args_list if c.args[0] == 'PUT']
        assets = [c for c in puts if not c.args[1].endswith('/latest.json')]
        self.assertCountEqual([Path(c.args[1]).name for c in assets], [p.name for p in paths])
        self.assertTrue(all(c.kwargs['headers']['if-none-match'] == '*' for c in assets))
        writes = [c for c in puts if c.args[1].endswith('/latest.json')]
        self.assertEqual([c.kwargs['headers']['if-match'] for c in writes], [f'"rev-{i}"' for i in range(limit)])
        self.assertEqual(self.sleep.call_count, limit - 1)


if __name__ == '__main__':
    unittest.main()
