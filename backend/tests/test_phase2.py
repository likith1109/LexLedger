"""RLS under actual runtime credentials, API workflows, and pooled identity isolation."""
from datetime import date
from uuid import uuid4
import secrets
import pytest
from fastapi import HTTPException, Request
from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text
from sqlalchemy.exc import DBAPIError
from app.auth import COOKIE, transaction
from app.config import required
from app.db import engine, runtime_engine
from app.main import app
from app.seed import demo_id

A, B = demo_id('phase2-case-a'), demo_id('phase2-case-b')
HEADERS = {'X-LexLedger-Request': '1'}


def login(client, role='advocate'):
    result = client.post('/api/auth/login', json={'email': f'{role}@lexledger.example.invalid', 'password': required('DEMO_PASSWORD')})
    assert result.status_code == 200, result.text
    return result.json()


def token(c, role):
    value = secrets.token_urlsafe(32)
    assert c.scalar(text('SELECT auth.login(:e,:p,:t)'), {'e': f'{role}@lexledger.example.invalid', 'p': required('DEMO_PASSWORD'), 't': value})
    return value


def bind(c, value):
    c.execute(text("SELECT set_config('lexledger.token',:t,true)"), {'t': value})


@pytest.fixture
def db():
    with runtime_engine().connect() as c:
        outer = c.begin()
        try:
            yield c
        finally:
            outer.rollback()


@pytest.fixture
def client(db):
    def isolated(request: Request):
        with db.begin_nested():
            bind(db, request.cookies.get(COOKIE, ''))
            user = db.scalar(text('SELECT auth.me()'))
            if not user:
                raise HTTPException(401, 'Sign in to continue')
            request.state.user = user
            db.execute(text("SELECT set_config('lexledger.pii_key',:k,true)"), {'k': required('PII_KEY') if user['role'] in ('admin','advocate','paralegal') else ''})
            yield db
        bind(db, '')
    app.dependency_overrides[transaction] = isolated
    try:
        with TestClient(app, headers=HEADERS) as client:
            yield client
    finally:
        app.dependency_overrides.clear()


def rejected(c, sql, params=None):
    with pytest.raises(DBAPIError) as error:
        with c.begin_nested():
            c.execute(text(sql), params or {})
    assert error.value.orig.pgcode == '42501'


@pytest.mark.parametrize('role,access_a,access_b,levels', [
    ('admin',True,True,{'standard','confidential','privileged'}),
    ('advocate',True,False,{'standard','confidential','privileged'}),
    ('paralegal',True,False,{'standard','confidential'}),
    ('client',False,True,{'standard'}),
    ('auditor',True,True,{'standard','confidential'}),
])
def test_runtime_sql_membership_and_privilege(db, role, access_a, access_b, levels):
    assert db.scalar(text('SELECT current_user')) == 'lexledger_runtime'
    assert db.scalar(text("SELECT row_security_active('cases')"))
    bind(db, token(db, role))
    for case_id, allowed in ((A,access_a),(B,access_b)):
        assert bool(db.scalar(text('SELECT count(*) FROM cases WHERE case_id=:c'), {'c':case_id})) == allowed
        docs = db.execute(text('SELECT doc_id,privilege_level FROM documents WHERE case_id=:c'), {'c':case_id}).all()
        assert {row[1] for row in docs} == (levels if allowed else set())
        for privilege in ('standard','confidential','privileged'):
            letter = 'a' if case_id == A else 'b'
            doc = demo_id(f'phase2-doc-{letter}-{privilege}')
            count = db.scalar(text('SELECT count(*) FROM document_versions WHERE doc_id=:d'), {'d':doc})
            assert bool(count) == (allowed and privilege in levels)
            assert bool(db.scalar(text('SELECT count(*) FROM custody_events WHERE doc_id=:d'), {'d':doc})) == bool(count)
    rejected(db, 'UPDATE users SET role=\'admin\' WHERE user_id=:u', {'u':demo_id(role)})
    rejected(db, 'SELECT password_hash FROM users')
    rejected(db, 'SELECT * FROM auth.sessions')
    rejected(db, 'SET ROLE lexledger')
    rejected(db, "UPDATE pending_facts SET status='approved'")


