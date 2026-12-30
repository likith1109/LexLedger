"""10k-case synthetic query sample in the disposable verification DB only."""
import json,sys,time,statistics,secrets
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.config import required,ROOT
from app.db import engine,runtime_engine
from app.seed import demo_id
from sqlalchemy import text
from sqlalchemy.engine import make_url
assert make_url(required('DATABASE_URL')).database.startswith('lexledger_verify_')
with engine().connect() as c:existing=c.scalar(text("SELECT substring(case_no from '^PERF-[^-]+-') FROM cases WHERE case_no LIKE 'PERF-%' LIMIT 1"))
prefix=existing or 'PERF-'+secrets.token_hex(4)+'-'
with engine().begin() as c:
 if not existing:c.execute(text("INSERT INTO cases(court_id,case_no,case_type,filed_on) SELECT :court,:prefix||g,'civil',current_date FROM generate_series(1,10000) g"),{'court':demo_id('court'),'prefix':prefix})
 if not existing:c.execute(text("INSERT INTO case_access(case_id,user_id,access_level,granted_by) SELECT case_id,:u,'read',:a FROM cases WHERE case_no LIKE :pattern"),{'u':demo_id('advocate'),'a':demo_id('admin'),'pattern':prefix+'%'})
 if not existing:c.execute(text("INSERT INTO hearings(case_id,hearing_date,judge,next_date) SELECT case_id,current_date+(row_number() OVER() % 365)::int,'Synthetic performance judge',current_date+400 FROM cases WHERE case_no LIKE :pattern"),{'pattern':prefix+'%'})
 c.exec_driver_sql('ANALYZE cases');c.exec_driver_sql('ANALYZE hearings');c.exec_driver_sql('ANALYZE case_access')
results={};token=secrets.token_urlsafe(32)
with runtime_engine().begin() as c:
 c.scalar(text('SELECT auth.login(:e,:p,:t)'),{'e':'advocate@lexledger.example.invalid','p':required('DEMO_PASSWORD'),'t':token})
for label,sql,params in [
 ('indexed_case_number','SELECT * FROM cases WHERE case_no=:n',{'n':prefix+'5000'}),
 ('indexed_hearing_date','SELECT * FROM hearings WHERE hearing_date=current_date+7 LIMIT 200',{}),
 ('approved_report','SELECT * FROM report_cases ORDER BY case_no LIMIT 200',{}),
 ('caller_count','SELECT count(*) FROM cases',{})]:
 durations=[]
 with runtime_engine().begin() as c:
  c.execute(text("SELECT set_config('lexledger.token',:t,true)"),{'t':token})
  c.exec_driver_sql("SET LOCAL statement_timeout='1900ms'")
  plan=c.execute(text('EXPLAIN (ANALYZE,BUFFERS,FORMAT JSON) '+sql),params).scalar()
  for _ in range(20):
   start=time.perf_counter();c.execute(text(sql),params).all();durations.append((time.perf_counter()-start)*1000)
 results[label]={'p50_ms':round(statistics.median(durations),3),'p95_ms':round(sorted(durations)[18],3),'max_ms':round(max(durations),3),'plan':plan}
assert all(r['max_ms']<2000 for r in results.values())
(ROOT/'data/phase5-clean/performance.json').write_text(json.dumps({'database':make_url(required('DATABASE_URL')).database,'synthetic_cases':10000,'samples_per_query':20,'queries':results,'limits':'Warm local single-client SQL sample, not concurrent/production HTTP SLA'},indent=2))
print(json.dumps({k:{a:b for a,b in v.items() if a!='plan'} for k,v in results.items()},indent=2))
