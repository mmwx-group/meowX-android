"""Copy only the verified, unchanged application into a new staging area."""
import hashlib, pathlib, shutil, zipfile
from pathlib import Path
old=Path.cwd().parent/'qa-52343471078-1/dist/MeowX-Rust-0.8.0-windows-amd64-portable.zip'
if not old.is_file():
 print('First package unavailable; normal Flutter path required')
 raise SystemExit(8)
assert old.resolve().is_relative_to(Path.cwd().parent.resolve())
digest=hashlib.sha256(old.read_bytes()).hexdigest()
assert digest=='15ef48b9985866f3221a20e4a81756e6ab8ef90c34fbb72c19e130b12125a83d'
skip={'portable','meow_rust_tunnel.dll','meowx-helper.exe','meowx-tun.exe'}
root=Path('build/windows/x64/runner/Release')
root.mkdir(parents=True)
with zipfile.ZipFile(old) as z:
 assert z.testzip() is None
 for entry in z.infolist():
  if entry.is_dir():continue
  f=Path(entry.filename)
  assert not f.is_absolute() and len(f.parts)>1 and f.parts[0]=='MeowXRust' and '..' not in f.parts and ':' not in entry.filename
  rel=Path(*f.parts[1:])
  if str(rel).lower() in skip:continue
  dest=root/rel
  dest.parent.mkdir(parents=True,exist_ok=True)
  with z.open(entry) as src,dest.open('xb') as dst:shutil.copyfileobj(src,dst)
assert (root/'MeowXRust.exe').exists() and (root/'data/app.so').exists()
print('Reused unmodified Windows Rust application',digest)