def test_unknown_and_forged_identity_cannot_bypass_rls(db):
    db.execute(text("SELECT set_config('app.user_id',:u,true)"), {'u':str(demo_id('admin'))})
    bind(db, 'forged-' + str(demo_id('admin')))
    assert db.scalar(text('SELECT auth.uid()')) is None
    assert db.scalar(text('SELECT count(*) FROM cases')) == 0


def test_guessed_party_cannot_be_linked_to_bypass_rls(db):
    bind(db,token(db,'advocate'))
    rejected(db, "INSERT INTO case_party(case_id,party_id,role,valid_from) VALUES(:a,:p,'stolen','2026-01-01')",
             {'a':A,'p':demo_id('phase2-party-b')})
    assert db.scalar(text('SELECT count(*) FROM parties WHERE party_id=:p'),{'p':demo_id('phase2-party-b')})==0


def test_pooled_connection_clears_identity_on_commit_and_rollback():
    pool = create_engine(required('RUNTIME_DATABASE_URL'), pool_size=1, max_overflow=0)
    try:
        with pool.begin() as c:
            advocate, client = token(c,'advocate'), token(c,'client')
        with pool.begin() as c:
            pid = c.scalar(text('SELECT pg_backend_pid()'))
            bind(c, advocate)
            assert c.scalar(text('SELECT count(*) FROM cases WHERE case_id=:c'), {'c':A}) == 1
        with pool.begin() as c:
            assert c.scalar(text('SELECT pg_backend_pid()')) == pid
            assert c.scalar(text('SELECT auth.uid()')) is None
            assert c.scalar(text('SELECT count(*) FROM cases')) == 0
            bind(c, client)
            assert c.scalar(text('SELECT count(*) FROM cases WHERE case_id=:c'), {'c':A}) == 0
            assert c.scalar(text('SELECT count(*) FROM cases WHERE case_id=:c'), {'c':B}) == 1
        with pytest.raises(RuntimeError):
            with pool.begin() as c:
                bind(c, advocate)
                raise RuntimeError('Injected request failure')
        with pool.begin() as c:
            assert c.scalar(text('SELECT auth.uid()')) is None
    finally:
        pool.dispose()


def test_auth_csrf_and_no_role_self_assignment(client):
    assert client.get('/api/cases').status_code == 401
    assert client.post('/api/auth/login', headers={'X-LexLedger-Request':'0'}, json={}).status_code == 403
    assert client.post('/api/auth/login', headers={'Origin':'https://unrelated.invalid'}, json={}).status_code == 403
    assert client.post('/api/auth/login', json={'email':'client@lexledger.example.invalid','password':'wrong','role':'admin'}).status_code == 422
    assert client.post('/api/auth/login', json={'email':'client@lexledger.example.invalid','password':'wrong'}).status_code == 401
    login(client, 'client')
    assert client.post('/api/accounts', json={'email':'no@example.invalid','display_name':'Denied','password':'Synthetic-password123','role':'admin'}).status_code == 403
    cookie = client.cookies.get(COOKIE)
    assert client.post('/api/auth/logout').status_code == 200
    client.cookies.set(COOKIE,cookie)
    assert client.get('/api/auth/me').status_code == 401


