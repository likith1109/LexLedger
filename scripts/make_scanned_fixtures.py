"""Render real image-only PDFs. No PDF text layer is written."""
from pathlib import Path
import subprocess,json
from PIL import Image,ImageDraw,ImageFont,features

ROOT=Path(__file__).resolve().parents[1]


def make():
    folder=ROOT/'data'/'scanned-fixtures';folder.mkdir(parents=True,exist_ok=True)
    font_path=subprocess.check_output(['fc-match','-f','%{file}','Noto Sans'],text=True).strip()
    font=ImageFont.truetype(font_path,42)
    for version,day in ((1,12),(2,19)):
        image=Image.new('RGB',(1800,2400),'white');draw=ImageDraw.Draw(image)
        lines=[f'FICTITIOUS ORDER V{version} - TRAINING ONLY',f'Next hearing date: {day} March 2027.',
               'Section 9 of the Synthetic Procedure Act 2027.','Court: Fictitious Demo Court',
               'Party: Synthetic Party A','Unlimited liability clause requires human review.']
        for n,line in enumerate(lines):draw.text((100,150+n*130),line,font=font,fill='black')
        path=folder/f'order-v{version}-eng-scanned.pdf';image.save(path,'PDF',resolution=150)
        hidden=subprocess.check_output(['pdftotext',str(path),'-']).decode().strip()
        if hidden:raise RuntimeError('Fixture unexpectedly has a text layer')
        print(path)
    # Indic fixtures use available host fonts. They remain unverified without the language packs.
    for code,family,message in [('hin','Noto Sans Devanagari','यह एक काल्पनिक न्यायालय आदेश है।'),('kan','Noto Sans Kannada','ಇದು ಕಾಲ್ಪನಿಕ ನ್ಯಾಯಾಲಯದ ಆದೇಶವಾಗಿದೆ.')]:
        path=subprocess.check_output(['fc-match','-f','%{file}',family],text=True).strip()
        image=Image.new('RGB',(1800,800),'white');draw=ImageDraw.Draw(image)
        draw.text((80,160),message,font=ImageFont.truetype(path,56),fill='black')
        image.save(folder/f'{code}-scanned.pdf','PDF',resolution=150)
    (folder/'manifest.json').write_text(json.dumps({'eng':{'image_only':True,'dates':['2027-03-12','2027-03-19']},
        'hin':{'expected_text':'यह एक काल्पनिक न्यायालय आदेश है।'},'kan':{'expected_text':'ಇದು ಕಾಲ್ಪನಿಕ ನ್ಯಾಯಾಲಯದ ಆದೇಶವಾಗಿದೆ.'},
        'raqm_shaping_available':features.check_feature('raqm')},ensure_ascii=False,indent=2))

if __name__=='__main__':make()
