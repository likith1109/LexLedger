"""Add isolated, clearly synthetic search corpus; preserve earlier cases and source IDs."""
import json
from datetime import date
from uuid import uuid4
from fastapi.testclient import TestClient
from sqlalchemy import text
from .config import ROOT,required
from .db import engine
from .seed import demo_id
from .main import app
from .ocr_worker import process_one

def seed():
    corpus=demo_id('phase5-corpus');private=demo_id('phase5-private')
    with engine().begin() as c:
        for id,number in [(corpus,'PH5-SYNTHETIC-CORPUS'),(private,'PH5-SYNTHETIC-PRIVATE')]:
            c.execute(text("INSERT INTO cases(case_id,court_id,case_no,case_type,filed_on) VALUES(:id,:court,:n,'civil',:day) ON CONFLICT DO NOTHING"),{'id':id,'court':demo_id('court'),'n':number,'day':date.today()})
            for role in (('admin','advocate','paralegal','client','auditor') if id==corpus else ('admin','advocate')):
                c.execute(text('INSERT INTO case_access(case_id,user_id,access_level,granted_by) VALUES(:id,:u,:level,:g) ON CONFLICT DO NOTHING'),{'id':id,'u':demo_id(role),'level':'manage' if role in ('admin','advocate') else 'read','g':demo_id('admin')})
    items=json.loads((ROOT/'fixtures/phase5/precedents.json').read_text())
    items += [{'key':'privileged','title':'RESTRICTED PRIVILEGED synthetic source','text':'PRIVILEGED_TOKEN_ZX91 landlord eviction private advice. Party: Synthetic Secret. Contact secret@example.invalid','privilege':'privileged'},
              {'key':'unrelated','title':'HIDDEN UNRELATED synthetic source','text':'UNRELATED_TOKEN_QT88 tenancy eviction secret case','private':True}]
    with TestClient(app,headers={'X-LexLedger-Request':'1'}) as client:
        assert client.post('/api/auth/login',json={'email':'advocate@lexledger.example.invalid','password':required('DEMO_PASSWORD')}).status_code==200
        ids={}
        for item in items:
            cid=private if item.get('private') else corpus
            metadata={'case_id':str(cid),'title':item['title'],'doc_type':'synthetic_precedent','privilege_level':item.get('privilege','standard')}
            response=client.post('/api/vault/uploads/'+str(demo_id('phase5-upload-'+item['key'])),data={'metadata':json.dumps(metadata)},files={'file':(item['key']+'.txt',item['text'].encode(),'text/plain')})
            assert response.status_code==201,response.text
            did=response.json()['doc_id'];ids[item['key']]=did
            jobs=client.get('/api/documents/'+did).json()['jobs']
            for j in jobs:
                if j['state']!='completed':
                    result=process_one(j['job_id']);assert result and result['state']=='completed',result
    result={'case_id':str(corpus),'private_case_id':str(private),'documents':ids}
    (ROOT/'data/phase5-corpus.json').write_text(json.dumps(result,indent=2));print(json.dumps(result,indent=2));return result

if __name__=='__main__':seed()
