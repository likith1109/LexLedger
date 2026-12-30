"""Generate disposable, valid single-page synthetic PDFs without third-party tools."""
from pathlib import Path


def pdf(message):
    escaped=message.replace('\\','\\\\').replace('(','\\(').replace(')','\\)')
    stream=f'BT /F1 14 Tf 50 750 Td ({escaped}) Tj ET\n'.encode('ascii')
    objects=[b'<< /Type /Catalog /Pages 2 0 R >>', b'<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
             b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
             b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
             b'<< /Length '+str(len(stream)).encode()+b' >>\nstream\n'+stream+b'endstream']
    body=b'%PDF-1.4\n'; offsets=[0]
    for index,obj in enumerate(objects,1):
        offsets.append(len(body));body+=f'{index} 0 obj\n'.encode()+obj+b'\nendobj\n'
    xref=len(body)
    body+=f'xref\n0 {len(objects)+1}\n0000000000 65535 f \n'.encode()
    body+=b''.join(f'{offset:010d} 00000 n \n'.encode() for offset in offsets[1:])
    return body+f'trailer\n<< /Size {len(objects)+1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n'.encode()


if __name__=='__main__':
    folder=Path(__file__).resolve().parents[1]/'data'/'demo-pdfs'
    folder.mkdir(parents=True,exist_ok=True)
    for version,day in ((1,12),(2,19)):
        path=folder/f'synthetic-order-v{version}.pdf'
        path.write_bytes(pdf(f'FICTITIOUS TRAINING ONLY - Order v{version}: hearing {day} March 2027.'))
        print(path)
