"""Real image-only PDF OCR, human approval, retry/lease/privacy and reconciliation."""
from concurrent.futures import ThreadPoolExecutor
import json,secrets,sys,subprocess
from uuid import uuid4
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError
from app.main import app
from app.config import ROOT,required
from app.db import engine,worker_engine,mongo_client
from app.ocr_worker import process_one,flush_audit
from app.ocr_pipeline import languages,run_ocr
from app.vault_storage import Storage,BUCKET
from app.vault_service import canonical
from app.reconcile import reconcile
from app.seed import demo_id

sys.path.insert(0,str(ROOT/'scripts'))
from make_scanned_fixtures import make

@pytest.fixture(scope='module')
def scans():
    make()
    folder=ROOT/'data/scanned-fixtures'
    for version in (1,2):
        assert not subprocess.check_output(['pdftotext',str(folder/f'order-v{version}-eng-scanned.pdf'),'-']).strip()
    return folder

def login(client,role='advocate'):
    r=client.post('/api/auth/login',json={'email':f'{role}@lexledger.example.invalid','password':required('DEMO_PASSWORD')})
    assert r.status_code==200,r.text

@pytest.fixture
def client():
    with TestClient(app,headers={'X-LexLedger-Request':'1'}) as c:
        login(c);yield c

@pytest.fixture
def scenario(client):
    case=client.post('/api/cases',json={'court_id':str(demo_id('court')),'case_no':'PH4-SYNTHETIC-'+str(uuid4()),'case_type':'civil','filed_on':'2026-01-01'}).json()['case_id']
    assert client.post('/api/cases/'+case+'/advocates',json={'advocate_id':str(demo_id('advocate-profile')),'role':'lead','valid_from':'2026-01-01'}).status_code==201
    hearing=client.post('/api/cases/'+case+'/hearings',json={'hearing_date':'2027-03-05','judge':'Fictitious OCR Judge','next_date':'2027-04-01'}).json()['hearing_id']
    return {'case':case,'hearing':hearing}

def upload(client,scenario,scans,version=1,doc=None):
    metadata={'doc_id':doc,'expected_version':version-1} if doc else {'case_id':scenario['case'],'title':'Scanned fictitious order','privilege_level':'privileged'}
    response=client.post('/api/vault/uploads/'+str(uuid4()),data={'metadata':json.dumps(metadata)},files={'file':('scanned.pdf',(scans/f'order-v{version}-eng-scanned.pdf').read_bytes(),'application/pdf')})
    assert response.status_code==201,response.text
    d=response.json()['doc_id'];job=next(j for j in client.get('/api/documents/'+d).json()['jobs'] if j['version']==version)
    result=process_one(job['job_id'])
    assert result and result['state']=='completed',result
    response=client.get(f'/api/documents/{d}/analysis?version={version}')
    assert response.status_code==200,response.text
    return d,response.json(),job['job_id']

def hearing_fact(analysis):return next(f for f in analysis['facts'] if f['fact_type']=='hearing')
def decision(analysis,scenario,reason='Checked scanned source page'):
    h=next(h for h in analysis['hearings'] if h['hearing_id']==scenario['hearing'])
    return {'decision':'approved','reason':reason,'target_hearing_id':h['hearing_id'],'expected_revision_id':h['revision_id']}

