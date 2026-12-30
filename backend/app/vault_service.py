"""Staging saga: durable reservation → GridFS → one SQL registration commit."""
from contextlib import contextmanager
from datetime import datetime, timezone
import json
from uuid import uuid4
from fastapi import HTTPException
from fastapi.encoders import jsonable_encoder
from sqlalchemy import text
from .db import runtime_engine
from .vault_storage import Storage, sha256


def canonical(value):
    return json.dumps(jsonable_encoder(value), sort_keys=True, separators=(',', ':'), ensure_ascii=True)


def bind(c, token):
    c.execute(text("SELECT set_config('lexledger.token',:t,true)"), {'t': token})


@contextmanager
def upload_lock(id, db=None, wait=True):
    """Session lock spans multiple SQL commits and Mongo writes; always release before pooling."""
    with (db or runtime_engine()).connect() as c:
        function = 'pg_advisory_lock' if wait else 'pg_try_advisory_lock'
        acquired = c.scalar(text(f"SELECT {function}(hashtextextended(:key,0))"), {'key': 'vault:' + str(id)})
        c.commit()
        if not wait and not acquired:
            yield None
            return
        try:
            yield c
        finally:
            try:
                c.rollback()
                c.execute(text("SELECT pg_advisory_unlock(hashtextextended(:key,0))"), {'key': 'vault:' + str(id)})
                c.commit()
            except Exception:
                c.invalidate()  # Never return a session with an unknown lock to the pool.


def register_sql(c, id):
    return c.scalar(text('SELECT auth.register_upload(:id)'), {'id': id})


def upload(token, id, payload, data, mime, filename):
    sha = sha256(data)
    fingerprint = sha256(canonical({'payload': payload, 'sha256': sha, 'filename': filename, 'mime': mime}).encode())
    with upload_lock(id) as c:
        with c.begin():
            bind(c, token)
            state = c.scalar(text('SELECT auth.reserve_upload(:id,:fp,CAST(:p AS jsonb),:sha,:size,:mime,:name)'),
                             {'id': id, 'fp': fingerprint, 'p': canonical(payload), 'sha': sha,
                              'size': len(data), 'mime': mime, 'name': filename})
        if state['state'] == 'registered':
            return {**state, 'replayed': True}
        try:
            with Storage() as storage:
                storage.stage(id, data, filename)
            with c.begin():
                bind(c, token)
                result = register_sql(c, id)
            # SQL is authoritative. A failed marker update must not turn a commit into a retry/failure.
            try:
                with Storage() as storage:
                    storage.finalize(id)
            except Exception:
                pass  # Recovery finalizes committed blobs; visibility does not depend on this marker.
            return result
        except Exception:
            # On an ambiguous commit/DB outage leave bytes for recovery, never blindly delete.
            try:
                c.rollback()
                with c.begin():
                    bind(c, token)
                    current = c.scalar(text('SELECT auth.upload_status(:id)'), {'id': id})
                if current in ('staging', 'failed', 'cleaned'):
                    with Storage() as storage:
                        storage.delete(id)
                    with c.begin():
                        bind(c, token)
                        c.execute(text('SELECT auth.fail_upload(:id)'), {'id': id})
            except Exception:
                pass
            raise


def document(c, id):
    row = c.execute(text('SELECT * FROM documents WHERE doc_id=:d'), {'d': id}).mappings().first()
    if not row:
        raise HTTPException(404, 'Document not found or access denied')
    return dict(row)


def versions(c, id):
    return [dict(row) for row in c.execute(text('''SELECT v.*,b.gridfs_id,b.filename,e.entry_id AS upload_custody_id,e.details AS upload_seal
      FROM document_versions v LEFT JOIN version_blobs b USING(doc_id,version)
      LEFT JOIN LATERAL (SELECT entry_id,details FROM custody_events WHERE doc_id=v.doc_id AND version=v.version AND action='uploaded' ORDER BY sequence_no LIMIT 1) e ON true
      WHERE v.doc_id=:d ORDER BY v.version'''), {'d': id}).mappings()]


