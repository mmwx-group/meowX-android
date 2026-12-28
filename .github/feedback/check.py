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

q=p.with_name('relay.patch')
content=q.read_bytes().replace(b'\r\n',b'\n')
assert hashlib.sha256(content).hexdigest()=="344b6fb8fffe2d7b02173bf1fc4c303f26b2cabfa38147b5adac0cf286e68d7c"
q.write_bytes(content)
def c(*args):return git('-C','core/Clash.Meta',*args)
c('apply','--cached','--whitespace=nowarn',str(q))
assert c('write-tree')=='53ab8b93c37614c0447370ae7e5a249780889349'
for f in c('diff','--cached','--name-only').splitlines():
 c('checkout-index','--force','--',f)
git('update-index','--cacheinfo','160000,1e49f02374aee78e1eee7165399eed5f0534b7d4,core/Clash.Meta')
assert git('write-tree')=='fb1ae613b4f1f1ef3ccaf6045adb3632ea10a331'
print('Verified desktop integration ea760067 / 1e49f023',git('write-tree'),c('write-tree'))
