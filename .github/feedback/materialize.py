from pathlib import Path
import subprocess,hashlib
base=Path(__file__).resolve().parent
def git(*args):return subprocess.check_output(['git','-C','core','-c','core.autocrlf=false',*args]).decode().strip()
p=base/'core.patch'
assert git('rev-parse','HEAD')=='cf90869eb77b5a100bde69a4954cb8deb3e5686d'
s=p.read_bytes().replace(b'\r\n',b'\n')
assert hashlib.sha256(s).hexdigest()=='128cb9918534865e0664505c87f8988c57713a7802096286fe7d16ee6de9f901'
p.write_bytes(s)
git('apply','--cached','--whitespace=nowarn',str(p))
actual=git('write-tree')
assert actual=='ce37ae3e9f6ba0867411b7cb6513bf9d3cc68fad',actual
for changed in git('diff','--cached','--name-only').splitlines():
 git('checkout-index','--force','--',changed)
assert 'mod mkcloud;' in Path('core/src/lib.rs').read_text(encoding='utf8')
assert 'X-MeowX-Device-Key' in Path('lib/meowx/config/subscription_device.dart').read_text(encoding='utf8')
print("Verified client 30340d7 and core acadeeaac9f0a79149016d55beebe9b56a96178f",actual)
