from pathlib import Path
import subprocess,hashlib
def git(*args):return subprocess.check_output(['git','-c','core.autocrlf=false',*args]).decode().strip()
p=Path(__file__).resolve().parent/'client.patch'
assert git('rev-parse','HEAD')=='564b11cdf4aead240a1d92125c9a15d85c98bb3a'
assert git('-C','core/Clash.Meta','rev-parse','HEAD')=='1e5c63e018d8a3460bcc4eae9409520ec066f33f'
s=p.read_bytes().replace(b'\r\n',b'\n')
assert hashlib.sha256(s).hexdigest()=='93103bf26d222b873911f2c59aa495f34cb1b8f34b0436d528611681c9cdfc0b'
p.write_bytes(s)
git('apply','--cached','--whitespace=nowarn',str(p))
actual=git('write-tree')
assert actual=='905013e47837633046ee96aa148b9a735c83e35f',actual
for changed in git('diff','--cached','--name-only').splitlines():
 git('checkout-index','--force','--',changed)
assert 'X-MeowX-Device-Key' in Path('lib/meowx/config/subscription_device.dart').read_text(encoding='utf8')
print('Verified desktop integration b7565ecad2203cdfd422f5476d7936379ce78ba3',actual)
