"""Download official tessdata_fast packs with recorded checksums to ignored data/."""
import hashlib,shutil,urllib.request
from pathlib import Path
root=Path(__file__).resolve().parents[1];folder=root/'data/tessdata';folder.mkdir(parents=True,exist_ok=True)
expected={'hin':'4c73ffc59d497c186b19d1e90f5d721d678ea6b2e277b719bee4e2af12271825','kan':'bd31e6b6ae93271e3bcf5383d306d8eefbb91542937cd6d735a5930c970e61d8'}
for lang,digest in expected.items():
 path=folder/(lang+'.traineddata')
 if not path.exists():
  with urllib.request.urlopen('https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/main/'+lang+'.traineddata',timeout=60) as response:data=response.read()
  if hashlib.sha256(data).hexdigest()!=digest:raise SystemExit('Upstream pack changed; review and pin a release before accepting it.')
  path.write_bytes(data)
 assert hashlib.sha256(path.read_bytes()).hexdigest()==digest
 print(lang,'verified',digest)
source=Path('/usr/share/tesseract/tessdata/eng.traineddata')
if not (folder/'eng.traineddata').exists():shutil.copyfile(source,folder/'eng.traineddata')
print('English copied from system package; all local pack hashes are recorded by verify_languages.py.')
