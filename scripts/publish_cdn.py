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
必须与 Go、TV 等写同一清单的任务串行发布。此处 rclone 整份写回，重读和事后检查不能防止并发覆盖。

依赖：rclone（远端与桶名见 ~/.config/meowx/publish.env 的 R2_REMOTE / R2_BUCKET）、gh。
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
from pathlib import Path

PUBLIC_BASE = 'https://dl.miaomiaowux.com'
PREFIX = 'meowx'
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


def merge(doc: dict, entries: list[dict], build: str, now: str) -> dict:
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
        p['files'].sort(key=lambda f: (KIND_ORDER.get(f['kind'], 9), f['arch']))
        platforms[key] = {k: p[k] for k in ('version', 'build', 'releasedAt', 'files') if k in p}
    return {**doc, 'platforms': platforms, 'updatedAt': now}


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

    now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace('+00:00', 'Z')
    old_text = rclone('cat', f'{root}/latest.json', capture=True)
    doc = merge(json.loads(old_text), entries, build_number(), now)
    new_text = json.dumps(doc, ensure_ascii=False, indent=2) + '\n'

    print(f'----- 将上传到 {root} -----')
    for e in entries:
        print(f"  {e['platform']}/{e['name']}  ({e['kind']}, {e['size'] / 1048576:.1f} MB)")
    print('  latest.json：' + '、'.join(sorted({e['platform'] for e in entries})))
    if args.dry_run:
        print(new_text)
        return

    for e in entries:
        ctype = {'apk': 'application/vnd.android.package-archive', 'setup': 'application/vnd.microsoft.portable-executable',
                 'portable': 'application/zip', 'deb': 'application/vnd.debian.binary-package'}.get(e['kind'], 'application/octet-stream')
        rclone('copyto', str(e['path']), f"{root}/{e['platform']}/{e['name']}", '--s3-no-check-bucket',
               '--header-upload', f'Content-Type: {ctype}',
               '--header-upload', 'Cache-Control: public, max-age=31536000, immutable', '--stats-one-line', '-P')

    # 写清单前重读：期间别的仓库发版改过清单，就基于新的重新合并
    latest = json.loads(rclone('cat', f'{root}/latest.json', capture=True))
    if latest != json.loads(old_text):
        print('清单在上传期间被改过，基于新内容重新合并')
        new_text = json.dumps(merge(latest, entries, build_number(), now), ensure_ascii=False, indent=2) + '\n'
    out = work / 'latest.json'
    out.write_text(new_text)
    rclone('copyto', str(out), f'{root}/latest.json', '--s3-no-check-bucket',
           '--header-upload', 'Content-Type: application/json', '--header-upload', 'Cache-Control: no-cache')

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
        ok = live['platforms'].get(key, {}).get('version') == entries[0]['version']
        fail |= not ok
        print(f"  {'✓' if ok else '✗'} latest.json {key} = {live['platforms'].get(key, {}).get('version')}")
    # 别的平台应和写入前读到的一样；不一样说明有人（meowC CI、publish-r2.sh）同时写了清单，可能互相覆盖了，人工看一眼
    sent = json.loads(new_text)['platforms']
    changed = sorted(k for k in set(sent) | set(live['platforms']) if k not in mine and sent.get(k) != live['platforms'].get(k))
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
