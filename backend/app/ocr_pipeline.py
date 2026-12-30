"""Real page OCR plus explicitly limited, source-cited rules. No model inference."""
import csv, io, re, subprocess, tempfile
from datetime import datetime
from pathlib import Path
from PIL import Image
from .vault_service import canonical
from .vault_storage import sha256

PIPELINE='phase4-rules-v1'
MAX_PAGES=20


def languages():
    return subprocess.run(['tesseract','--list-langs'],capture_output=True,text=True,check=True,timeout=10).stdout.splitlines()[1:]


def run_ocr(data,mime,language='eng',heartbeat=lambda:None):
    if not set(language.split('+'))<=set(languages()):
        raise ValueError('Requested Tesseract language packs are not installed')
    pages=[]
    with tempfile.TemporaryDirectory(prefix='lexledger-ocr-') as folder:
        root=Path(folder)
        if mime=='text/plain':
            return [{'page':1,'text':data.decode('utf-8'),'method':'native_utf8_text','ocr_confidence':None}]
        if mime=='application/pdf':
            source=root/'source.pdf';source.write_bytes(data)
            info=subprocess.run(['pdfinfo',str(source)],capture_output=True,text=True,check=True,timeout=20).stdout
            count=int(re.search(r'^Pages:\s+(\d+)',info,re.M).group(1))
            if count>MAX_PAGES: raise ValueError('PDF exceeds the 20-page OCR limit')
            subprocess.run(['pdftoppm','-r','150','-scale-to','2400','-png',str(source),str(root/'page')],capture_output=True,check=True,timeout=90)
            images=sorted(root.glob('page-*.png'))
        else:
            with Image.open(io.BytesIO(data)) as image:
                if image.width*image.height>40_000_000: raise ValueError('Image exceeds OCR pixel limit')
                image.thumbnail((2400,2400));image.convert('RGB').save(root/'page-1.png')
            images=[root/'page-1.png']
        for number,image in enumerate(images,1):
            heartbeat()
            tsv=subprocess.run(['tesseract',str(image),'stdout','-l',language,'--psm','6','-c','tessedit_create_tsv=1'],capture_output=True,text=True,check=True,timeout=90).stdout
            if not tsv.startswith('level\t'):raise ValueError('Tesseract did not return TSV output')
            lines={};conf=[]
            for row in csv.DictReader(io.StringIO(tsv),delimiter='\t'):
                word=(row.get('text') or '').strip()
                if not word: continue
                key=(row['block_num'],row['par_num'],row['line_num'])
                lines.setdefault(key,[]).append(word)
                score=float(row['conf'])
                if score>=0: conf.append(score/100)
            pages.append({'page':number,'text':'\n'.join(' '.join(words) for words in lines.values()),
                          'method':'tesseract_raster_ocr','ocr_confidence':round(sum(conf)/len(conf),4) if conf else None})
    return pages


def extract(pages):
    candidates=[]
    for page in pages:
        text=page['text'];page['entities']=[];page['clauses']=[];page['risk_flags']=[]
        for line in text.splitlines():
            excerpt=line.strip()[:1000]
            found=[]
            if re.search(r'\bhearing\b',line,re.I):
                for match in re.finditer(r'\b(\d{1,2})\s+(January|February|March|April|May|June|July|August|September|October|November|December)\s+(20\d{2})\b',line,re.I):
                    try: value=datetime.strptime(match.group(0).title(),'%d %B %Y').date().isoformat()
                    except ValueError: continue
                    found.append(('hearing',{'hearing_date':value},'hearing_date_regex_v1'))
            for match in re.finditer(r'\bSection\s+(\d+[A-Za-z0-9()\-]*)\s+of\s+(?:the\s+)?([A-Za-z][A-Za-z \-]{1,100}?\bAct(?:\s+20\d{2})?)',line,re.I):
                found.append(('statute',{'section':match.group(1),'act_name':match.group(2).strip()},'statute_reference_regex_v1'))
            for kind,value,method in found:
                item={'fact_type':kind,'value':value,'page':page['page'],'excerpt':excerpt,'method':method,
                      'confidence':page['ocr_confidence'],'confidence_kind':'mean OCR word confidence; not fact correctness'}
                item['key']=sha256(canonical({k:item[k] for k in ('fact_type','value','page','excerpt','method')}).encode())
                candidates.append(item)
            entity=re.match(r'^(Court|Judge|Party)\s*:\s*(.+)$',line,re.I)
            if entity: page['entities'].append({'type':entity.group(1).lower(),'value':entity.group(2),'page':page['page'],'excerpt':excerpt,'method':'labeled_entity_rule_v1','confidence':None})
            for keyword in ('indemnity','termination','liability','confidentiality'):
                if re.search(r'\b'+keyword+r'\b',line,re.I):
                    page['clauses'].append({'type':keyword,'page':page['page'],'excerpt':excerpt,'method':'keyword_clause_rule_v1','confidence':None})
            if re.search(r'\bunlimited liability\b|\bwaiv(?:e|es)\b.*\bright',line,re.I):
                page['risk_flags'].append({'label':'Human review suggested by keyword rule','page':page['page'],'excerpt':excerpt,'method':'risk_keyword_rule_v1','confidence':None})
    return list({c['key']:c for c in candidates}.values())
