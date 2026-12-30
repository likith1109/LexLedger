"""Global worker across two cases in an isolated verification database only."""
import os,sys,json,time,subprocess
from pathlib import Path
from datetime import date
from uuid import uuid4
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.config import ROOT,required
from app.db import engine
from app.main import app
from app.seed import demo_id
from fastapi.testclient import TestClient
from sqlalchemy import text
from sqlalchemy.engine import make_url
assert make_url(required('DATABASE_URL')).database.startswith('lexledger_verify_'),'Use disposable verification DB only'
jobs=[];cases=[]
with TestClient(app,headers={'X-LexLedger-Request':'1'}) as client:
    assert client.post('/api/auth/login',json={'email':'advocate@lexledger.example.invalid','password':required('DEMO_PASSWORD')}).status_code==200
    for i in (1,2):
        r=client.post('/api/cases',json={'court_id':str(demo_id('court')),'case_no':'NORMAL-WORKER-'+str(uuid4()),'case_type':'civil','filed_on':date.today().isoformat()});assert r.status_code==201
        cid=r.json()['case_id'];cases.append(cid)
        r=client.post('/api/vault/uploads/'+str(uuid4()),data={'metadata':json.dumps({'case_id':cid,'title':'Normal global OCR '+str(i)})},files={'file':('scan.pdf',(ROOT/f'data/scanned-fixtures/order-v{i}-eng-scanned.pdf').read_bytes(),'application/pdf')});assert r.status_code==201
        d=r.json()['doc_id'];jobs.append(client.get('/api/documents/'+d).json()['jobs'][0]['job_id'])
worker=subprocess.Popen([sys.executable,'-m','app.ocr_worker'],env=os.environ.copy(),stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
try:
    deadline=time.monotonic()+120
    while time.monotonic()<deadline:
        with engine().connect() as c:
            states=[c.scalar(text('SELECT status FROM job_outbox WHERE job_id=:j'),{'j':j}) for j in jobs]
        if states==['succeeded','succeeded']:break
        time.sleep(.5)
    assert states==['succeeded','succeeded'],states
    with engine().connect() as c:
        values=[c.scalar(text("SELECT proposed_value->>'hearing_date' FROM pending_facts WHERE doc_id=(SELECT doc_id FROM job_outbox WHERE job_id=:j) AND fact_type='hearing'"),{'j':j}) for j in jobs]
    assert values==['2027-03-12','2027-03-19'],values
    print(json.dumps({'worker_mode':'normal global queue; no job/case selector','distinct_cases':len(set(cases)),'states':states,'extracted_dates':values}))
finally:
    worker.terminate()
    try:worker.wait(timeout=10)
    except subprocess.TimeoutExpired:worker.kill();worker.wait()
