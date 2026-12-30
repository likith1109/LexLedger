"""Actual image-only OCR quality; character recognition and extraction reported separately."""
import json,sys,subprocess,hashlib
from pathlib import Path
from difflib import SequenceMatcher
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.config import ROOT
from app.ocr_pipeline import languages,run_ocr,extract
sys.path.insert(0,str(ROOT/'scripts'))
from make_scanned_fixtures import make
make();folder=ROOT/'data/scanned-fixtures';manifest=json.loads((folder/'manifest.json').read_text());available=languages();result=[]
for lang in ('eng','hin','kan'):
    path=folder/('order-v1-eng-scanned.pdf' if lang=='eng' else lang+'-scanned.pdf')
    assert not subprocess.check_output(['pdftotext',str(path),'-']).strip()
    if lang not in available:result.append({'language':lang,'available':False,'verified':False});continue
    pages=run_ocr(path.read_bytes(),'application/pdf',lang);candidates=extract(pages)
    expected='Next hearing date: 12 March 2027.' if lang=='eng' else manifest[lang]['expected_text']
    actual=next((p['text'] for p in pages),'');normalized=lambda s:''.join(s.split())
    ratio=SequenceMatcher(None,normalized(expected),normalized(actual)).ratio() if lang!='eng' else float(expected in actual)
    result.append({'language':lang,'available':True,'image_only':True,'recognized_text':actual,'expected_text':expected,'character_similarity':round(ratio,4),
                   'nonempty_ocr_verified':bool(actual.strip()),'extracted_candidates':candidates,
                   'extraction_quality':'English known date and statute asserted' if lang=='eng' else 'Native-language hearing/statute semantics unsupported; fixture only verifies OCR recognition'})
    if lang=='eng':assert any(c['value'].get('hearing_date')=='2027-03-12' for c in candidates)
    else:assert actual.strip()
output={'available':available,'results':result,'pack_sha256':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in (ROOT/'data/tessdata').glob('*.traineddata')}}
(ROOT/'data/language-verification.json').write_text(json.dumps(output,ensure_ascii=False,indent=2));print(json.dumps(output,ensure_ascii=False,indent=2))
