"""Coordinated logical backup/restore. Stop writers first; restore creates a NEW database only."""
import argparse,gzip,hashlib,json,os,secrets,subprocess,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.config import required
from sqlalchemy import create_engine
from sqlalchemy.engine import make_url
from pymongo import MongoClient
from bson import encode,decode_all,json_util

p=argparse.ArgumentParser(description=__doc__);p.add_argument('action',choices=['backup','restore']);p.add_argument('--directory',required=True);p.add_argument('--quiescent',action='store_true');args=p.parse_args()
folder=Path(args.directory).resolve();base=make_url(required('DATABASE_URL'));container=os.environ.get('LEXLEDGER_POSTGRES_CONTAINER','lexledger-postgres-1')
if args.action=='backup':
 if not args.quiescent:raise SystemExit('Stop API/workers/writers, then pass --quiescent. Cross-store live snapshots are not supported.')
 folder.mkdir(parents=True,exist_ok=False);folder.chmod(0o700)
 with (folder/'postgres.dump').open('wb') as handle:subprocess.run(['podman','exec',container,'pg_dump','-U',base.username,'-d',base.database,'-Fc'],stdout=handle,check=True)
 indexes={}
 with MongoClient(required('MONGO_URI')) as mongo:
  db=mongo[required('MONGO_DB')]
  for name in db.list_collection_names():
   filename=name.encode().hex()+'.bson.gz'
   with gzip.open(folder/filename,'wb') as handle:
    for row in db[name].find({}):handle.write(encode(row))
   indexes[name]={'file':filename,'indexes':list(db[name].list_indexes())}
 (folder/'mongo-indexes.json').write_text(json_util.dumps(indexes))
 manifest={path.name:hashlib.sha256(path.read_bytes()).hexdigest() for path in folder.iterdir()}
 (folder/'manifest.json').write_text(json.dumps({'files':manifest,'scope':'Quiescent logical PostgreSQL+Mongo snapshot; includes private session/PII data. Keep private.'},indent=2))
 for path in folder.iterdir():path.chmod(0o600)
 print('Private coordinated backup created:',folder)
else:
 manifest=json.loads((folder/'manifest.json').read_text())
 for name,digest in manifest['files'].items():
  assert Path(name).name==name and hashlib.sha256((folder/name).read_bytes()).hexdigest()==digest,'Backup digest mismatch'
 name='lexledger_restore_'+secrets.token_hex(6)
 with create_engine(base,isolation_level='AUTOCOMMIT').connect() as c:c.exec_driver_sql('CREATE DATABASE "'+name+'"')
 with (folder/'postgres.dump').open('rb') as handle:subprocess.run(['podman','exec','-i',container,'pg_restore','-U',base.username,'-d',name,'--exit-on-error'],stdin=handle,check=True)
 indexes=json_util.loads((folder/'mongo-indexes.json').read_text())
 with MongoClient(required('MONGO_URI')) as mongo:
  assert name not in mongo.list_database_names()
  for collection,spec in indexes.items():
   filename=spec['file'];assert Path(filename).name==filename
   records=decode_all(gzip.open(folder/filename,'rb').read())
   if records:mongo[name][collection].insert_many(records)
   for index in spec['indexes']:
    if index['name']=='_id_':continue
    mongo[name][collection].create_index(list(index['key'].items()),**{k:v for k,v in index.items() if k not in ('key','v','ns')})
 print('Restored into NEW PostgreSQL and Mongo database:',name)
 print('Existing databases and .env were preserved. Verify before selecting these stores for the application.')
