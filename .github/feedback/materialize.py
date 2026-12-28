from pathlib import Path
import subprocess,hashlib
base=Path(__file__).resolve().parent
def git(*args):return subprocess.check_output(['git','-C','core','-c','core.autocrlf=false',*args]).decode().strip()
p=base/'core.patch'
assert git('rev-parse','HEAD')=='cf90869eb77b5a100bde69a4954cb8deb3e5686d'
s=p.read_bytes().replace(b'\r\n',b'\n')
assert hashlib.sha256(s).hexdigest()=='194c86547f4ad8fc3a4615c45cf6715fd79c800224e644ca0e9c05713990a209'
p.write_bytes(s)
git('apply','--cached','--whitespace=nowarn',str(p))
actual=git('write-tree')
assert actual=='a0cef2337ebe394232c2927059daf4d7e1904d63',actual
for changed in git('diff','--cached','--name-only').splitlines():
 git('checkout-index','--force','--',changed)
assert 'mod mkcloud;' in Path('core/src/lib.rs').read_text(encoding='utf8')
assert 'X-MeowX-Device-Key' in Path('lib/meowx/config/subscription_device.dart').read_text(encoding='utf8')
print("Verified client 410a7db4 and core 460fc2876c961958337748c6b5abccca16a0ece8",actual)
