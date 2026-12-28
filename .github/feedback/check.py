from pathlib import Path
import subprocess,hashlib
def git(*args):return subprocess.check_output(['git','-c','core.autocrlf=false',*args]).decode().strip()
p=Path(__file__).resolve().parent/'client.patch'
assert git('rev-parse','HEAD')=='564b11cdf4aead240a1d92125c9a15d85c98bb3a'
assert git('-C','core/Clash.Meta','rev-parse','HEAD')=='1e5c63e018d8a3460bcc4eae9409520ec066f33f'
s=p.read_bytes().replace(b'\r\n',b'\n')
assert hashlib.sha256(s).hexdigest()=='a374b8e9cb85b88f0235e9eba2201017670ce5763aed24ba4005cf5a2645431b'
p.write_bytes(s)
git('apply','--cached','--whitespace=nowarn',str(p))
actual=git('write-tree')
assert actual=='db6efd89a13e451da69e7980c899cbe036705f21',actual
for changed in git('diff','--cached','--name-only').splitlines():
 git('checkout-index','--force','--',changed)
assert 'X-MeowX-Device-Key' in Path('lib/meowx/config/subscription_device.dart').read_text(encoding='utf8')
print('Verified desktop integration d7a5c00866e362f69489ff3b42580809474a4498',actual)
