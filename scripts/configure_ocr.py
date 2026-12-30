"""Use downloaded project-local traineddata without changing system packages."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
folder=root/'data/tessdata'
if not all((folder/(lang+'.traineddata')).is_file() for lang in ('eng','hin','kan')):
    raise SystemExit('Install system packs or download eng/hin/kan to data/tessdata first; see Phase 5 guide.')
path=root/'.env';lines=[l for l in path.read_text().splitlines() if not l.startswith('TESSDATA_PREFIX=')]
path.write_text('\n'.join(lines)+'\nTESSDATA_PREFIX='+str(folder)+'\n');path.chmod(0o600)
print('Configured project-local eng/hin/kan traineddata path in ignored .env.')
