"""Runnable parameterized queries as the restricted authenticated role; no secrets printed."""
import secrets,sys,json
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.db import runtime_engine
from app.config import required
from sqlalchemy import text
role=sys.argv[1] if len(sys.argv)>1 else 'advocate'
assert role in ('admin','advocate','paralegal','client','auditor')
token=secrets.token_urlsafe(32)
with runtime_engine().begin() as c:
 assert c.scalar(text('SELECT auth.login(:email,:password,:token)'),{'email':role+'@lexledger.example.invalid','password':required('DEMO_PASSWORD'),'token':token})
queries={
 'caller':('SELECT current_user,auth.app_role()',{}),
 'accessible_cases':('SELECT case_no,case_type,status FROM report_cases ORDER BY case_no LIMIT :limit',{'limit':10}),
 'hearings':('SELECT case_no,hearing_date,delay_days FROM report_hearings ORDER BY hearing_date LIMIT :limit',{'limit':10}),
 'billing':('SELECT case_no,invoice_no,balance,payment_status FROM report_billing ORDER BY case_no LIMIT :limit',{'limit':10}),
 'version_sources':("SELECT v.doc_id,v.version,v.sha256,e.entry_id,e.entry_hash FROM document_versions v JOIN custody_events e USING(doc_id,version) WHERE e.action='uploaded' LIMIT :limit",{'limit':10})}
with runtime_engine().begin() as c:
 c.exec_driver_sql('SET TRANSACTION READ ONLY');c.execute(text("SELECT set_config('lexledger.token',:token,true)"),{'token':token})
 for name,(query,params) in queries.items():
  print(name,json.dumps([dict(r) for r in c.execute(text(query),params).mappings()],default=str))
