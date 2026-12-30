"""Read-only cross-store diagnostics; no repair/deletion of registered evidence."""
import argparse,json
from sqlalchemy import text
from .config import required
from .db import engine,mongo_client
from .vault_storage import Storage,BUCKET,sha256
from .vault_service import canonical


def reconcile(record_activity=True):
    issues=[];pending=[]
    with engine().connect() as c:
        blobs=c.execute(text('SELECT b.*,v.sha256 FROM version_blobs b JOIN document_versions v USING(doc_id,version)')).mappings().all()
        analyses={r['analysis_key']:dict(r) for r in c.execute(text('SELECT * FROM analysis_results')).mappings()}
        trained={r['analysis_key']:dict(r) for r in c.execute(text('SELECT * FROM trained_analysis_registry')).mappings()}
        events={str(r['event_id']):dict(r) for r in c.execute(text('SELECT * FROM activity_events')).mappings()}
        deliveries={str(r['event_id']):r['body_sha256'] for r in c.execute(text('SELECT * FROM ocr.audit_deliveries')).mappings()}
        stages={str(r['upload_id']):r['state'] for r in c.execute(text('SELECT upload_id,state FROM vault.uploads')).mappings()}
    with Storage() as storage:
        expected={str(b['gridfs_id']) for b in blobs}
        for b in blobs:
            try:
                data=storage.read(b['gridfs_id'])
                if sha256(data)!=b['sha256']:issues.append({'kind':'hash_mismatch','store':'gridfs','id':str(b['gridfs_id'])})
            except Exception:issues.append({'kind':'missing','store':'gridfs','id':str(b['gridfs_id'])})
        for f in storage.db[BUCKET+'.files'].find({}, {'_id':1}):
            id=str(f['_id'])
            if id not in expected:
                (pending if stages.get(id) in ('staging','failed') else issues).append({'kind':'staged' if id in stages else 'orphan','store':'gridfs','id':id})
        file_ids={str(f['_id']) for f in storage.db[BUCKET+'.files'].find({}, {'_id':1})}
        for id in storage.db[BUCKET+'.chunks'].distinct('files_id'):
            if str(id) not in file_ids and str(id) not in stages:issues.append({'kind':'orphan_chunks','store':'gridfs','id':str(id)})
    with mongo_client() as mongo:
        db=mongo[required('MONGO_DB')]
        stored={r['_id']:r for r in db.document_analysis.find({})}
        for key,record in analyses.items():
            value=stored.get(key)
            if not value:issues.append({'kind':'missing','store':'analysis','id':key})
            elif (sha256(canonical(value.get('payload')).encode())!=record['result_sha256'] or value.get('content_sha256')!=record['result_sha256']
                  or (value.get('doc_id'),value.get('version'),value.get('sha256'))!=(str(record['doc_id']),record['version'],record['sha256'])):
                issues.append({'kind':'hash_mismatch','store':'analysis','id':key})
        for key in stored.keys()-analyses.keys():issues.append({'kind':'orphan','store':'analysis','id':key})
        nlp={r['_id']:r for r in db.nlp_analysis.find({})}
        for key,record in trained.items():
            value=nlp.get(key)
            if not value:issues.append({'kind':'missing','store':'nlp','id':key})
            elif sha256(canonical(value.get('payload')).encode())!=record['result_sha256'] or value.get('sha256')!=record['result_sha256']:
                issues.append({'kind':'hash_mismatch','store':'nlp','id':key})
        for key in nlp.keys()-trained.keys():issues.append({'kind':'orphan','store':'nlp','id':key})
        audits={r['_id']:r for r in db.activity_events.find({})}
        for id,digest in deliveries.items():
            value=audits.get(id)
            if not value:issues.append({'kind':'missing','store':'audit','id':id})
            elif sha256(canonical(value.get('payload')).encode())!=digest or value.get('content_sha256')!=digest:
                issues.append({'kind':'hash_mismatch','store':'audit','id':id})
        for id in audits.keys()-events.keys():issues.append({'kind':'orphan','store':'audit','id':id})
        for id in events.keys()-deliveries.keys():pending.append({'kind':'pending_delivery','store':'audit','id':id})
    result={'issues':issues,'pending':pending,'ok':not issues,'checked':{'blobs':len(blobs),'analyses':len(analyses),'delivered_audits':len(deliveries)}}
    if record_activity:
        with engine().begin() as c:
            c.execute(text("INSERT INTO activity_events(principal,action,details) VALUES('reconciler','reconciliation.completed',CAST(:p AS jsonb))"),{'p':canonical({'issues':len(issues),'pending':len(pending)})})
    return result


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.parse_args()
    print(json.dumps(reconcile(),indent=2))
