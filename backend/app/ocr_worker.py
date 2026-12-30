"""Leased, retryable, idempotent GridFS → real OCR → Mongo → pending-facts worker."""
import argparse,json,time
from sqlalchemy import text
from .config import required
from .db import worker_engine,mongo_client
from .vault_storage import Storage,sha256
from .vault_service import canonical
from .ocr_pipeline import PIPELINE,run_ocr,extract


def flush_audit():
    with worker_engine().connect() as c:
        events=c.execute(text('SELECT * FROM ocr.audit_pending()')).scalars().all()
    with mongo_client() as mongo:
        collection=mongo[required('MONGO_DB')].activity_events
        for event in events:
            digest=sha256(canonical(event).encode())
            collection.update_one({'_id':event['event_id']},{'$setOnInsert':{'payload':event,'content_sha256':digest}},upsert=True)
            actual=collection.find_one({'_id':event['event_id']})
            if sha256(canonical(actual['payload']).encode())!=digest or actual.get('content_sha256')!=digest: raise ValueError('Audit record hash mismatch')
            with worker_engine().begin() as c:
                c.execute(text('SELECT ocr.audit_ack(:id,:sha)'),{'id':event['event_id'],'sha':digest})
    return len(events)


def process_one(job_id=None,case_id=None):
    with worker_engine().begin() as c:
        job=c.scalar(text('SELECT ocr.claim_case(:id)') if case_id else text('SELECT ocr.claim(:id)'),{'id':case_id or job_id})
    if not job: return None
    id,token=job['job_id'],job['lease_token']
    def heartbeat():
        with worker_engine().begin() as c:c.execute(text('SELECT ocr.heartbeat(:id,:t)'),{'id':id,'t':token})
    try:
        if not job['gridfs_id']: raise ValueError('Uploaded version has no GridFS binding')
        with Storage() as storage: data=storage.read(job['gridfs_id'])
        if sha256(data)!=job['sha256'] or len(data)!=job['byte_size']: raise ValueError('Uploaded bytes fail SHA-256 verification before OCR')
        seal=job.get('upload_seal') or {}
        if seal.get('sha256',job['sha256'])!=job['sha256']: raise ValueError('Upload custody SHA-256 mismatch')
        identity={key:job[key] for key in ('doc_id','version','sha256','language')};identity['pipeline_version']=PIPELINE
        key=sha256(canonical(identity).encode())
        with mongo_client() as mongo:
            collection=mongo[required('MONGO_DB')].document_analysis
            collection.create_index([('doc_id',1),('version',1),('sha256',1),('pipeline_version',1),('language',1)],unique=True)
            stored=collection.find_one({'_id':key})
            if stored is None:
                pages=run_ocr(data,job['mime_type'],job['language'],heartbeat)
                payload={**identity,'pages':pages,'candidates':extract(pages),
                    'analysis_method':'Tesseract OCR + explicitly labeled rules; no trained NLP model',
                    'limitations':['English hearing-date/statute rules only','OCR confidence is not extraction correctness','Entities/clauses/risks use limited keyword/labeled-field heuristics']}
                digest=sha256(canonical(payload).encode())
                collection.update_one({'_id':key},{'$setOnInsert':{**identity,'payload':payload,'content_sha256':digest}},upsert=True)
                stored=collection.find_one({'_id':key})
            payload=stored['payload'];digest=sha256(canonical(payload).encode())
            if digest!=stored['content_sha256'] or any(payload[k]!=v for k,v in identity.items()): raise ValueError('Stored analysis identity/hash mismatch')
        heartbeat()
        with worker_engine().begin() as c:
            c.execute(text('SELECT ocr.finish(:id,:t,:key,:sha,CAST(:p AS jsonb))'),{'id':id,'t':token,'key':key,'sha':digest,'p':canonical(payload)})
        result={'job_id':id,'state':'completed','analysis_key':key,'candidates':len(payload['candidates'])}
    except Exception as error:
        # Do not expose subprocess stderr, paths, credentials or document text as job errors.
        message=str(error) if isinstance(error,ValueError) else 'OCR processing failed; check worker prerequisites and retry'
        with worker_engine().begin() as c:c.execute(text('SELECT ocr.fail(:id,:t,:m)'),{'id':id,'t':token,'m':message})
        result={'job_id':id,'state':'failed','error':message}
    try: flush_audit()
    except Exception: result['audit_delivery']='pending retry'
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--once',action='store_true');parser.add_argument('--job-id');parser.add_argument('--case-id')
    args=parser.parse_args()
    try:
        while True:
            try:
                result=process_one(args.job_id,args.case_id)
            except Exception:
                # A DB outage cannot be recorded as a failed job until connectivity returns.
                # Its durable lease expires; another claim then retries safely.
                print(json.dumps({'worker':'database unavailable','retry_in_seconds':2}),flush=True)
                if args.once:raise
                time.sleep(2)
                continue
            if result: print(json.dumps(result),flush=True)
            else:
                try:flush_audit()
                except Exception:pass
            if args.once:break
            if not result:time.sleep(2)
    except KeyboardInterrupt:pass


if __name__=='__main__':main()
