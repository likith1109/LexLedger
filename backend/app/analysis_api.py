"""RLS-gated OCR excerpts, human decisions, historical source queries and text diffs."""
from datetime import datetime
import difflib
from typing import Literal
from uuid import UUID
from fastapi import APIRouter,Depends,HTTPException
from pydantic import Field
from sqlalchemy import text
from .auth import Input,transaction
from .cases import case,rows
from .config import required
from .db import mongo_client
from .ocr_pipeline import PIPELINE
from .vault_service import document,canonical,event,versions,read_checked
from .vault_storage import sha256
from .privacy import redact,redact_analysis

router=APIRouter(prefix='/api',tags=['OCR and advocate review'])


def audit(c,cid,did,v,action,details):
    c.execute(text('SELECT auth.log_activity(:c,:d,:v,:a,CAST(:p AS jsonb))'),{'c':cid,'d':did,'v':v,'a':action,'p':canonical(details)})


def load_analysis(c,doc,version,language='eng'):
    record=c.execute(text('SELECT * FROM analysis_results WHERE doc_id=:d AND version=:v AND language=:l AND pipeline_version=:p'),
                     {'d':doc,'v':version,'l':language,'p':PIPELINE}).mappings().first()
    if not record:return None
    with mongo_client() as mongo:
        stored=mongo[required('MONGO_DB')].document_analysis.find_one({'_id':record['analysis_key']})
    if not stored or sha256(canonical(stored.get('payload')).encode())!=record['result_sha256'] or stored.get('content_sha256')!=record['result_sha256']:
        raise HTTPException(409,'Analysis integrity check failed or result missing; reconciliation required')
    payload=stored['payload']
    if (payload.get('doc_id'),payload.get('version'),payload.get('sha256'))!=(str(doc),version,record['sha256']):
        raise HTTPException(409,'Analysis source identity mismatch')
    return payload


def hearing_choices(c,cid):
    return [row['context'] for row in rows(c,'SELECT auth.hearing_context(hearing_id) AS context FROM hearings WHERE case_id=:cid ORDER BY hearing_date',cid=cid)]


@router.get('/documents/{id}/analysis')
def analysis(id:UUID,version:int,language:Literal['eng','hin','kan','eng+hin+kan']='eng',c=Depends(transaction)):
    doc=document(c,id)
    if not any(v['version']==version for v in versions(c,id)):raise HTTPException(404,'Version not found')
    payload=load_analysis(c,id,version,language)
    facts=rows(c,'SELECT * FROM pending_facts WHERE doc_id=:d AND version=:v AND analysis_key IN (SELECT analysis_key FROM analysis_results WHERE language=:l) ORDER BY source_page,recorded_at',d=id,v=version,l=language)
    if payload:
        audit(c,doc['case_id'],id,version,'analysis.viewed',{})
        event(c,id,version,'viewed',{'resource':'ocr_analysis'})
    if c.scalar(text("SELECT auth.app_role()")) in ('client','auditor'):
        if payload:redact_analysis(payload)
        for fact in facts:fact['source_excerpt']=redact(fact['source_excerpt'] or '',True)
    return {'doc_id':id,'jobs':c.scalar(text('SELECT auth.ocr_jobs(:d)'),{'d':id}), 'result':payload,'facts':facts,
            'hearings':hearing_choices(c,doc['case_id']),'can_review':c.scalar(text('SELECT auth.can_review(:c)'),{'c':doc['case_id']}),
            'can_retry':c.scalar(text('SELECT auth.case_write(:c)'),{'c':doc['case_id']})}


class Retry(Input):
    language:Literal['eng','hin','kan','eng+hin+kan']='eng'


@router.post('/documents/{id}/versions/{version}/ocr')
def retry(id:UUID,version:int,body:Retry,c=Depends(transaction)):
    document(c,id)
    return {'job_id':c.scalar(text('SELECT auth.requeue_ocr(:d,:v,:l)'),{'d':id,'v':version,'l':body.language})}


class Review(Input):
    decision:Literal['approved','rejected']
    reason:str=Field(min_length=1,max_length=2000)
    target_hearing_id:UUID|None=None
    expected_revision_id:UUID|None=None