def test_real_ocr_v1_v2_pending_cause_list_approval_asof_replay(client,scenario,scans):
    d,a1,j1=upload(client,scenario,scans)
    f1=hearing_fact(a1)
    assert f1['proposed_value']['hearing_date']=='2027-03-12'
    assert f1['source_page']==1 and f1['confidence_available'] and f1['confidence']>0.5
    assert '12 March' in f1['source_excerpt']
    assert a1['result']['pages'][0]['method']=='tesseract_raster_ocr'
    assert any(f['fact_type']=='statute' for f in a1['facts'])
    approve1=client.post('/api/facts/'+f1['fact_id']+'/review',json=decision(a1,scenario))
    assert approve1.status_code==200,approve1.text
    revision1=client.get(f"/api/cases/{scenario['case']}/hearings/{scenario['hearing']}/history").json()[-1]
    assert revision1['hearing_date']=='2027-03-12' and revision1['version']==1 and revision1['source_page']==1
    d,a2,j2=upload(client,scenario,scans,2,d)
    f2=hearing_fact(a2)
    cause=next(h for h in client.get('/api/dashboard').json()['cause_list'] if h['hearing_id']==scenario['hearing'])
    assert cause['hearing_date']=='2027-03-12' and f2['status']=='pending'
    timeline=client.get('/api/cases/'+scenario['case']+'/timeline')
    assert timeline.status_code==200,timeline.text
    assert next(f for f in timeline.json()['facts'] if f['fact_id']==f2['fact_id'])['date_conflict']
    diff=client.get(f'/api/documents/{d}/diff?from_version=1&to_version=2').json()
    assert diff['hearing_date_changed'] and '19 March' in '\n'.join(diff['lines'])
    body=decision(a2,scenario)
    approved=client.post('/api/facts/'+f2['fact_id']+'/review',json=body)
    assert approved.status_code==200,approved.text
    replay=client.post('/api/facts/'+f2['fact_id']+'/review',json=body)
    assert replay.status_code==200 and replay.json()['replayed']
    history=client.get(f"/api/cases/{scenario['case']}/hearings/{scenario['hearing']}/history").json();revision2=history[-1]
    assert len(history)==3 and revision2['hearing_date']=='2027-03-19'
    for known,version,date in ((revision1['recorded_at'],1,'2027-03-12'),(revision2['recorded_at'],2,'2027-03-19')):
        r=client.get('/api/hearings/'+scenario['hearing']+'/as-of',params={'known_time':known,'effective_time':revision2['effective_at']})
        assert r.status_code==200,r.text
        assert (r.json()['hearing_date'],r.json()['version'],r.json()['source_page'])==(date,version,1)
        assert r.json()['doc_id']==d and r.json()['source_entry_id']
    before=len(a2['facts'])
    assert client.post(f'/api/documents/{d}/versions/2/ocr',json={'language':'eng'}).status_code==200
    assert process_one(j2)['state']=='completed'
    again=client.get(f'/api/documents/{d}/analysis?version=2').json()
    assert len(again['facts'])==before and hearing_fact(again)['fact_id']==f2['fact_id'] and hearing_fact(again)['status']=='approved'
    with engine().connect() as c:
        assert c.scalar(text('SELECT count(*) FROM hearing_date_revisions WHERE pending_fact_id=:f'),{'f':f2['fact_id']})==1
        assert c.scalar(text("SELECT count(*) FROM custody_events WHERE doc_id=:d AND version=2 AND action='annotated'"),{'d':d})==1
        assert c.scalar(text('SELECT verify_custody(:d)'),{'d':d})

def test_privilege_and_assigned_advocate_enforcement(client,scenario,scans):
    d,analysis,job=upload(client,scenario,scans);f=hearing_fact(analysis);body=decision(analysis,scenario)
    for role in ('client','paralegal','auditor'):
        assert client.post('/api/cases/'+scenario['case']+'/members',json={'user_id':str(demo_id(role)),'access_level':'read'}).status_code==200
    for role in ('client','paralegal','auditor'):
        login(client,role)
        assert client.get(f'/api/documents/{d}/analysis?version=1').status_code==404
        assert client.post('/api/facts/'+f['fact_id']+'/review',json=body).status_code==404
        timeline=client.get('/api/cases/'+scenario['case']+'/timeline').json()
        assert not timeline['facts'] and '12 March' not in json.dumps(timeline)
    login(client,'admin')
    assert client.get(f'/api/documents/{d}/analysis?version=1').status_code==200
    assert client.post('/api/facts/'+f['fact_id']+'/review',json=body).status_code==403

