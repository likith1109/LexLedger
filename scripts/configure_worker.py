"""Configure the independent, restricted background-worker database login."""
from pathlib import Path
import os, secrets, sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.config import ROOT, required
from app.db import engine
from sqlalchemy.engine import make_url

if os.environ.get('WORKER_DATABASE_URL') and 'replace_with' not in os.environ['WORKER_DATABASE_URL']:
    print('Existing worker credential preserved.')
else:
    secret=secrets.token_urlsafe(32)
    with engine().begin() as c:
        c.exec_driver_sql('ALTER ROLE lexledger_worker PASSWORD %s',(secret,))
    url=make_url(required('DATABASE_URL')).set(username='lexledger_worker',password=secret)
    path=ROOT/'.env'
    lines=[line for line in path.read_text().splitlines() if not line.startswith('WORKER_DATABASE_URL=')]
    path.write_text('\n'.join(lines)+ '\nWORKER_DATABASE_URL='+url.render_as_string(hide_password=False)+'\n')
    path.chmod(0o600)
    print('Restricted worker credential configured in ignored .env (0600).')