def event(c, doc, version, action, details):
    return c.scalar(text('SELECT auth.document_event(:d,:v,:a,CAST(:info AS jsonb))'),
                    {'d': doc, 'v': version, 'a': action, 'info': canonical(details)})


def read_checked(version):
    if not version['gridfs_id']:
        raise ValueError('No registered GridFS binding; import this legacy fixture first')
    with Storage() as storage:
        data = storage.read(version['gridfs_id'])
    seal = version.get('upload_seal') or {}
    if (len(data) != version['byte_size'] or sha256(data) != version['sha256']
        or ('sha256' in seal and (seal['sha256'] != version['sha256'] or seal.get('byte_size') != version['byte_size']))):
        raise ValueError('Stored bytes do not match the registered SHA-256/size')
    return data


def verify(c, id):
    doc = document(c, id)
    c.execute(text('SELECT auth.lock_document(:d)'), {'d': id})
    registered = versions(c, id)
    chain_ok = bool(c.scalar(text('SELECT verify_custody(:d)'), {'d': id}))
    before = c.execute(text('SELECT entry_id,sequence_no,entry_hash FROM custody_events WHERE doc_id=:d ORDER BY sequence_no DESC LIMIT 1'), {'d': id}).mappings().first()
    report_id = uuid4()
    checks = []
    for version in registered:
        actual_sha, actual_size, error = None, None, None
        try:
            with Storage() as storage:
                if not version['gridfs_id']:
                    raise ValueError('No GridFS binding')
                data = storage.read(version['gridfs_id'])
            actual_sha, actual_size = sha256(data), len(data)
        except Exception:
            error = 'Stored bytes missing, unavailable or corrupt'
        seal = version.get('upload_seal') or {}
        seal_ok = seal.get('sha256') == version['sha256'] and seal.get('byte_size') == version['byte_size'] if 'sha256' in seal else None
        clean = error is None and actual_sha == version['sha256'] and actual_size == version['byte_size'] and seal_ok is not False
        entry = event(c, id, version['version'], 'verified', {'resource': 'integrity', 'report_id': str(report_id), 'bytes_ok': clean, 'chain_ok': chain_ok})
        upload_event = c.scalar(text("SELECT entry_id FROM custody_events WHERE doc_id=:d AND version=:v AND action='uploaded' ORDER BY sequence_no LIMIT 1"), {'d': id, 'v': version['version']})
        checks.append({'doc_id': str(id), 'version': version['version'], 'uploaded_by': str(version['uploaded_by']),
                       'uploaded_at': version['recorded_at'].isoformat(), 'upload_custody_id': str(upload_event),
                       'expected_sha256': version['sha256'], 'actual_sha256': actual_sha,
                       'expected_size': version['byte_size'], 'actual_size': actual_size,
                       'ok': clean, 'error': error, 'upload_metadata_seal': seal_ok,
                       'verification_custody_id': str(entry)})
    after = c.execute(text('SELECT entry_id,sequence_no,entry_hash FROM custody_events WHERE doc_id=:d ORDER BY sequence_no DESC LIMIT 1'), {'d': id}).mappings().first()
    report = {'format': 'LexLedger technical integrity report v1', 'report_id': str(report_id), 'doc_id': str(id),
              'case_id': str(doc['case_id']), 'title': doc['title'], 'privilege_level': doc['privilege_level'],
              'generated_by': str(c.scalar(text('SELECT auth.uid()'))), 'generated_at': datetime.now(timezone.utc).isoformat(),
              'ok': bool(registered) and chain_ok and all(check['ok'] for check in checks),
              'chain_ok': chain_ok, 'checked_chain_head': dict(before) if before else None,
              'head_after_verification': dict(after) if after else None, 'versions': checks,
              'limitations': 'Point-in-time technical check, not a legal certificate or external timestamp. Database/Mongo administrators are trusted. Historical file bytes are checked against PostgreSQL SHA-256; file content can change after observation.'}
    body = canonical(report)
    c.execute(text('SELECT auth.save_report(:id,:d,:body)'), {'id': report_id, 'd': id, 'body': body})
    return {'report_id': str(report_id), 'ok': report['ok'], 'report_sha256': sha256(body.encode()), 'report': json.loads(body)}
