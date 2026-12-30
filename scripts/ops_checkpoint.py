"""Fresh disposable DB, actual OCR replay, normal two-case worker, TLS and restore drill.
Never drops or resets the existing project database. Retains isolated verification stores.
"""
import os,sys,json,secrets,time,subprocess,hashlib,gzip,ssl,shutil
from pathlib import Path
from datetime import date
from uuid import uuid4
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from sqlalchemy import create_engine,text,inspect
from sqlalchemy.engine import make_url
from bson import encode,decode_all,json_util
from pymongo import MongoClient
from app.config import ROOT,required

OUT=ROOT/'data/phase5-clean';OUT.mkdir(parents=True,exist_ok=True)
POSTGRES=os.environ.get('LEXLEDGER_POSTGRES_CONTAINER','lexledger-postgres-1')
base=make_url(required('DATABASE_URL'));name='lexledger_verify_'+secrets.token_hex(5)
restore=name+'_restore';children=[];saved={}

def env_for(db):
    env={**os.environ,'PYTHONPATH':str(ROOT/'backend'),'MONGO_DB':db,'LEXLEDGER_ALLOWED_ORIGINS':'http://127.0.0.1:5184,http://127.0.0.1:58004'}
    for key in ('DATABASE_URL','RUNTIME_DATABASE_URL','WORKER_DATABASE_URL'):
        env[key]=make_url(required(key)).set(database=db).render_as_string(hide_password=False)
    return env

def create_db(db):
    assert db.startswith('lexledger_verify_') and db.replace('_','').isalnum()
    with create_engine(base,isolation_level='AUTOCOMMIT').connect() as c:c.exec_driver_sql('CREATE DATABASE "'+db+'"')

def run(args,env,cwd=ROOT,log=None):
    result=subprocess.run([str(a) for a in args],cwd=cwd,env=env,capture_output=True,text=True)
    if log:(OUT/log).write_text(result.stdout+result.stderr)
    if result.returncode:raise RuntimeError(f'{args[0:2]} failed; see {log or "private output"}')
    return result.stdout

def start(args,env,cwd=ROOT):
    child=subprocess.Popen([str(a) for a in args],cwd=cwd,env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL);children.append(child);return child

def stop(child):
    if child.poll() is None:
        child.terminate()
        try:child.wait(timeout=10)
        except subprocess.TimeoutExpired:child.kill();child.wait()

def fingerprint(db,env):
    sql={};eng=create_engine(env['DATABASE_URL'])
    with eng.connect() as c:
        for schema in ('public','auth','vault','ocr'):
            for table in inspect(c).get_table_names(schema=schema):
                quoted='"'+schema+'"."'+table+'"'
                data=[json.dumps(r,sort_keys=True,default=str) for r in c.execute(text('SELECT to_jsonb(t) FROM '+quoted+' t')).scalars()]
                sql[schema+'.'+table]={'count':len(data),'sha256':hashlib.sha256('\n'.join(sorted(data)).encode()).hexdigest()}
    eng.dispose();mongo={}
    with MongoClient(required('MONGO_URI')) as client:
        for table in client[db].list_collection_names():
            data=[json_util.dumps(r,sort_keys=True) for r in client[db][table].find({})]
            mongo[table]={'count':len(data),'sha256':hashlib.sha256('\n'.join(sorted(data)).encode()).hexdigest()}
    return {'sql':sql,'mongo':mongo}

