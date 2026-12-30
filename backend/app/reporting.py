"""Finite NL intents compiled to bound, bounded queries over approved RLS views."""
from contextlib import contextmanager
import csv,io,re
from datetime import date
from typing import Literal
from uuid import UUID
from fastapi import APIRouter,Depends,HTTPException,Request
from fastapi.responses import Response
from sqlalchemy import text
from .auth import COOKIE,transaction
from .db import runtime_engine
from .cases import case,rows
from .analysis_api import audit
from .ml_models import models
from .privacy import redact

router=APIRouter(prefix='/api',tags=['Approved reporting, exports and predictions'])

REPORTS={
'cases':('SELECT * FROM report_cases WHERE (:status IS NULL OR status=:status) ORDER BY case_no LIMIT :limit',{'status':None}),
'hearings':('SELECT * FROM report_hearings WHERE (:day IS NULL OR hearing_date=CAST(:day AS date)) ORDER BY hearing_date,case_no LIMIT :limit',{'day':None}),
'overdue tasks':("SELECT * FROM report_tasks WHERE status IN ('todo','in_progress') AND due_date<current_date ORDER BY due_date LIMIT :limit",{}),
'billing':('SELECT * FROM report_billing ORDER BY case_no,invoice_no LIMIT :limit',{}),
'workload':('SELECT * FROM advocate_workload ORDER BY case_no LIMIT :limit',{})}

def compile_intent(question):
    value=question.lower().strip().rstrip('?.')
    if value in ('show cases','list cases','cases'):kind='cases';params={'status':None}
    elif value in ('show open cases','list open cases'):kind='cases';params={'status':'active'}
    elif value in ('show closed cases','list closed cases'):kind='cases';params={'status':'closed'}
    elif value in ('show hearings','show cause list','hearings'):kind='hearings';params={'day':None}
    elif re.fullmatch(r'show hearings on \d{4}-\d{2}-\d{2}',value):
        kind='hearings'
        try:params={'day':date.fromisoformat(value[-10:]).isoformat()}
        except ValueError:raise HTTPException(422,'Invalid report date')
    elif value in ('show overdue tasks','list overdue tasks'):kind='overdue tasks';params={}
    elif value in ('show billing','show outstanding invoices'):kind='billing';params={}
    elif value in ('show advocate workload','show workload'):kind='workload';params={}
    else:raise HTTPException(422,'Unsupported intent. Supported: show cases; show open cases; show closed cases; show hearings [on YYYY-MM-DD]; show overdue tasks; show billing; show advocate workload. SQL/free-form instructions are not accepted.')
    return kind,REPORTS[kind][0],{**params,'limit':200}

@contextmanager
def readonly(request):
    with runtime_engine().connect() as c:
        with c.begin():
            c.exec_driver_sql('SET TRANSACTION READ ONLY')
            c.exec_driver_sql("SET LOCAL statement_timeout='1500ms'")
            c.exec_driver_sql("SET LOCAL lock_timeout='500ms'")
            c.execute(text("SELECT set_config('lexledger.token',:t,true)"),{'t':request.cookies.get(COOKIE,'')})
            if not c.scalar(text('SELECT auth.me()')):raise HTTPException(401,'Sign in to continue')
            yield c

@router.get('/reports/query')
def report(request:Request,q:str='show cases',c=Depends(transaction)):
    kind,sql,params=compile_intent(q)
    with readonly(request) as read:data=rows(read,sql,**params)
    if request.state.user['role'] in ('client','auditor'):
        data=[{k:redact(v,True) if isinstance(v,str) else v for k,v in r.items()} for r in data]
    audit(c,None,None,None,'report.executed',{'intent':kind,'rows':len(data)})
    return {'intent':kind,'rows':data,'count':len(data),'limit':200,'sql_template':sql,'parameters':params,'read_only':True,'coverage':'Finite supported intents; no arbitrary NL-to-SQL generation'}


def csv_cell(value):
    result='' if value is None else str(value)
    return "'"+result if result.lstrip().startswith(('=','+','-','@','\t','\r')) else result

@router.get('/reports/export')
def export(request:Request,q:str='show cases',c=Depends(transaction)):
    result=report(request,q,c);data=result['rows'];out=io.StringIO();writer=csv.writer(out)
    if data:
        writer.writerow(data[0].keys())
        writer.writerows([csv_cell(r[k]) for k in data[0]] for r in data)
    audit(c,None,None,None,'report.exported',{'intent':result['intent'],'rows':len(data)})
    return Response(out.getvalue(),media_type='text/csv',headers={'Content-Disposition':'attachment; filename="lexledger-report.csv"'})

@router.get('/cases/{id}/predictions')
def predictions(id:UUID,c=Depends(transaction)):
    record=case(c,id);model,manifest=models()
    count=c.scalar(text("SELECT count(*) FROM hearings WHERE case_id=:cid AND hearing_date<=current_date AND lower(coalesce(outcome,''))='adjourned'"),{'cid':id})
    level=c.scalar(text('SELECT level FROM courts WHERE court_id=:id'),{'id':record['court_id']})
    age=max((date.today()-record['filed_on']).days,0)
    court={'district':0,'high':1,'supreme':2}.get(level,0);typecode={'civil':0,'criminal':1,'family':2}.get(record['case_type'],0)
    supported=level in ('district','high','supreme') and record['case_type'] in ('civil','criminal','family') and age<=119 and count<=6
    if not supported:return {'available':False,'reason':'Outside synthetic training support (court/type; age 0–119 days; 0–6 prior revisions). No extrapolated prediction shown.','metrics':manifest['metrics']}
    hearing,remaining=model['regressor'].predict([[court,typecode,count,age]])[0]
    audit(c,id,None,None,'prediction.viewed',{'model_sha256':manifest['sha256']})
    return {'available':True,'predicted_hearing_interval_days':round(float(hearing),1),'predicted_remaining_case_days':round(float(remaining),1),'predicted_total_case_days':round(age+float(remaining),1),
        'features':{'court_level':level,'case_type':record['case_type'],'past_recorded_adjournments':count,'age_days':age},
        'model_sha256':manifest['sha256'],'metrics':manifest['metrics'],'limitations':manifest['limitations']+['Adjournments count past hearings with outcome exactly adjourned; corrections are not counted','Predicts next interval, not observed delay_days or lateness','Advisory synthetic demonstration, not a litigation forecast']}
