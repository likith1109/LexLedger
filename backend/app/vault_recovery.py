"""Owner-only CLI maintenance; never deletes bytes referenced by committed SQL."""
import argparse
from datetime import datetime, timedelta, timezone
from uuid import UUID
from sqlalchemy import text
from .db import engine
from .vault_service import upload_lock
from .vault_storage import Storage, BUCKET


def recover(older_than_seconds=3600, ids=None):
    cutoff = datetime.now(timezone.utc) - timedelta(seconds=older_than_seconds)
    result = {'finalized': 0, 'deleted': 0, 'busy': 0, 'errors': 0}
    with engine().connect() as c:
        rows = c.execute(text('SELECT upload_id FROM vault.uploads WHERE updated_at<=:cutoff'), {'cutoff':cutoff}).scalars().all()
    with Storage() as storage:
        # Files interrupted outside SQL reservation (e.g. legacy import) are also recoverable.
        files = storage.db[BUCKET+'.files'].find({'metadata.staged':True,'metadata.created_at':{'$lte':cutoff}}, {'_id':1})
        candidates = {str(id) for id in rows} | {str(row['_id']) for row in files}
        if ids is not None:
            candidates &= {str(id) for id in ids}
        for value in candidates:
            try:
                id = UUID(value)
                with upload_lock(id,engine(),wait=False) as c:
                    if c is None:
                        result['busy'] += 1
                        continue
                    with c.begin():
                        # Recheck under lock: cleanup cannot race with retry or registration.
                        committed = c.scalar(text('''SELECT
                          EXISTS(SELECT 1 FROM version_blobs WHERE gridfs_id=:id)
                          OR EXISTS(SELECT 1 FROM vault.uploads WHERE upload_id=:id AND state='registered')
                          OR EXISTS(SELECT 1 FROM document_versions WHERE storage_key=:key)'''),
                          {'id':id,'key':'gridfs:'+str(id)})
                        if committed:
                            storage.finalize(id)
                            result['finalized'] += 1
                        else:
                            storage.delete(id)  # Includes partial chunks with no GridFS files row.
                            c.execute(text("UPDATE vault.uploads SET state='cleaned',updated_at=clock_timestamp() WHERE upload_id=:id AND state<>'registered'"),{'id':id})
                            result['deleted'] += 1
            except Exception:
                result['errors'] += 1  # Fail closed if SQL state cannot be established.
    return result


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--older-than-seconds',type=int,default=3600)
    args=parser.parse_args()
    if args.older_than_seconds<0:
        parser.error('age must be nonnegative')
    print(recover(args.older_than_seconds))
