"""ACL-first source retrieval, synthetic-topic semantic search and advisory NLP."""
import hashlib,json,re
from typing import Literal
from uuid import UUID
import numpy as np
from fastapi import APIRouter,Depends,HTTPException,Query,Request
from sqlalchemy import text
from .auth import transaction
from .cases import rows
from .analysis_api import load_analysis,audit
from .vault_service import document,canonical,event
from .db import mongo_client
from .config import required
from .ml_models import embedding,analyze,models

router=APIRouter(prefix='/api',tags=['Search and trained synthetic NLP'])

from .privacy import redact


def sources(c,restricted,kind='all'):
    # Filter in PostgreSQL BEFORE loading any Mongo text or computing counts/ranking.
    records=rows(c,"""SELECT a.doc_id,a.version,a.sha256,a.language,d.title,d.case_id,d.doc_type
     FROM analysis_results a JOIN documents d USING(doc_id)
     WHERE a.pipeline_version='phase4-rules-v1' AND a.language='eng'
     AND (:kind='all' OR d.doc_type='synthetic_precedent') ORDER BY a.recorded_at,a.doc_id LIMIT 1001""",kind=kind)
    if len(records)>1000:raise HTTPException(422,'Search corpus exceeds local 1000-version limit; narrow indexing is required')
    output=[]
    for row in records:
        payload=load_analysis(c,row['doc_id'],row['version'],row['language'])
        source=c.execute(text("SELECT entry_id,entry_hash FROM custody_events WHERE doc_id=:d AND version=:v AND action='uploaded' ORDER BY sequence_no LIMIT 1"),{'d':row['doc_id'],'v':row['version']}).mappings().first()
        for page in payload['pages']:
            output.append({**row,'title':redact(row['title'],restricted),'text':redact(page['text'],restricted),'page':page['page'],'custody_entry_id':source['entry_id'],'custody_hash':source['entry_hash']})
    return output


def find(c,query,mode,kind,restricted,exclude=None):
    items=sources(c,restricted,kind)
    sensitive_query=restricted and redact(query,True)!=query
    q=(np.zeros(6) if sensitive_query else embedding(query)) if mode=='semantic' else None
    tokens=set() if sensitive_query else set(re.findall(r'\w+',query.lower()));results=[]
    for item in items:
        if exclude and str(item['doc_id'])==str(exclude):continue
        content=item['title']+'\n'+item['text']
        if mode=='semantic':score=float(np.dot(q,embedding(content)))
        else:
            words=set(re.findall(r'\w+',content.lower()));score=len(tokens & words)/max(len(tokens),1)
        if score<(0.35 if mode=='semantic' else 0.001):continue
        results.append({**{k:v for k,v in item.items() if k!='text'},'excerpt':item['text'][:1600],'score':round(score,4),
            'source_url':f"/api/documents/{item['doc_id']}/versions/{item['version']}/content#page={item['page']}"})
    results.sort(key=lambda r:(-r['score'],str(r['doc_id']),r['page']))
    # Record exposed excerpts once per exact version. Stable lock order avoids cycles
    # when concurrent queries return overlapping documents in different rank orders.
    exposed={(str(r['doc_id']),r['version']) for r in results[:50]}
    for did,version in sorted(exposed):
        event(c,did,version,'viewed',{'resource':'search_excerpt','mode':mode})
    audit(c,None,None,None,'search.executed',{'query':redact(query,True),'mode':mode,'visible_result_count':len(results)})
    return {'results':results[:50],'count':len(results),'returned':min(50,len(results)),
        'method':'Keyword token overlap' if mode=='keyword' else 'Cosine similarity of trained synthetic-topic probability embeddings (six topics; not general legal embeddings)',
        'model_sha256':models()[1]['sha256'] if mode=='semantic' else None,'scope':'Authorized registered English analysis pages only; counts computed after RLS and redaction'}

@router.get('/search')
def search(request:Request,q:str=Query(min_length=2,max_length=500),mode:Literal['keyword','semantic']='keyword',kind:Literal['all','precedent']='all',c=Depends(transaction)):
    return find(c,q,mode,kind,request.state.user['role'] in ('client','auditor'))

@router.get('/documents/{id}/similar')
def similar(id:UUID,request:Request,version:int=1,c=Depends(transaction)):
    document(c,id);payload=load_analysis(c,id,version)
    if not payload:raise HTTPException(409,'Complete English analysis first')
    restricted=request.state.user['role'] in ('client','auditor')
    query=redact('\n'.join(p['text'] for p in payload['pages']),restricted)
    return find(c,query,'semantic','precedent',restricted,exclude=id)

@router.get('/documents/{id}/nlp')
def nlp(id:UUID,request:Request,version:int=1,c=Depends(transaction)):
    doc=document(c,id);payload=load_analysis(c,id,version)
    if not payload:raise HTTPException(409,'Complete English analysis first')
    _,manifest=models();identity={'doc_id':str(id),'version':version,'sha256':payload['sha256'],'model_sha256':manifest['sha256']}
    key=hashlib.sha256(canonical(identity).encode()).hexdigest()
    value={**identity,'pages':[{'page':p['page'],**analyze(p['text'])} for p in payload['pages']]}
    with mongo_client() as mongo:
        collection=mongo[required('MONGO_DB')].nlp_analysis
        digest=hashlib.sha256(canonical(value).encode()).hexdigest()
        collection.update_one({'_id':key},{'$setOnInsert':{'payload':value,'sha256':digest}},upsert=True)
        stored=collection.find_one({'_id':key})
        if stored['sha256']!=digest or hashlib.sha256(canonical(stored['payload']).encode()).hexdigest()!=digest:raise HTTPException(409,'NLP analysis integrity mismatch')
    c.execute(text('SELECT auth.register_trained(:k,:d,:v,:m,:h)'),{'k':key,'d':id,'v':version,'m':manifest['sha256'],'h':digest})
    audit(c,doc['case_id'],id,version,'nlp.viewed',{'model_sha256':manifest['sha256']})
    event(c,id,version,'viewed',{'resource':'trained_analysis','model_sha256':manifest['sha256']})
    if request.state.user['role'] in ('client','auditor'):
        for page in value['pages']:
            for line in page['lines']:
                line['excerpt']=redact(line['excerpt'],True);line['entities']=[{**e,'text':'[name redacted]'} for e in line['entities']]
    source=c.execute(text("SELECT entry_id,entry_hash FROM custody_events WHERE doc_id=:d AND version=:v AND action='uploaded' ORDER BY sequence_no LIMIT 1"),{'d':id,'v':version}).mappings().first()
    return {**value,'provenance':{'source_page_scope':'Each page entry above','custody_entry_id':source['entry_id'],'custody_hash':source['entry_hash'],'source_url':f'/api/documents/{id}/versions/{version}/content'}}