try:
    # Preserve existing demo metadata/screenshots; browser fixtures write their usual local artifacts.
    for filename in ('phase5-corpus.json','phase4-browser-demo.json','phase4-review.png','phase4-conflict.png'):
        p=ROOT/'data'/filename
        saved[filename]=p.read_bytes() if p.exists() else None
    create_db(name);env=env_for(name)
    run([ROOT/'.venv/bin/alembic','-c','backend/alembic.ini','upgrade','head'],env,log='migrations.txt')
    for module in ('seed_phase2','import_demo_blobs','seed_phase4','seed_phase5'):
        run([ROOT/'.venv/bin/python','-m','app.'+module],env,log=module+'.txt')
    result=run([ROOT/'.venv/bin/pytest','backend/tests','-q'],env,log='integration.txt');print(result[-1500:],flush=True)
    api=start([ROOT/'.venv/bin/uvicorn','app.main:app','--host','127.0.0.1','--port','58004'],env)
    vite=start(['node','node_modules/vite/bin/vite.js','--host','127.0.0.1','--port','5184'],{**env,'LEXLEDGER_API_URL':'http://127.0.0.1:58004'},ROOT/'frontend')
    import httpx
    for _ in range(100):
        try:
            if httpx.get('http://127.0.0.1:5184/health/ready').status_code==200:break
        except httpx.HTTPError:pass
        time.sleep(.2)
    browser_env={**env,'LEXLEDGER_BASE_URL':'http://127.0.0.1:5184'}
    # Same real browser correction scenario; new DB, fresh migrations and GridFS.
    browser=run(['node','node_modules/@playwright/test/cli.js','test'],browser_env,ROOT/'frontend',log='browser-correction.txt')
    print(browser[-800:],flush=True)
    for filename in ('phase4-browser-demo.json','phase4-review.png','phase4-conflict.png'):
        shutil.copyfile(ROOT/'data'/filename,OUT/filename)
    stop(vite);stop(api)
    normal=run([ROOT/'.venv/bin/python',ROOT/'scripts/verify_normal_worker.py'],env,log='normal-worker.txt')
    print(normal,flush=True)
    # Trusted development TLS endpoint, verified with its explicit local certificate; secure cookie.
    cert=OUT/'localhost.crt';key=OUT/'localhost.key'
    run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-keyout',key,'-out',cert,'-days','2','-subj','/CN=127.0.0.1','-addext','subjectAltName=IP:127.0.0.1'],env,log='tls-generation.txt');key.chmod(0o600)
    tls=start([ROOT/'.venv/bin/uvicorn','app.main:app','--host','127.0.0.1','--port','58944','--ssl-keyfile',key,'--ssl-certfile',cert],{**env,'COOKIE_SECURE':'true','LEXLEDGER_ALLOWED_ORIGINS':'https://127.0.0.1:58944'})
    context=ssl.create_default_context(cafile=str(cert));tls_result={}
    with httpx.Client(verify=context,base_url='https://127.0.0.1:58944') as client:
        for _ in range(100):
            try:
                if client.get('/health/ready').status_code==200:break
            except httpx.HTTPError:pass
            time.sleep(.2)
        response=client.post('/api/auth/login',headers={'X-LexLedger-Request':'1','Origin':'https://127.0.0.1:58944'},json={'email':'advocate@lexledger.example.invalid','password':required('DEMO_PASSWORD')})
        assert response.status_code==200
        assert 'Secure' in response.headers['set-cookie'] and 'HttpOnly' in response.headers['set-cookie']
        assert client.get('/api/reports/query').status_code==200
        tls_result={'verified_ca':True,'https_login':200,'authenticated_report':200,'secure_cookie':True,'scope':'Local self-signed trusted development TLS; production certificate lifecycle unverified'}
    stop(tls)
    run([ROOT/'.venv/bin/python','-c','from app.ocr_worker import flush_audit\nwhile flush_audit():pass'],env,log='audit-flush.txt')
    before=fingerprint(name,env)
    dump=OUT/'postgres.dump'
    with dump.open('wb') as handle:
        subprocess.run(['podman','exec',POSTGRES,'pg_dump','-U',base.username,'-d',name,'-Fc'],stdout=handle,check=True)
    dump.chmod(0o600)
    indexes={}
    with MongoClient(required('MONGO_URI')) as client:
        for table in client[name].list_collection_names():
            with gzip.open(OUT/(table+'.bson.gz'),'wb') as handle:
                for row in client[name][table].find({}):handle.write(encode(row))
            (OUT/(table+'.bson.gz')).chmod(0o600)
            indexes[table]=list(client[name][table].list_indexes())
    (OUT/'mongo-indexes.json').write_text(json_util.dumps(indexes));(OUT/'mongo-indexes.json').chmod(0o600)
    create_db(restore);restore_env=env_for(restore)
    with dump.open('rb') as handle:subprocess.run(['podman','exec','-i',POSTGRES,'pg_restore','-U',base.username,'-d',restore,'--exit-on-error'],stdin=handle,check=True)
    with MongoClient(required('MONGO_URI')) as client:
        for table,specs in indexes.items():
            records=decode_all(gzip.open(OUT/(table+'.bson.gz'),'rb').read())
            if records:client[restore][table].insert_many(records)
            for spec in specs:
                if spec['name']=='_id_':continue
                client[restore][table].create_index(list(spec['key'].items()),**{k:v for k,v in spec.items() if k not in ('key','v','ns')})
    after=fingerprint(restore,restore_env);assert before==after,'Restore fingerprints differ'
    check=json.loads(run([ROOT/'.venv/bin/python','-m','app.reconcile'],restore_env,log='restore-reconciliation.json'));assert check['ok'],check
    with create_engine(env['DATABASE_URL']).connect() as c:migration_head=c.scalar(text('SELECT version_num FROM alembic_version'))
    report={'migration_head':migration_head,'fresh_database':name,'restore_database':restore,'fresh_migration':True,'full_integration':result.strip().splitlines()[-1],
        'fresh_browser_correction':browser.strip().splitlines()[-1],'normal_worker':json.loads(normal),'tls':tls_result,
        'restore_fingerprints_match':True,'tables':len(before['sql']),'collections':len(before['mongo']),'reconciliation':check,'fingerprints':before,
        'limits':['Quiescent coordinated logical backup; no live cross-store snapshot guarantee','Same host/engine; not disaster recovery or independent machine validation','Disposable verification databases retained; no existing DB reset']}
    (OUT/'report.json').write_text(json.dumps(report,indent=2));print(json.dumps({k:v for k,v in report.items() if k!='fingerprints'},indent=2),flush=True)
finally:
    for child in children:stop(child)
    for filename,content in saved.items():
        p=ROOT/'data'/filename
        if content is not None:p.write_bytes(content)
        elif p.exists():p.unlink()
