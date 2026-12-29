#!/usr/bin/env python3
"""打包机把这次运行的安装包直接传到 Cloudflare R2 的暂存目录，不经 GitHub Actions artifacts（组织的 artifacts 空间会满）。

暂存位置：<桶>/meowx/_staging/<运行 id>/<文件名>（冒烟结果放 smoke/ 下）。暂存不进 latest.json、文件名也不是正式地址，
正式上线仍在本机跑 scripts/publish_cdn.py --run <运行 id>：从这里取包、传到正式位置、改清单，成功后删掉这份暂存。

只用 Python 标准库（SigV4 签名直接 PUT / GET），Windows 测试机、LAX、托管机上都不用另装工具。
环境变量：R2_ACCOUNT_ID、R2_ACCESS_KEY_ID、R2_SECRET_ACCESS_KEY，可选 R2_BUCKET（默认 mmwx-dl）；运行 id 默认取 GITHUB_RUN_ID。
用法：
  python3 scripts/stage_r2.py put dist/*                      # 传包
  python3 scripts/stage_r2.py put --sub smoke smoke/*         # 传冒烟结果
  python3 scripts/stage_r2.py get dist --match linux-amd64    # 取回这次运行暂存的包（文件名含 linux-amd64 的）
"""

from __future__ import annotations

import argparse
import datetime as dt
import glob
import hashlib
import hmac
import http.client
import os
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import NamedTuple
from urllib.parse import quote

PREFIX = 'meowx/_staging'
EMPTY_SHA256 = hashlib.sha256(b'').hexdigest()
CONTENT_TYPES = {'.apk': 'application/vnd.android.package-archive', '.exe': 'application/vnd.microsoft.portable-executable',
                 '.zip': 'application/zip', '.deb': 'application/vnd.debian.binary-package', '.png': 'image/png',
                 '.txt': 'text/plain; charset=utf-8', '.log': 'text/plain; charset=utf-8'}


class R2Response(NamedTuple):
    status: int
    body: bytes
    etag: str | None