@pytest.mark.parametrize('role',['admin','advocate','paralegal','client','auditor'])
def test_admin_provisioning_hashes_password_and_all_roles(client, db, role):
    login(client,'admin')
    email = f'test-{uuid4()}@example.invalid'
    password = '  Fictitious-only-password123!  ' if role == 'client' else 'Fictitious-only-password123!'
    body = {'email':email,'display_name':'Synthetic provisioned account','role':role,'password':password,
            'bar_council_no': 'SYN-TEST-'+str(uuid4()) if role=='advocate' else None}
    created = client.post('/api/accounts',json=body)
    assert created.status_code == 201, created.text
    # Only the password checker can see the hash; verify new credentials through that checker.
    user = db.scalar(text('SELECT auth.login(:e,:p,:t)'), {'e':email,'p':password,'t':secrets.token_urlsafe(32)})
    assert user['role'] == role
    assert db.scalar(text('SELECT auth.login(:e,:p,:t)'), {'e':email,'p':'wrong','t':secrets.token_urlsafe(32)}) is None


def test_api_denies_unrelated_client_and_limits_readonly_roles(client):
    login(client,'client')
    assert client.get('/api/cases/'+str(A)).status_code == 404
    body = client.get('/api/cases/'+str(B)).json()
    assert body['parties'][0]['name'] == '[redacted]'
    assert body['parties'][0]['contacts'][0]['value'] == '[redacted]'
    assert {d['privilege_level'] for d in body['documents']} == {'standard'}
    assert client.patch('/api/cases/'+str(B),json={'case_type':'criminal'}).status_code == 403
    assert client.post('/api/cases/'+str(B)+'/tasks',json={'title':'Denied','due_date':'2027-01-01'}).status_code == 403
    login(client,'auditor')
    assert client.get('/api/cases/'+str(A)).status_code == 200
    assert client.post('/api/cases/'+str(A)+'/hearings',json={'hearing_date':'2027-03-12','judge':'Denied'}).status_code == 403
    login(client,'paralegal')
    assert client.post('/api/cases/'+str(A)+'/tasks',json={'title':'Permitted paralegal task','due_date':'2027-01-01'}).status_code == 201
    assert client.post('/api/cases/'+str(A)+'/invoices',json={'invoice_no':str(uuid4()),'amount':100,'issued_on':'2027-01-01','due_on':'2027-02-01'}).status_code == 403


def test_advocate_case_workflow_and_manual_reschedule(client, db):
    login(client)
    court = client.get('/api/lookups').json()['courts'][0]['court_id']
    new = client.post('/api/cases',json={'court_id':court,'case_no':'API-'+str(uuid4()),'case_type':'civil','filed_on':'2026-01-01'})
    assert new.status_code == 201, new.text
    id = new.json()['case_id']; root='/api/cases/'+id
    assert client.patch(root,json={'status':'active','case_type':'civil demo'}).status_code == 200
    party = client.post(root+'/parties',json={'name':'Synthetic PII Party','role':'petitioner','valid_from':'2026-01-01','contacts':[{'kind':'email','value':'private@example.invalid'}]})
    assert party.status_code == 201,party.text
    bind(db,token(db,'advocate'))
    cipher=db.scalar(text('SELECT name_ciphertext FROM parties WHERE party_id=:p'), {'p':party.json()['party_id']})
    assert b'Synthetic PII Party' not in bytes(cipher)
    assert client.post(root+'/advocates',json={'advocate_id':str(demo_id('advocate-profile')),'role':'lead','valid_from':'2026-01-01'}).status_code == 201
    assert client.post(root+'/statutes',json={'act_name':'Fictitious API Act','section':'1'}).status_code == 201
    hearing=client.post(root+'/hearings',json={'hearing_date':'2027-03-12','judge':'Fictitious Judge','next_date':'2027-04-01'})
    assert hearing.status_code == 201, hearing.text
    h=hearing.json()['hearing_id']; hroot=root+'/hearings/'+h
    assert client.patch(hroot,json={'hearing_date':'2027-03-19'}).status_code == 422
    res=client.post(hroot+'/reschedule',json={'hearing_date':'2027-03-19','next_date':'2027-04-01','reason':'Manual calendar correction, no evidence approval'})
    assert res.status_code == 200, res.text
    history=client.get(hroot+'/history').json()
    assert [r['hearing_date'] for r in history]==['2027-03-12','2027-03-19']
    assert history[1]['origin']=='manual' and history[1]['changed_by']==str(demo_id('advocate'))
    assert history[1]['doc_id'] is None and history[1]['pending_fact_id'] is None
    task=client.post(root+'/tasks',json={'title':'Deadline API test','due_date':date.today().isoformat()})
    assert task.status_code==201,task.text
    tid=task.json()['task_id']
    assert any(a['task_id']==tid for a in client.get('/api/dashboard').json()['alerts'])
    for status in ('in_progress','done'):
        assert client.patch(root+'/tasks/'+tid,json={'status':status}).status_code==200
    assert not any(a['task_id']==tid for a in client.get('/api/dashboard').json()['alerts'])
    invoice=client.post(root+'/invoices',json={'invoice_no':'API-INV-'+str(uuid4()),'amount':'1000.00','issued_on':'2026-01-01','due_on':'2026-02-01'})
    assert invoice.status_code==201, invoice.text
    ir=root+'/invoices/'+invoice.json()['invoice_id']
    assert client.patch(ir,json={'status':'issued'}).status_code==200
    assert client.post(ir+'/payments',json={'amount':400,'paid_on':'2026-01-15','reference':'API-PAY-'+str(uuid4())}).status_code==201
    assert client.post(ir+'/payments',json={'amount':601,'paid_on':'2026-01-15','reference':'INVALID-'+str(uuid4())}).status_code==409
    detail=client.get(root).json()
    assert detail['invoices'][0]['payment_status']=='partial'
    assert float(detail['invoices'][0]['balance'])==600
    assert client.patch(root,json={'status':'closed','closed_on':'2026-02-01'}).status_code==200
    assert client.patch(root,json={'status':'active','closed_on':None}).status_code==409
    assert client.post(root+'/members',json={'user_id':str(demo_id('client')),'access_level':'read'}).status_code==200
    login(client,'client')
    assert client.get(root).status_code==200
    assert client.get(root).json()['parties'][0]['name']=='[redacted]'


