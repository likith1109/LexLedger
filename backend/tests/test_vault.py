"""Actual PostgreSQL + MongoDB/GridFS integration using disposable synthetic PDFs."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import secrets
import sys
from uuid import uuid4
import pytest
from bson import Binary
from fastapi.testclient import TestClient
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError
from app.config import ROOT, required
from app.db import engine, runtime_engine
from app.main import app
from app.seed import demo_id
from app.vault import UploadMetadata
from app import vault_service as service
from app.vault_storage import Storage, BUCKET
from app.vault_recovery import recover

sys.path.insert(0,str(ROOT/'scripts'))
from make_demo_pdfs import pdf

HEADERS={'X-LexLedger-Request':'1'}
V1=pdf('FICTITIOUS VAULT TEST - v1 hearing 12 March 2027')
V2=pdf('FICTITIOUS VAULT TEST - v2 hearing 19 March 2027')


def login(client,role='advocate'):
    response=client.post('/api/auth/login',json={'email':f'{role}@lexledger.example.invalid','password':required('DEMO_PASSWORD')})
    assert response.status_code==200,response.text


@pytest.fixture
def client():
    with TestClient(app,headers=HEADERS,raise_server_exceptions=False) as client:
        login(client)
        yield client


@pytest.fixture
def case(client):
    response=client.post('/api/cases',json={'court_id':str(demo_id('court')),'case_no':'VAULT-SYNTHETIC-'+str(uuid4()),'case_type':'civil','filed_on':'2026-01-01'})
    assert response.status_code==201,response.text
    return response.json()['case_id']


def send(client,metadata,data=V1,id=None):
    return client.post('/api/vault/uploads/'+str(id or uuid4()),data={'metadata':json.dumps(metadata)},files={'file':('synthetic.pdf',data,'application/pdf')})


def uploaded(client,case,privilege='standard'):
    response=send(client,{'case_id':case,'title':'Disposable synthetic PDF','privilege_level':privilege})
    assert response.status_code==201,response.text
    return response.json()


def test_clean_upload_retry_v2_and_earlier_bytes(client,case):
    key=uuid4(); metadata={'case_id':case,'title':'Retry preserved v1','privilege_level':'standard'}
    first=send(client,metadata,id=key)
    assert first.status_code==201,first.text
    result=first.json();d=result['doc_id']
    replay=send(client,metadata,id=key)
    assert replay.status_code==201 and replay.json()['replayed']
    assert replay.json()['doc_id']==d and replay.json()['version']==1
    conflict=send(client,metadata,V2,id=key)
    assert conflict.status_code==409
    second=send(client,{'doc_id':d,'expected_version':1},V2)
    assert second.status_code==201 and second.json()['version']==2,second.text
    details=client.get('/api/documents/'+d).json()
    assert [v['version'] for v in details['versions']]==[1,2]
    assert details['versions'][0]['sha256']==hashlib.sha256(V1).hexdigest()
    assert details['versions'][1]['sha256']==hashlib.sha256(V2).hexdigest()
    assert details['versions'][0]['uploaded_by']==str(demo_id('advocate'))
    for version,data in ((1,V1),(2,V2)):
        response=client.get(f'/api/documents/{d}/versions/{version}/content?download=true')
        assert response.status_code==200 and response.content==data
        assert response.headers['x-content-sha256']==hashlib.sha256(data).hexdigest()
    verification=client.post('/api/documents/'+d+'/verify')
    assert verification.status_code==200,verification.text
    body=verification.json()
    assert body['ok'] and all(v['upload_metadata_seal'] for v in body['report']['versions'])
    report=client.get('/api/integrity-reports/'+body['report_id'])
    assert report.status_code==200
    assert hashlib.sha256(report.content).hexdigest()==report.headers['x-report-sha256']==body['report_sha256']
    with engine().connect() as c:
        assert c.scalar(text('SELECT count(*) FROM job_outbox WHERE doc_id=:d'),{'d':d})==2
        assert c.scalar(text("SELECT count(*) FROM custody_events WHERE doc_id=:d AND action='uploaded'"),{'d':d})==2
        assert c.scalar(text('SELECT verify_custody(:d)'),{'d':d})
    history=client.get('/api/documents/'+d+'/custody').json()
    assert {e['action'] for e in history}>={'uploaded','viewed','downloaded','verified'}
    assert all(e['actor_id']==str(demo_id('advocate')) for e in history)


def test_restricted_metadata_bytes_history_and_reports_direct_urls(client,case):
    for role in ('client','paralegal'):
        assert client.post('/api/cases/'+case+'/members',json={'user_id':str(demo_id(role)),'access_level':'write' if role=='paralegal' else 'read'}).status_code==200
    result=uploaded(client,case,'privileged');d=result['doc_id']
    report=client.post('/api/documents/'+d+'/verify').json()['report_id']
    for role in ('client','paralegal'):
        login(client,role)
        for suffix in ('','/custody','/versions/1/content','/versions/1/content?download=true'):
            assert client.get('/api/documents/'+d+suffix).status_code==404
        assert client.post('/api/documents/'+d+'/verify').status_code==404
        assert client.get('/api/integrity-reports/'+report).status_code==404
        assert send(client,{'doc_id':d,'expected_version':1},V2).status_code==403
    login(client,'advocate')
    other=uploaded(client,case)
    assert client.delete('/api/cases/'+case+'/members/'+str(demo_id('client'))).status_code==200
    login(client,'client')
    assert client.get(f"/api/documents/{other['doc_id']}/versions/1/content").status_code==404


def test_runtime_cannot_mutate_ledger_versions_reports_or_blobs(client,case):
    result=uploaded(client,case);d=result['doc_id']
    report=client.post('/api/documents/'+d+'/verify').json()['report_id']
    with runtime_engine().connect() as c:
        outer=c.begin()
        try:
            service.bind(c,client.cookies.get('lexledger_session'))
            for statement in (
                'UPDATE custody_events SET action=\'viewed\' WHERE doc_id=:d',
                'DELETE FROM custody_events WHERE doc_id=:d',
                'UPDATE document_versions SET sha256=repeat(\'0\',64) WHERE doc_id=:d',
                'DELETE FROM version_blobs WHERE doc_id=:d',
                'DELETE FROM integrity_reports WHERE report_id=:r',
                'TRUNCATE custody_events CASCADE'):
                with pytest.raises(DBAPIError) as error:
                    with c.begin_nested(): c.execute(text(statement),{'d':d,'r':report})
                assert error.value.orig.pgcode=='42501'
        finally: outer.rollback()


def test_altered_earlier_version_fails_integrity_and_is_not_served(client,case):
    result=uploaded(client,case);d=result['doc_id']
    assert send(client,{'doc_id':d,'expected_version':1},V2).status_code==201
    with Storage() as storage:
        chunks=storage.db[BUCKET+'.chunks'];row=chunks.find_one({'files_id':result['upload_id'],'n':0})
        original=bytes(row['data']);altered=original.replace(b'12 March',b'99 March')
        assert altered!=original and len(altered)==len(original)
        try:
            chunks.update_one({'_id':row['_id']},{'$set':{'data':Binary(altered)}})
            report=client.post('/api/documents/'+d+'/verify').json()
            assert not report['ok'] and report['report']['chain_ok']
            assert [v['ok'] for v in report['report']['versions']]==[False,True]
            assert client.get(f'/api/documents/{d}/versions/1/content').status_code==409
            assert client.get('/api/integrity-reports/'+report['report_id']).json()['ok'] is False
        finally:
            chunks.update_one({'_id':row['_id']},{'$set':{'data':Binary(original)}})
    assert client.post('/api/documents/'+d+'/verify').json()['ok']


def test_concurrent_actions_cannot_fork_chain(client,case):
    d=uploaded(client,case)['doc_id']
    def download(_): return client.get(f'/api/documents/{d}/versions/1/content?download=true').status_code
    with ThreadPoolExecutor(max_workers=6) as workers:
        assert list(workers.map(download,range(6)))==[200]*6
    with engine().connect() as c:
        rows=c.execute(text('SELECT sequence_no,prev_hash,entry_hash,version,actor_id FROM custody_events WHERE doc_id=:d ORDER BY sequence_no'),{'d':d}).all()
        assert len(rows)==7 and [r[0] for r in rows]==list(range(1,8))
        assert rows[0][1]=='0'*64
        assert all(rows[i][1]==rows[i-1][2] for i in range(1,len(rows)))
        assert all(r[3]==1 and str(r[4])==str(demo_id('advocate')) for r in rows)
        assert c.scalar(text('SELECT verify_custody(:d)'),{'d':d})


def test_competing_version_uploads_serialize_and_clean_loser(client,case):
    d=uploaded(client,case)['doc_id'];keys=[uuid4(),uuid4()]
    def put(i):return send(client,{'doc_id':d,'expected_version':1},pdf(f'FICTITIOUS concurrent candidate {i}'),keys[i])
    with ThreadPoolExecutor(max_workers=2) as workers: responses=list(workers.map(put,range(2)))
    assert sorted(r.status_code for r in responses)==[201,409]
    with engine().connect() as c:
        assert c.scalar(text('SELECT count(*) FROM document_versions WHERE doc_id=:d'),{'d':d})==2
        assert c.scalar(text('SELECT count(*) FROM job_outbox WHERE doc_id=:d'),{'d':d})==2
        assert c.scalar(text('SELECT verify_custody(:d)'),{'d':d})
    with Storage() as storage:
        assert sum(storage.fs.exists(str(id)) for id in keys)==1


def test_failed_initial_filing_rolls_back_every_sql_row_and_cleans_bytes(client,monkeypatch):
    key=uuid4();captured={};original=service.register_sql
    metadata={'new_case':{'court_id':str(demo_id('court')),'case_no':'FAILED-FILING-'+str(uuid4()),'case_type':'civil','filed_on':'2026-01-01'},'title':'Failure rollback PDF'}
    def fail_after_sql(c,id):
        captured.update(original(c,id))
        raise RuntimeError('Injected failure after case/version/ledger/outbox insertion, before COMMIT')
    with monkeypatch.context() as patch:
        patch.setattr(service,'register_sql',fail_after_sql)
        assert send(client,metadata,id=key).status_code==500
    assert client.get('/api/cases/'+captured['case_id']).status_code==404
    with engine().connect() as c:
        for table,column,value in (('cases','case_id',captured['case_id']),('documents','doc_id',captured['doc_id']),('document_versions','doc_id',captured['doc_id']),('custody_events','doc_id',captured['doc_id']),('job_outbox','doc_id',captured['doc_id'])):
            assert c.scalar(text(f'SELECT count(*) FROM {table} WHERE {column}=:id'),{'id':value})==0
        assert c.scalar(text('SELECT state FROM vault.uploads WHERE upload_id=:id'),{'id':key})=='failed'
    with Storage() as storage: assert not storage.fs.exists(str(key))
    retry=send(client,metadata,id=key)
    assert retry.status_code==201,retry.text
    assert client.get('/api/cases/'+retry.json()['case_id']).status_code==200


def test_sql_commit_survives_mongo_finalize_failure(client,case,monkeypatch):
    with monkeypatch.context() as patch:
        def fail(*args): raise RuntimeError('Injected post-commit Mongo outage')
        patch.setattr(Storage,'finalize',fail)
        result=uploaded(client,case)
    with Storage() as storage:
        assert storage.db[BUCKET+'.files'].find_one({'_id':result['upload_id']})['metadata']['staged']
    recovered=recover(0,ids=[result['upload_id']])
    assert recovered['finalized']==1 and recovered['deleted']==0
    assert client.get(f"/api/documents/{result['doc_id']}/versions/1/content").content==V1


def test_crash_recovery_removes_partial_chunks_and_respects_active_lock(client,case):
    id=uuid4();payload=UploadMetadata(case_id=case,title='Interrupted upload').model_dump(mode='json')
    with runtime_engine().begin() as c:
        service.bind(c,client.cookies.get('lexledger_session'))
        c.scalar(text('SELECT auth.reserve_upload(:id,:fp,CAST(:p AS jsonb),:sha,:size,:mime,:name)'),
                 {'id':id,'fp':'a'*64,'p':service.canonical(payload),'sha':service.sha256(V1),'size':len(V1),'mime':'application/pdf','name':'synthetic.pdf'})
    with Storage() as storage:
        storage.db[BUCKET+'.chunks'].insert_one({'files_id':str(id),'n':0,'data':Binary(V1)})
        with service.upload_lock(id):
            assert recover(0,ids=[id])['busy']==1
            assert storage.db[BUCKET+'.chunks'].count_documents({'files_id':str(id)})==1
        assert recover(0,ids=[id])['deleted']==1
        assert storage.db[BUCKET+'.chunks'].count_documents({'files_id':str(id)})==0
    with engine().connect() as c:
        assert c.scalar(text('SELECT state FROM vault.uploads WHERE upload_id=:id'),{'id':id})=='cleaned'


def test_validation_and_unauthorized_uploads_never_stage(client,case):
    key=uuid4()
    assert send(client,{'case_id':case,'title':'Empty'},b'',key).status_code==413
    assert send(client,{'case_id':case,'title':'Large'},b'x'*(20*1024*1024+1),key).status_code==413
    assert send(client,{'case_id':case,'title':'Unsupported'},b'\x00invalid',key).status_code==415
    assert send(client,{'case_id':case,'new_case':{},'title':'Ambiguous'},V1,key).status_code==422
    login(client,'client')
    assert send(client,{'case_id':case,'title':'Forbidden'},V1,key).status_code==403
    with Storage() as storage: assert not storage.fs.exists(str(key))


def test_sql_registration_holds_cleanup_fence_even_without_service_session_lock(client,case):
    result=uploaded(client,case)
    with runtime_engine().connect() as c:
        transaction=c.begin()
        try:
            service.bind(c,client.cookies.get('lexledger_session'))
            replay=c.scalar(text('SELECT auth.register_upload(:id)'),{'id':result['upload_id']})
            assert replay['replayed']
            assert recover(0,ids=[result['upload_id']])['busy']==1
        finally:
            transaction.rollback()
    with Storage() as storage:
        assert storage.read(result['upload_id'])==V1