class R2:
    def __init__(self, settings: dict[str, str] | None = None) -> None:
        env = os.environ if settings is None else settings
        missing = [k for k in ('R2_ACCOUNT_ID', 'R2_ACCESS_KEY_ID', 'R2_SECRET_ACCESS_KEY') if not env.get(k)]
        if missing:
            sys.exit(f"缺少 R2 配置：{'、'.join(missing)}")
        self.host = f"{env['R2_ACCOUNT_ID']}.r2.cloudflarestorage.com"
        self.bucket = env.get('R2_BUCKET') or 'mmwx-dl'
        self.key_id = env['R2_ACCESS_KEY_ID']
        self.secret = env['R2_SECRET_ACCESS_KEY']

    def _sign(self, method: str, path: str, query: dict[str, str], payload_hash: str,
              extra: dict[str, str]) -> dict[str, str]:
        now = dt.datetime.now(dt.timezone.utc)
        amz_date, day = now.strftime('%Y%m%dT%H%M%SZ'), now.strftime('%Y%m%d')
        canonical_query = '&'.join(f"{quote(k, safe='-_.~')}={quote(v, safe='-_.~')}" for k, v in sorted(query.items()))
        headers = {'host': self.host, 'x-amz-content-sha256': payload_hash, 'x-amz-date': amz_date}
        headers.update({k: extra[k] for k in ('if-match', 'if-none-match') if k in extra})
        names = sorted(headers)
        signed = ';'.join(names)
        canonical_headers = ''.join(f'{k}:{headers[k]}\n' for k in names)
        canonical = '\n'.join([method, path, canonical_query, canonical_headers, signed, payload_hash])
        scope = f'{day}/auto/s3/aws4_request'
        to_sign = '\n'.join(['AWS4-HMAC-SHA256', amz_date, scope, hashlib.sha256(canonical.encode()).hexdigest()])
        key = ('AWS4' + self.secret).encode()
        for part in (day, 'auto', 's3', 'aws4_request'):
            key = hmac.new(key, part.encode(), hashlib.sha256).digest()
        signature = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
        headers['authorization'] = f'AWS4-HMAC-SHA256 Credential={self.key_id}/{scope}, SignedHeaders={signed}, Signature={signature}'
        return {**extra, **headers}

    def _path(self, key: str) -> str:
        return '/' + quote(f'{self.bucket}/{key}' if key else self.bucket, safe='/-_.~')

    def request(self, method: str, key: str, query: dict[str, str] | None = None, body=None,
                payload_hash: str = EMPTY_SHA256, extra: dict[str, str] | None = None,
                sink: Path | None = None, allow_status: tuple[int, ...] = ()) -> R2Response:
        """返回同一响应的正文和 ETag。只有调用方显式接管的错误状态才交给它处理。"""
        query = query or {}
        path = self._path(key)
        url = path + ('?' + '&'.join(f"{quote(k, safe='-_.~')}={quote(v, safe='-_.~')}" for k, v in sorted(query.items())) if query else '')
        for attempt in range(1, 4):
            if hasattr(body, 'seek'):
                body.seek(0)
            conn = http.client.HTTPSConnection(self.host, timeout=300)
            try:
                conn.request(method, url, body=body, headers=self._sign(method, path, query, payload_hash, extra or {}))
                resp = conn.getresponse()
                if not 200 <= resp.status < 300 and resp.status not in allow_status:
                    detail = resp.read()[:500].decode(errors='replace')
                    if resp.status < 500:
                        sys.exit(f'{method} {key} → HTTP {resp.status}：{detail}')
                    raise OSError(f'HTTP {resp.status}：{detail}')
                etag = resp.getheader('ETag')
                if sink is None:
                    return R2Response(resp.status, resp.read(), etag)
                with sink.open('wb') as f:
                    while chunk := resp.read(1 << 20):
                        f.write(chunk)
                return R2Response(resp.status, b'', etag)
            except (OSError, http.client.HTTPException) as e:  # 连接断了、超时、5xx：重试两次
                if attempt == 3:
                    sys.exit(f'{method} {key} 失败：{e}')
                print(f'  {method} {key} 第 {attempt} 次失败（{e}），重试', flush=True)
                time.sleep(5 * attempt)
            finally:
                conn.close()
        raise AssertionError('R2 request did not complete')

    def put(self, path: Path, key: str) -> None:
        h = hashlib.sha256()
        with path.open('rb') as f:
            for chunk in iter(lambda: f.read(1 << 20), b''):
                h.update(chunk)
        size = path.stat().st_size
        extra = {'content-length': str(size), 'cache-control': 'no-store',
                 'content-type': CONTENT_TYPES.get(path.suffix.lower(), 'application/octet-stream')}
        with path.open('rb') as f:
            # x-amz-content-sha256 带真实摘要：R2 收完会核对，传坏了直接报错
            self.request('PUT', key, body=f, payload_hash=h.hexdigest(), extra=extra)
        print(f'  ↑ {key}  ({size / 1048576:.1f} MB, sha256 {h.hexdigest()[:12]}…)', flush=True)

    def list(self, prefix: str) -> list[str]:
        keys, token = [], None
        while True:
            query = {'list-type': '2', 'prefix': prefix}
            if token:
                query['continuation-token'] = token
            root = ET.fromstring(self.request('GET', '', query=query).body)
            ns = {'s3': root.tag[1:].split('}')[0]} if root.tag.startswith('{') else {}
            find = (lambda el, tag: el.find(f's3:{tag}', ns)) if ns else (lambda el, tag: el.find(tag))
            for item in (root.findall('s3:Contents', ns) if ns else root.findall('Contents')):
                keys.append(find(item, 'Key').text)
            truncated = find(root, 'IsTruncated')
            if truncated is None or truncated.text != 'true':
                return keys
            token = find(root, 'NextContinuationToken').text

    def get(self, key: str, dest: Path) -> None:
        self.request('GET', key, sink=dest)
        print(f'  ↓ {key}  ({dest.stat().st_size / 1048576:.1f} MB)', flush=True)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--run', default=os.environ.get('GITHUB_RUN_ID'), help='运行 id，默认 GITHUB_RUN_ID')
    sub = ap.add_subparsers(dest='cmd', required=True)
    p_put = sub.add_parser('put')
    p_put.add_argument('--sub', default='', help='暂存目录下的子目录（冒烟结果用 smoke）')
    p_put.add_argument('files', nargs='+')
    p_get = sub.add_parser('get')
    p_get.add_argument('dest')
    p_get.add_argument('--match', default='', help='只取文件名含这段的')
    args = ap.parse_args()
    if not args.run:
        sys.exit('缺运行 id（--run 或 GITHUB_RUN_ID）')

    r2 = R2()
    base = f'{PREFIX}/{args.run}/' + (f'{args.sub.strip("/")}/' if getattr(args, 'sub', '') else '')
    if args.cmd == 'put':
        # PowerShell 不替原生命令展开通配符：自己展开一次
        files = [Path(p) for f in args.files for p in (sorted(glob.glob(f)) or [f]) if Path(p).is_file()]
        if not files:
            sys.exit(f'没有要传的文件：{args.files}')
        print(f'暂存到 {r2.bucket}/{base}')
        for f in files:
            r2.put(f, base + f.name)
        return

    dest = Path(args.dest)
    dest.mkdir(parents=True, exist_ok=True)
    # 只取暂存目录顶层的包（smoke/ 下的冒烟结果不要）
    names = [k[len(base):] for k in r2.list(base) if '/' not in k[len(base):] and args.match in k[len(base):]]
    if not names:
        sys.exit(f'{r2.bucket}/{base} 下没有文件名含「{args.match}」的包')
    for name in names:
        r2.get(base + name, dest / name)


if __name__ == '__main__':
    main()
