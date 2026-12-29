#!/usr/bin/env python3
"""把 MeowX Rust 内核版的安装包推到 Cloudflare R2（dl.miaomiaowux.com/meowx/），并更新 latest.json。

包来自 GitHub Actions（.github/workflows/build.yaml）一次运行：各端打包机打完直接传到 R2 的暂存目录
meowx/_staging/<运行 id>/（scripts/stage_r2.py，不经 Actions artifacts），文件名形如
  MeowX-Rust-0.6.2-android-arm64-v8a.apk
  MeowX-Rust-0.6.2-windows-amd64-setup.exe / -windows-amd64-portable.zip
  MeowX-Rust-0.6.2-linux-amd64.deb / -linux-arm64.AppImage

R2 布局（公开地址同构）：meowx/<平台>/<文件名>，平台是 android-rust / windows-rust / linux-rust。
latest.json 里同名的三个条目由本脚本写；android / windows / linux 等是 Go 内核版（meowC）和别的端的，原样保留。
App 的应用内更新只读自己的那一项（lib/common/request.dart checkForUpdate），文档站下载页读整份清单。

可以分平台发布。每次选中的桌面平台须备齐该平台的全部架构和包型，缺件时在上传前停止。
清单通过 R2 的 ETag 条件写入。冲突后重读并重新合并，仅重试清单。仍须错开无条件写入的发布工具和同名包上传。

依赖：rclone 读取、清理暂存和预览，gh 查运行状态。正式安装包采用条件创建。R2_REMOTE 和 R2_BUCKET 沿用原配置。正式写入清单还需与该远端同一账户的
R2_ACCOUNT_ID、R2_ACCESS_KEY_ID 和 R2_SECRET_ACCESS_KEY。可用环境变量或 ~/.config/meowx/publish.env。
用法：
  python3 scripts/publish_cdn.py --run 45876201663            # 取这次运行暂存的包并发布，成功后删掉这份暂存
  python3 scripts/publish_cdn.py --dist dist/release --dry-run  # 用本地目录里的包，只打印不上传
--run 要求这次运行的任务都成功（冒烟没过就不发）；包取到本机的临时目录，最后打印出来，发 GitHub Release 用。
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path

if __package__:
    from .release_guard import release_entry
else:
    from release_guard import release_entry

if __package__:
    from .stage_r2 import R2
else:
    from stage_r2 import R2

PUBLIC_BASE = 'https://dl.miaomiaowux.com'
PREFIX = 'meowx'
MANIFEST_KEY = f'{PREFIX}/latest.json'
# 11 个平台独立发布时，最后一方可能连续遇到 10 次 ETag 冲突。
MANIFEST_ATTEMPTS = 11
STAGING = '_staging'  # build.yaml 各端暂存包的位置：meowx/_staging/<运行 id>/（见 scripts/stage_r2.py）
REPO = 'mmwx-group/meowX-android'
_NAME = re.compile(r'^MeowX-Rust-(?P<version>[0-9][^-]*)-(?P<platform>android|windows|linux)-(?P<rest>.+)$')
# 下载页按这个顺序排按钮：安装版在前
KIND_ORDER = {'apk': 0, 'setup': 1, 'portable': 2, 'deb': 3, 'appimage': 4}
# 与 build.yaml 的正式产物对应。只检查这次要替换的键，避免某个架构的任务被跳过后丢包。
DESKTOP_REQUIRED = {
    'windows-rust': {('amd64', 'setup'), ('amd64', 'portable')},
    'linux-rust': {(arch, kind) for arch in ('amd64', 'arm64') for kind in ('deb', 'appimage')},
}


def classify(name: str) -> dict | None:
    """从文件名认出平台键 / 版本 / kind / arch；认不出（冒烟日志等）返回 None。"""
    m = _NAME.match(name)
    if not m:
        return None
    platform, rest = m['platform'], m['rest']
    if platform == 'android':
        if not rest.endswith('.apk'):
            return None
        kind, arch = 'apk', rest[: -len('.apk')]
    else:
        suffixes = (('.deb', 'deb'), ('.AppImage', 'appimage')) if platform == 'linux' else (('-setup.exe', 'setup'), ('-portable.zip', 'portable'))
        for suffix, k in suffixes:
            if rest.endswith(suffix):
                kind, arch = k, rest[: -len(suffix)]
                break
        else:
            return None
    return {'platform': f'{platform}-rust', 'version': m['version'], 'kind': kind, 'arch': arch}


def version_key(v: str) -> tuple[int, ...]:
    return tuple(int(x) for x in re.findall(r'\d+', v.split('+')[0]))


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def env_file() -> dict:
    out = {}
    p = Path.home() / '.config/meowx/publish.env'
    if p.exists():
        for line in p.read_text().splitlines():
            if '=' in line and not line.lstrip().startswith('#'):
                k, v = line.split('=', 1)
                out[k.strip()] = v.strip().strip('"')
    return out


def rclone(*args: str, capture: bool = False) -> str:
    r = subprocess.run(['rclone', *args], check=True, text=True, capture_output=capture)
    return r.stdout if capture else ''


def build_number() -> str:
    text = (Path(__file__).resolve().parent.parent / 'pubspec.yaml').read_text()
    m = re.search(r'^version:\s*[^+\s]+\+(\d+)', text, re.M)
    return m.group(1) if m else ''


def download(run: str, staging: str, work: Path) -> list[Path]:
    """取这次运行暂存在 R2 的包（build.yaml 各端用 scripts/stage_r2.py 传的）。运行没结束或有任务失败（含冒烟）就不发。"""
    info = json.loads(subprocess.run(['gh', 'run', 'view', run, '-R', REPO, '--json', 'status,jobs'],
                                     check=True, text=True, capture_output=True).stdout)
    if info['status'] != 'completed':
        sys.exit(f'运行 {run} 还没结束（{info["status"]}）')
    bad = [f"{j['name']}（{j['conclusion']}）" for j in info['jobs'] if j['conclusion'] not in ('success', 'skipped')]
    if bad:
        sys.exit(f"运行 {run} 有任务没成功：{'、'.join(bad)}")
    # 只取暂存目录顶层的包，smoke/ 下的冒烟结果不要
    rclone('copy', staging, str(work), '--max-depth', '1')
    files = [p for p in work.iterdir() if p.is_file()]
    if not files:
        sys.exit(f'{staging} 下没有包（这次运行没有任务传上来？）')
    return files


def merge(doc: dict, entries: list[dict], build: str, now: str,
          original: dict | None = None) -> dict:
    """把本次的平台条目并进清单；比线上旧的拒绝（避免在老提交上重发把所有人「更新」回旧版）。"""
    platforms = dict(doc.get('platforms') or {})
    fresh: dict[str, dict] = {}
    for e in entries:
        p = fresh.setdefault(e['platform'], {'version': e['version'], 'releasedAt': now, 'files': []})
        if p['version'] != e['version']:
            sys.exit(f"{e['platform']} 的包版本不一致：{p['version']} vs {e['version']}")
        p['files'].append({k: e[k] for k in ('kind', 'arch', 'name', 'url', 'size', 'sha256')})
    for key, p in fresh.items():
        if key in DESKTOP_REQUIRED:
            present = {(f['arch'], f['kind']) for f in p['files']}
            missing = DESKTOP_REQUIRED[key] - present
            if missing:
                detail = '、'.join(f'{arch}/{kind}' for arch, kind in sorted(missing))
                sys.exit(f'{key} 缺少 {detail}，请备齐该平台全部安装包后一起发布')
        prev = platforms.get(key) or {}
        if prev.get('version') and version_key(p['version']) < version_key(prev['version']):
            sys.exit(f"{key}：线上已是 {prev['version']}，不发更旧的 {p['version']}")
        # CDN 上的包按文件名缓存一年（immutable）：同版本同名而内容不同（比如拿分支上试跑的运行来发）会让各地缓存不一致，要升版本号
        if prev.get('version') == p['version']:
            online = {f['name']: f.get('sha256') for f in prev.get('files', [])}
            removed = online.keys() - {f['name'] for f in p['files']}
            if removed:
                sys.exit(f"{key}：本次会移除同版本已发布的包（{'、'.join(sorted(removed))}），停止发布")
            changed = [f['name'] for f in p['files'] if online.get(f['name']) not in (None, f['sha256'])]
            if changed:
                sys.exit(f"{key}：线上 {p['version']} 已有同名而内容不同的包（{'、'.join(changed)}），改了内容要升版本号")
        if build:
            p['build'] = build
        updated = release_entry(key, prev, p, original)
        if updated != prev:
            updated['files'].sort(key=lambda f: (KIND_ORDER.get(f['kind'], 9), f['arch']))
        platforms[key] = updated
    if platforms == doc.get('platforms'):
        return doc
    # 上传耗时不同，晚写入的任务可能更早开始。只比较各端约定的 UTC 时间，忽略无效旧值。
    previous = doc.get('updatedAt')
    try:
        dt.datetime.strptime(previous, '%Y-%m-%dT%H:%M:%SZ')
    except (TypeError, ValueError):
        previous = now
    return {**doc, 'platforms': platforms, 'updatedAt': max(previous, now)}


def utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace('+00:00', 'Z')


def get_manifest(r2: R2) -> tuple[dict, str | None]:
    # 正文和 ETag 必须来自同一次源站 GET。只有明确的 NoSuchKey 才能尝试首次创建。
    response = r2.request('GET', MANIFEST_KEY, allow_status=(404,))
    if response.status == 404:
        try:
            if ET.fromstring(response.body).findtext('{*}Code') == 'NoSuchKey':
                return {}, None
        except ET.ParseError:
            pass
        sys.exit(f'无法确认 {MANIFEST_KEY} 不存在，停止发布')
    etag = response.etag
    if response.status != 200 or not etag or not re.fullmatch(r'"[!#-~]+"', etag):
        sys.exit(f'{MANIFEST_KEY} 未返回有效的强 ETag，停止发布')
    try:
        doc = json.loads(response.body)
    except (UnicodeDecodeError, json.JSONDecodeError):
        sys.exit(f'{MANIFEST_KEY} 无法解析，停止发布')
    if not isinstance(doc, dict) or not isinstance(doc.get('platforms', {}), dict):
        sys.exit(f'{MANIFEST_KEY} 结构无效，停止发布')
    return doc, etag


def put_manifest(r2: R2, doc: dict, etag: str | None) -> bool:
    body = (json.dumps(doc, ensure_ascii=False, indent=2) + '\n').encode('utf-8')
    condition = {'if-none-match': '*'} if etag is None else {'if-match': etag}
    response = r2.request(
        'PUT', MANIFEST_KEY, body=body, payload_hash=hashlib.sha256(body).hexdigest(),
        extra={'content-type': 'application/json', 'cache-control': 'no-cache', **condition},
        allow_status=(409, 412),
    )
    if response.status in (409, 412):
        return False
    if not 200 <= response.status < 300:
        sys.exit(f'{MANIFEST_KEY} 条件写入失败，HTTP {response.status}')
    return True


def put_once(r2: R2, entry: dict, content_type: str) -> None:
    key = f"{PREFIX}/{entry['platform']}/{entry['name']}"
    path = entry['path']
    if sha256(path) != entry['sha256']:
        sys.exit(f'{key} 本地文件在预检后发生变化')
    headers = {'content-type': content_type, 'content-length': str(entry['size']),
               'cache-control': 'public, max-age=31536000, immutable', 'if-none-match': '*'}
    for _ in range(3):
        with path.open('rb') as f:
            response = r2.request('PUT', key, body=f, payload_hash=entry['sha256'],
                                  extra=headers, allow_status=(409, 412))
        if 200 <= response.status < 300:
            return
        if response.status not in (409, 412):
            sys.exit(f'上传 {key} 失败，HTTP {response.status}')
        with tempfile.TemporaryDirectory() as tmp:
            existing = Path(tmp) / 'existing'
            check = r2.request('GET', key, sink=existing, allow_status=(404,))
            if check.status == 404 and response.status == 409:
                continue
            if check.status != 200 or sha256(existing) != entry['sha256']:
                sys.exit(f'{key} 内容不同或无法核实，拒绝覆盖')
            return
    sys.exit(f'{key} 多次发生创建冲突，停止发布')


def update_manifest(r2: R2, entries: list[dict], build: str, original: dict | None = None) -> dict:
    for attempt in range(1, MANIFEST_ATTEMPTS + 1):
        current, etag = get_manifest(r2)
        # 重试时也要按最新清单检查版本、同名包摘要和文件完整性。
        doc = merge(current, entries, build, utc_now(), original)
        if doc == current or put_manifest(r2, doc, etag):
            return doc
        if attempt < MANIFEST_ATTEMPTS:
            print(f'清单并发冲突（{attempt}/{MANIFEST_ATTEMPTS}），将重读合并')
            time.sleep(min(2 * attempt, 6))
    sys.exit(f'{MANIFEST_KEY} 连续 {MANIFEST_ATTEMPTS} 次条件写冲突，停止发布并保留暂存')


def unexpected_changes(r2: R2, sent: dict, live: dict, mine: set[str]) -> list[str]:
    """允许其他渠道稍后成功写入。丢键、本次平台被改或公网与源站不一致均保留暂存。"""
    changed = sorted((sent.keys() ^ live.keys()) |
                     {k for k in sent.keys() & live.keys() if sent[k] != live[k]})
    if changed and mine.isdisjoint(changed) and sent.keys() <= live.keys():
        if get_manifest(r2)[0].get('platforms') == live:
            print('已核实后续更新的其他渠道：' + '、'.join(changed))
            return []
    return changed


def main() -> None:
    ap = argparse.ArgumentParser()
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument('--run', help='GitHub Actions 运行 id（build.yaml），取它暂存在 R2 的包')
    src.add_argument('--dist', help='本地已有的包目录')
    ap.add_argument('--dry-run', action='store_true')
    args = ap.parse_args()

    cfg = env_file()
    remote = os.environ.get('R2_REMOTE') or cfg.get('R2_REMOTE') or 'r2'
    bucket = os.environ.get('R2_BUCKET') or cfg.get('R2_BUCKET')
    if not bucket:
        sys.exit('缺 R2_BUCKET（写在 ~/.config/meowx/publish.env）')
    root = f'{remote}:{bucket}/{PREFIX}'

    work = Path(tempfile.mkdtemp(prefix='meowx-rust-cdn-'))
    if args.run:
        files = download(args.run, f'{root}/{STAGING}/{args.run}', work)
    else:
        files = [p for p in Path(args.dist).iterdir() if p.is_file()]

    entries = []
    for f in sorted(files):
        info = classify(f.name)
        if not info:
            continue
        info.update(name=f.name, path=f, size=f.stat().st_size, sha256=sha256(f),
                    url=f"{PUBLIC_BASE}/{PREFIX}/{info['platform']}/{f.name}")
        entries.append(info)
    if not entries:
        sys.exit('没有认得出的安装包')
    versions = {e['version'] for e in entries}
    if len(versions) != 1:
        sys.exit(f'这批包的版本不一致：{sorted(versions)}')

    print(f'----- 将上传到 {root} -----')
    for e in entries:
        print(f"  {e['platform']}/{e['name']}  ({e['kind']}, {e['size'] / 1048576:.1f} MB)")
    print('  latest.json：' + '、'.join(sorted({e['platform'] for e in entries})))
    build = build_number()
    if args.dry_run:
        current = json.loads(rclone('cat', f'{root}/latest.json', capture=True))
        print(json.dumps(merge(current, entries, build, utc_now()), ensure_ascii=False, indent=2))
        return

    r2 = R2({**cfg, **os.environ, 'R2_BUCKET': bucket})
    current, _ = get_manifest(r2)
    merge(current, entries, build, utc_now())  # 传包前先拦截缺件、降级和同名异包
    for e in entries:
        ctype = {'apk': 'application/vnd.android.package-archive', 'setup': 'application/vnd.microsoft.portable-executable',
                 'portable': 'application/zip', 'deb': 'application/vnd.debian.binary-package'}.get(e['kind'], 'application/octet-stream')
        put_once(r2, e, ctype)

    published = update_manifest(r2, entries, build, current)
    sent = published['platforms']
    now = published['updatedAt']

    print('----- 校验公网地址 -----')
    fail = False
    # 用 curl 取：本机代理做 TLS 拦截时只有系统证书库认它的 CA，Python 自带的 ssl 会握手失败
    for e in entries:
        body = subprocess.run(['curl', '-fsSL', e['url']], check=True, capture_output=True).stdout
        ok = len(body) == e['size'] and hashlib.sha256(body).hexdigest() == e['sha256']
        fail |= not ok
        print(f"  {'✓' if ok else '✗'} {e['url']}")
    live = json.loads(subprocess.run(['curl', '-fsSL', f'{PUBLIC_BASE}/{PREFIX}/latest.json?t={now}'],
                                     check=True, capture_output=True).stdout)
    mine = {e['platform'] for e in entries}
    for key in sorted(mine):
        ok = live['platforms'].get(key) == sent[key]
        fail |= not ok
        print(f"  {'✓' if ok else '✗'} latest.json {key} = {live['platforms'].get(key, {}).get('version')}")
    changed = unexpected_changes(r2, sent, live['platforms'], mine)
    if changed:
        fail = True
        print(f"  ✗ 这些平台的条目和写入的不一致（可能有并发发版）：{'、'.join(changed)}")
    if args.run and not fail:
        # 发成功了：删掉这次的暂存，顺手清掉两周前没发出去的（手动触发只编不发的、冒烟没过的）
        rclone('delete', f'{root}/{STAGING}/{args.run}')
        rclone('delete', f'{root}/{STAGING}', '--min-age', '14d')
    if args.run:
        print(f'包在 {work}（发 GitHub Release 用：gh release create … {work}/MeowX-Rust-*）')
    sys.exit(1 if fail else 0)


if __name__ == '__main__':
    main()
