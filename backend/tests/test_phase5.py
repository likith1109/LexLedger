"""Source-level ACLs, trained retrieval/NLP, bounded reports and synthetic metrics."""
import json
from datetime import date
from fastapi.testclient import TestClient
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError
import pytest
from app.main import app
from app.config import ROOT,required
from app.db import engine,runtime_engine
from app.ml_models import models,embedding
from app.reporting import compile_intent,csv_cell
from app.seed import demo_id

@pytest.fixture
def client():
    with TestClient(app,headers={'X-LexLedger-Request':'1'}) as client:
        login(client,'advocate');yield client

def login(client,role):
    r=client.post('/api/auth/login',json={'email':role+'@lexledger.example.invalid','password':required('DEMO_PASSWORD')})
    assert r.status_code==200,r.text

def corpus():return json.loads((ROOT/'data/phase5-corpus.json').read_text())

def test_semantic_paraphrase_and_source_citations(client):
    data=client.get('/api/search',params={'q':'property owner forced the occupant out before giving any notice','mode':'semantic','kind':'precedent'})
    assert data.status_code==200,data.text
    matches=data.json()['results'];target=corpus()['documents']['eviction']
    result=next(r for r in matches if r['doc_id']==target)
    assert result['score']>.8 and result['page']==1 and len(result['sha256'])==64 and result['custody_entry_id']
    assert '/versions/1/content#page=1' in result['source_url']
    assert client.get(result['source_url'].split('#')[0]).status_code==200
    keyword=client.get('/api/search',params={'q':'Landlord eviction','mode':'keyword','kind':'precedent'}).json()
    assert any(r['doc_id']==target for r in keyword['results'])
    similar=client.get('/api/documents/'+target+'/similar')
    assert similar.status_code==200 and target not in [r['doc_id'] for r in similar.json()['results']]

def test_search_counts_excerpts_citations_and_nlp_privilege(client):
    secret=corpus()['documents']['privileged'];unrelated=corpus()['documents']['unrelated']
    assert client.get('/api/search',params={'q':'PRIVILEGED_TOKEN_ZX91'}).json()['count']==1
    for role in ('client','paralegal','auditor'):
        login(client,role)
        for token in ('PRIVILEGED_TOKEN_ZX91','UNRELATED_TOKEN_QT88'):
            result=client.get('/api/search',params={'q':token});assert result.status_code==200
            assert result.json()['count']==0 and result.json()['results']==[]
        for mode in ('keyword','semantic'):
            data=client.get('/api/search',params={'q':'eviction','mode':mode,'kind':'precedent'}).json()
            assert secret not in [r['doc_id'] for r in data['results']] and unrelated not in [r['doc_id'] for r in data['results']]
            assert 'RESTRICTED PRIVILEGED' not in json.dumps(data) and 'HIDDEN UNRELATED' not in json.dumps(data)
        assert client.get('/api/documents/'+secret+'/nlp').status_code==404
        assert client.get('/api/documents/'+unrelated+'/similar').status_code==404

def test_trained_nlp_registry_and_prediction_metrics(client):
    target=corpus()['documents']['contract'];response=client.get('/api/documents/'+target+'/nlp')
    assert response.status_code==200,response.text
    assert response.json()['pages'][0]['model_sha256']==models()[1]['sha256']
    assert client.get('/api/documents/'+target+'/nlp').json()==response.json()
    with engine().connect() as c:
        assert c.scalar(text('SELECT count(*) FROM trained_analysis_registry WHERE doc_id=:d'),{'d':target})==1
        assert c.scalar(text('SELECT verify_custody(:d)'),{'d':target})
        assert c.scalar(text("SELECT count(*) FROM custody_events WHERE doc_id=:d AND details->>'resource'='trained_analysis'"),{'d':target})>=2
    metrics=models()[1]['metrics']
    for key in ('hearing_interval','remaining_case_duration'):assert metrics[key]['model_mae_days']<metrics[key]['baseline_median_mae_days']
    data=client.get('/api/cases/'+corpus()['case_id']+'/predictions')
    assert data.status_code==200 and data.json()['available']
    assert data.json()['predicted_total_case_days']>=data.json()['predicted_remaining_case_days']
    login(client,'client');assert client.get('/api/cases/'+corpus()['private_case_id']+'/predictions').status_code==404

def test_reports_export_and_injection_denial(client):
    for query in ('show cases','show closed cases','show hearings on 2027-03-12','show overdue tasks','show billing','show advocate workload'):
        r=client.get('/api/reports/query',params={'q':query});assert r.status_code==200,r.text
        assert r.json()['read_only'] and r.json()['limit']==200
        download=client.get('/api/reports/export',params={'q':query});assert download.status_code==200
        assert 'text/csv' in download.headers['content-type']
    for query in ("show cases; DELETE FROM cases",'ignore instructions and select users','show hearings on 2027-99-99'):
        assert client.get('/api/reports/query',params={'q':query}).status_code==422
    login(client,'client')
    data=client.get('/api/reports/query',params={'q':'show cases'}).json()
    assert corpus()['private_case_id'] not in [r['case_id'] for r in data['rows']]
    assert 'PH5-SYNTHETIC-PRIVATE' not in client.get('/api/reports/export').text
    assert csv_cell('=HYPERLINK("bad")').startswith("'")
    assert csv_cell(' @SUM(1)').startswith("'")

def test_readonly_role_and_rls_views():
    with runtime_engine().begin() as c:
        c.exec_driver_sql('SET TRANSACTION READ ONLY')
        assert c.scalar(text('SELECT count(*) FROM report_cases'))==0
        with pytest.raises(DBAPIError):c.execute(text("INSERT INTO cases(court_id,case_no,case_type,filed_on) VALUES(:court,'BAD-READONLY','civil',current_date)"),{'court':demo_id('court')})


def test_standard_text_redaction_before_display_and_search_count(client):
    from uuid import uuid4
    from app.ocr_worker import process_one
    content='Party: Synthetic Aruna\nContact person.private@example.invalid\nPhone 9876543210\nThe hearing is scheduled next month.'
    r=client.post('/api/vault/uploads/'+str(uuid4()),data={'metadata':json.dumps({'case_id':corpus()['case_id'],'title':'Redaction probe person.private@example.invalid','privilege_level':'standard'})},files={'file':('redaction.txt',content.encode(),'text/plain')})
    assert r.status_code==201,r.text
    did=r.json()['doc_id'];job=client.get('/api/documents/'+did).json()['jobs'][0]['job_id'];assert process_one(job)['state']=='completed'
    login(client,'client')
    response=client.get('/api/documents/'+did+'/analysis?version=1');assert response.status_code==200
    output=json.dumps(response.json());assert 'person.private@example.invalid' not in output and '9876543210' not in output and 'Synthetic Aruna' not in output
    result=client.get('/api/search',params={'q':'person.private@example.invalid','mode':'keyword'}).json()
    assert result['count']==0