def test_ambiguous_target_reject_and_statute_approval(client,scenario,scans):
    second=client.post('/api/cases/'+scenario['case']+'/hearings',json={'hearing_date':'2027-03-06','judge':'Second fictitious judge','next_date':'2027-04-01'}).json()['hearing_id']
    d,a,j=upload(client,scenario,scans);f=hearing_fact(a)
    assert len(a['hearings'])==2
    assert client.post('/api/facts/'+f['fact_id']+'/review',json={'decision':'approved','reason':'No target'}).status_code==422
    rejected=client.post('/api/facts/'+f['fact_id']+'/review',json={'decision':'rejected','reason':'Ambiguous source; do not change official records'})
    assert rejected.status_code==200,rejected.text
    statute=next(f for f in a['facts'] if f['fact_type']=='statute')
    assert client.post('/api/facts/'+statute['fact_id']+'/review',json={'decision':'approved','reason':'Checked statute reference'}).status_code==200
    data=client.get('/api/cases/'+scenario['case']).json()
    assert any(s['section']=='9' for s in data['statutes'])
    assert {h['hearing_date'] for h in data['hearings']}=={'2027-03-05','2027-03-06'}

def test_hash_before_ocr_failure_retry_and_lease_fencing(client,scenario,scans):
    response=client.post('/api/vault/uploads/'+str(uuid4()),data={'metadata':json.dumps({'case_id':scenario['case'],'title':'Hash check PDF'})},files={'file':('scan.pdf',(scans/'order-v1-eng-scanned.pdf').read_bytes(),'application/pdf')})
    d=response.json()['doc_id'];uid=response.json()['upload_id'];job=client.get('/api/documents/'+d).json()['jobs'][0]['job_id']
    with Storage() as storage:
        chunks=storage.db[BUCKET+'.chunks'];row=chunks.find_one({'files_id':uid,'n':0});original=row['data']
        try:
            data=bytearray(original);data[10]^=1
            from bson import Binary
            chunks.update_one({'_id':row['_id']},{'$set':{'data':Binary(bytes(data))}})
            assert process_one(job)['state']=='failed'
            assert client.get(f'/api/documents/{d}/analysis?version=1').json()['result'] is None
        finally:chunks.update_one({'_id':row['_id']},{'$set':{'data':original}})
    assert client.post(f'/api/documents/{d}/versions/1/ocr',json={'language':'eng'}).status_code==200
    with worker_engine().begin() as c:
        claim=c.scalar(text('SELECT ocr.claim(:id)'),{'id':job})
    with worker_engine().begin() as c:
        assert c.scalar(text('SELECT ocr.claim(:id)'),{'id':job}) is None
        with pytest.raises(DBAPIError):
            with c.begin_nested():c.execute(text('SELECT ocr.heartbeat(:id,:token)'),{'id':job,'token':uuid4()})
    # Simulate worker crash/lease expiry on disposable record; reclaim through normal lease logic.
    with engine().begin() as c:c.execute(text("UPDATE job_outbox SET lease_expires_at=clock_timestamp()-interval '1 second' WHERE job_id=:id"),{'id':job})
    assert process_one(job)['state']=='completed'
    with worker_engine().connect() as c:
        with pytest.raises(DBAPIError):c.execute(text('SELECT * FROM users'))

@pytest.mark.parametrize('language',['hin','kan'])
def test_optional_indic_scanned_fixture(scans,language):
    if language not in languages():pytest.skip(language+' traineddata is not installed')
    pages=run_ocr((scans/f'{language}-scanned.pdf').read_bytes(),'application/pdf',language)
    assert pages[0]['text'].strip()

def test_reconciliation_missing_orphan_mismatch_and_audit(client,scenario,scans):
    d,a,j=upload(client,scenario,scans);flush_audit()
    with engine().connect() as c:registry=c.execute(text('SELECT * FROM analysis_results WHERE doc_id=:d'),{'d':d}).mappings().one()
    key=registry['analysis_key']
    with mongo_client() as mongo:
        collection=mongo[required('MONGO_DB')].document_analysis
        original=collection.find_one({'_id':key});orphan='disposable-orphan-'+str(uuid4())
        try:
            collection.delete_one({'_id':key})
            assert any(i['kind']=='missing' and i['id']==key for i in reconcile(False)['issues'])
            collection.insert_one(original)
            collection.update_one({'_id':key},{'$set':{'payload.pages.0.text':'TAMPERED DISPOSABLE TEXT'}})
            assert any(i['kind']=='hash_mismatch' and i['id']==key for i in reconcile(False)['issues'])
            assert client.get(f'/api/documents/{d}/analysis?version=1').status_code==409
            collection.insert_one({'_id':orphan,'doc_id':orphan,'version':1,'sha256':'0'*64,'pipeline_version':'test','language':'eng','payload':{}})
            assert any(i['kind']=='orphan' and i['id']==orphan for i in reconcile(False)['issues'])
        finally:
            collection.replace_one({'_id':key},original,upsert=True);collection.delete_one({'_id':orphan})


