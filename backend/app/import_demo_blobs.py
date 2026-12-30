"""Import known fixture bytes into GridFS without rewriting existing version/event IDs."""
from uuid import uuid5, NAMESPACE_URL
from sqlalchemy import text
from .config import ROOT
from .db import engine
from .vault_service import upload_lock
from .vault_storage import Storage, sha256


def import_demo():
    data=(ROOT/'fixtures/demo-order.txt').read_bytes()
    with engine().connect() as c:
        versions=c.execute(text("SELECT * FROM document_versions WHERE storage_key NOT LIKE 'gridfs:%'")).mappings().all()
    added=0
    for row in versions:
        # Never import arbitrary file paths or invent bytes for unknown historical versions.
        if row['sha256']!=sha256(data) or row['byte_size']!=len(data):
            continue
        id=uuid5(NAMESPACE_URL,f"lexledger:fixture:{row['doc_id']}:{row['version']}")
        with upload_lock(id,engine()) as c, Storage() as storage:
            with c.begin():
                existing=c.scalar(text('SELECT gridfs_id FROM version_blobs WHERE doc_id=:d AND version=:v'),{'d':row['doc_id'],'v':row['version']})
            if existing:
                if sha256(storage.read(existing))!=row['sha256']:
                    raise RuntimeError('Imported bytes no longer verify; refusing to repair evidence silently')
                continue
            storage.stage(id,data,'demo-order.txt')
            with c.begin():
                c.execute(text('INSERT INTO version_blobs(doc_id,version,gridfs_id,filename) VALUES(:d,:v,:id,\'demo-order.txt\')'),{'d':row['doc_id'],'v':row['version'],'id':id})
            storage.finalize(id)
            added+=1
    print(f'Imported {added} known fictitious fixture versions into GridFS; original version/custody rows unchanged.')


if __name__=='__main__':
    import_demo()
