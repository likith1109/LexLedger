"""Approved security-invoker reporting views and general activity audit."""
from alembic import op
revision='0012_phase5_reports'
down_revision='0011_analysis_custody'
branch_labels=None
depends_on=None

def upgrade():
    op.get_bind().exec_driver_sql('''
CREATE TABLE trained_analysis_registry (
 analysis_key text PRIMARY KEY,doc_id uuid NOT NULL,version integer NOT NULL,sha256 text NOT NULL,
 model_sha256 text NOT NULL CHECK(model_sha256 ~ '^[0-9a-f]{64}$'),result_sha256 text NOT NULL CHECK(result_sha256 ~ '^[0-9a-f]{64}$'),
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(doc_id,version,sha256) REFERENCES document_versions(doc_id,version,sha256),UNIQUE(doc_id,version,model_sha256));
ALTER TABLE trained_analysis_registry ENABLE ROW LEVEL SECURITY;
CREATE POLICY trained_read ON trained_analysis_registry FOR SELECT USING(auth.doc_read(doc_id));
CREATE TRIGGER trained_immutable BEFORE UPDATE OR DELETE ON trained_analysis_registry FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER trained_no_truncate BEFORE TRUNCATE ON trained_analysis_registry FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();
GRANT SELECT ON trained_analysis_registry TO lexledger_runtime;
CREATE FUNCTION auth.register_trained(key text,d uuid,v integer,m text,h text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ DECLARE source text; old_hash text; BEGIN
 IF NOT auth.doc_read(d) THEN RAISE EXCEPTION 'source denied' USING ERRCODE='42501'; END IF;
 SELECT sha256 INTO source FROM public.document_versions WHERE doc_id=d AND version=v;
 INSERT INTO public.trained_analysis_registry(analysis_key,doc_id,version,sha256,model_sha256,result_sha256) VALUES(key,d,v,source,m,h) ON CONFLICT DO NOTHING;
 SELECT result_sha256 INTO old_hash FROM public.trained_analysis_registry WHERE analysis_key=key AND doc_id=d AND version=v AND model_sha256=m;
 IF old_hash IS DISTINCT FROM h THEN RAISE EXCEPTION 'trained result immutable' USING ERRCODE='23514'; END IF;
END $$;
REVOKE EXECUTE ON FUNCTION auth.register_trained(text,uuid,integer,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.register_trained(text,uuid,integer,text,text) TO lexledger_runtime;
CREATE VIEW report_cases WITH(security_invoker=true) AS
 SELECT c.case_id,c.case_no,c.case_type,c.status,c.filed_on,c.closed_on,ct.level AS court_level,
 greatest(current_date-c.filed_on,0) AS age_days FROM cases c JOIN courts ct USING(court_id);
CREATE VIEW report_hearings WITH(security_invoker=true) AS
 SELECT h.hearing_id,h.case_id,c.case_no,h.hearing_date,h.judge,h.delay_days,h.outcome
 FROM hearings h JOIN cases c USING(case_id);
CREATE VIEW report_tasks WITH(security_invoker=true) AS
 SELECT t.task_id,t.case_id,c.case_no,t.title,t.due_date,t.status FROM tasks t JOIN cases c USING(case_id);
CREATE VIEW report_billing WITH(security_invoker=true) AS
 SELECT b.case_id,c.case_no,b.invoice_no,b.amount,b.paid_amount,b.balance,b.payment_status
 FROM invoice_balances b JOIN cases c USING(case_id);
GRANT SELECT ON report_cases,report_hearings,report_tasks,report_billing TO lexledger_runtime;
CREATE FUNCTION auth.account_activity(kind text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 IF auth.uid() IS NULL OR kind NOT IN ('login.succeeded','logout') THEN RAISE EXCEPTION 'invalid account event' USING ERRCODE='42501'; END IF;
 INSERT INTO public.activity_events(actor_id,principal,action) VALUES(auth.uid(),'user',kind);
END $$;
REVOKE EXECUTE ON FUNCTION auth.account_activity(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.account_activity(text) TO lexledger_runtime;
''')

def downgrade():raise RuntimeError('Forward-only reporting checkpoint')