def test_privileged_correction_history_is_filtered_in_postgresql():
    # Owner creates a rollback-only correction; SET ROLE then proves policies on that exact row.
    with engine().connect() as c:
        outer=c.begin()
        try:
            h,f=uuid4(),uuid4(); doc=demo_id('phase2-doc-a-privileged')
            c.execute(text("INSERT INTO hearings(hearing_id,case_id,hearing_date,judge) VALUES(:h,:a,'2027-03-12','Synthetic RLS Judge')"),{'h':h,'a':A})
            c.execute(text("""INSERT INTO pending_facts(fact_id,case_id,doc_id,version,sha256,fact_type,proposed_value,confidence,source_page,source_entry_id,model_version,target_hearing_id,proposed_hearing_date,hearing_effective_at)
             SELECT :f,:a,v.doc_id,v.version,v.sha256,'hearing','{"hearing_date":"2027-03-19"}',0.9,1,e.entry_id,'synthetic',:h,'2027-03-19','2026-01-01'
             FROM document_versions v JOIN custody_events e USING(doc_id,version) WHERE v.doc_id=:d"""),{'h':h,'f':f,'a':A,'d':doc})
            c.execute(text("UPDATE pending_facts SET status='approved',reviewed_by=:a,review_reason='Privileged source check' WHERE fact_id=:f"),{'a':demo_id('advocate-profile'),'f':f})
            c.execute(text('SET LOCAL ROLE lexledger_runtime'))
            for role, expected in (('advocate',2),('auditor',1),('paralegal',1),('client',0)):
                bind(c,token(c,role))
                assert c.scalar(text('SELECT count(*) FROM hearing_date_revisions WHERE hearing_id=:h'),{'h':h})==expected
                if role!='advocate':
                    assert c.scalar(text('SELECT count(*) FROM pending_facts WHERE fact_id=:f'),{'f':f})==0
            rejected(c,"SELECT * FROM hearing_date_as_of(:h,now(),now())",{'h':h})
        finally:
            outer.rollback()