def test_concurrent_approval_and_stale_review_base(client,scenario,scans):
    d,a,j=upload(client,scenario,scans);f=hearing_fact(a);body=decision(a,scenario)
    def approve(_):
        with TestClient(app,headers={'X-LexLedger-Request':'1'}) as other:
            login(other)
            return other.post('/api/facts/'+f['fact_id']+'/review',json=body)
    with ThreadPoolExecutor(max_workers=2) as pool:responses=list(pool.map(approve,range(2)))
    assert [r.status_code for r in responses]==[200,200]
    assert sorted(r.json()['replayed'] for r in responses)==[False,True]
    d,a2,j2=upload(client,scenario,scans,2,d);f2=hearing_fact(a2)
    stale=client.post('/api/facts/'+f2['fact_id']+'/review',json=body)
    assert stale.status_code==409,stale.text
    assert hearing_fact(client.get(f'/api/documents/{d}/analysis?version=2').json())['status']=='pending'
    assert client.post('/api/facts/'+f2['fact_id']+'/review',json=decision(a2,scenario)).status_code==200


def test_disposable_gridfs_and_audit_reconciliation(client,scenario,scans):
    d,a,j=upload(client,scenario,scans)
    while flush_audit():pass
    with engine().connect() as c:
        grid_id=str(c.scalar(text('SELECT gridfs_id FROM version_blobs WHERE doc_id=:d'),{'d':d}))
        event_id=str(c.scalar(text('SELECT event_id FROM activity_events WHERE doc_id=:d LIMIT 1'),{'d':d}))
    with Storage() as storage:
        files=storage.db[BUCKET+'.files'];chunks=storage.db[BUCKET+'.chunks']
        original=files.find_one({'_id':grid_id});chunk=chunks.find_one({'files_id':grid_id,'n':0})
        orphan=str(uuid4())
        try:
            files.delete_one({'_id':grid_id})
            assert any(i['kind']=='missing' and i['store']=='gridfs' and i['id']==grid_id for i in reconcile(False)['issues'])
            files.insert_one(original)
            from bson import Binary
            changed=bytearray(chunk['data']);changed[10]^=1
            chunks.update_one({'_id':chunk['_id']},{'$set':{'data':Binary(bytes(changed))}})
            assert any(i['kind']=='hash_mismatch' and i['id']==grid_id for i in reconcile(False)['issues'])
            storage.fs.put(b'DISPOSABLE ORPHAN',_id=orphan)
            assert any(i['kind']=='orphan' and i['id']==orphan for i in reconcile(False)['issues'])
        finally:
            files.replace_one({'_id':grid_id},original,upsert=True)
            chunks.update_one({'_id':chunk['_id']},{'$set':{'data':chunk['data']}})
            storage.fs.delete(orphan)
    with mongo_client() as mongo:
        collection=mongo[required('MONGO_DB')].activity_events;original=collection.find_one({'_id':event_id})
        assert original
        try:
            collection.delete_one({'_id':event_id})
            assert any(i['kind']=='missing' and i['store']=='audit' and i['id']==event_id for i in reconcile(False)['issues'])
            collection.insert_one(original)
            collection.update_one({'_id':event_id},{'$set':{'payload.action':'DISPOSABLE ALTERATION'}})
            assert any(i['kind']=='hash_mismatch' and i['store']=='audit' and i['id']==event_id for i in reconcile(False)['issues'])
        finally:collection.replace_one({'_id':event_id},original,upsert=True)