@router.post('/facts/{id}/review')
def review(id:UUID,body:Review,c=Depends(transaction)):
    fact=c.execute(text('SELECT * FROM pending_facts WHERE fact_id=:id AND analysis_key IS NOT NULL'),{'id':id}).mappings().first()
    if not fact:raise HTTPException(404,'Fact not found or source access denied')
    if not c.scalar(text('SELECT auth.can_review(:c)'),{'c':fact['case_id']}):raise HTTPException(403,'Only a currently assigned advocate may review this fact')
    if body.decision=='approved' and fact['fact_type']=='hearing' and (not body.target_hearing_id or not body.expected_revision_id):
        raise HTTPException(422,'Choose the target hearing and refresh its official revision before approval')
    # SQL cannot inspect Mongo; verify the result and source bytes on the trusted API path.
    registry=c.execute(text('SELECT * FROM analysis_results WHERE analysis_key=:k'),{'k':fact['analysis_key']}).mappings().one()
    load_analysis(c,fact['doc_id'],fact['version'],registry['language'])
    source=next(v for v in versions(c,fact['doc_id']) if v['version']==fact['version'])
    try:read_checked(source)
    except Exception:raise HTTPException(409,'Source bytes no longer verify; review blocked')
    return c.scalar(text('SELECT auth.review_fact(:id,:decision,:reason,:target_hearing_id,:expected_revision_id)'),{'id':id,**body.model_dump()})


@router.get('/cases/{id}/timeline')
def timeline(id:UUID,c=Depends(transaction)):
    case(c,id)
    hearings=hearing_choices(c,id)
    facts=rows(c,'SELECT * FROM pending_facts WHERE case_id=:cid AND analysis_key IS NOT NULL ORDER BY recorded_at',cid=id)
    for fact in facts:
        if fact['fact_type']=='hearing':
            fact['ambiguous']=len(hearings)!=1 and fact['target_hearing_id'] is None
            targets=[h for h in hearings if h['hearing_id']==str(fact['target_hearing_id'])] if fact['target_hearing_id'] else hearings
            fact['date_conflict']=fact['status']=='pending' and len(targets)==1 and targets[0]['hearing_date']!=fact['proposed_value'].get('hearing_date')
    if c.scalar(text("SELECT auth.app_role()")) in ('client','auditor'):
        for fact in facts:fact['source_excerpt']=redact(fact['source_excerpt'] or '',True)
    history=rows(c,'SELECT r.* FROM hearing_date_revisions r JOIN hearings h USING(hearing_id) WHERE h.case_id=:cid ORDER BY r.recorded_at',cid=id)
    audit(c,id,None,None,'timeline.viewed',{})
    return {'hearings':hearings,'facts':facts,'history':history,'activity':rows(c,'SELECT * FROM activity_events WHERE case_id=:cid ORDER BY recorded_at DESC LIMIT 100',cid=id)}


@router.get('/documents/{id}/diff')
def diff(id:UUID,from_version:int,to_version:int,language:Literal['eng','hin','kan','eng+hin+kan']='eng',c=Depends(transaction)):
    doc=document(c,id)
    first=load_analysis(c,id,from_version,language);second=load_analysis(c,id,to_version,language)
    if not first or not second:raise HTTPException(409,'Both versions need completed analysis in this language')
    if c.scalar(text("SELECT auth.app_role()")) in ('client','auditor'):
        redact_analysis(first);redact_analysis(second)
    def lines(payload):
        return '\n'.join(f"[page {p['page']}]\n{p['text']}" for p in payload['pages']).splitlines()
    result=list(difflib.unified_diff(lines(first),lines(second),fromfile=f'v{from_version}',tofile=f'v{to_version}',lineterm=''))
    dates=lambda p:{c['value']['hearing_date'] for c in p['candidates'] if c['fact_type']=='hearing'}
    for v in (from_version,to_version):event(c,id,v,'viewed',{'resource':'ocr_text_diff'})
    audit(c,doc['case_id'],id,to_version,'diff.viewed',{'from_version':from_version,'to_version':to_version})
    return {'lines':result,'hearing_date_changed':dates(first)!=dates(second),'method':'Unified diff of OCR/native text; OCR errors can cause differences'}


@router.get('/hearings/{id}/as-of')
def history_at(id:UUID,effective_time:datetime,known_time:datetime,c=Depends(transaction)):
    result=c.scalar(text('SELECT auth.history_at(:id,:e,:k)'),{'id':id,'e':effective_time,'k':known_time})
    if not result:raise HTTPException(404,'No accessible history at those times')
    return result
