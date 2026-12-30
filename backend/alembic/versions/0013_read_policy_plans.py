"""Evaluate authenticated membership sets once per query instead of once per case row."""
from alembic import op
revision='0013_read_policy_plans'
down_revision='0012_phase5_reports'
branch_labels=None
depends_on=None

def upgrade():
    op.get_bind().exec_driver_sql('''
CREATE FUNCTION auth.readable_cases() RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT case_id FROM public.case_access WHERE user_id=(SELECT auth.uid())
$$;
REVOKE EXECUTE ON FUNCTION auth.readable_cases() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.readable_cases() TO lexledger_runtime;
ALTER POLICY cases_read ON cases USING((SELECT auth.app_role())='admin' OR case_id IN(SELECT auth.readable_cases()));
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['case_party','case_statute','hearings','tasks','invoices','case_advocate','task_alerts'] LOOP
  EXECUTE format('ALTER POLICY scoped_read ON %I USING((SELECT auth.app_role())=''admin'' OR case_id IN(SELECT auth.readable_cases()))',t);
 END LOOP;
END $$;
''',execution_options={'no_parameters':True})

def downgrade():raise RuntimeError('Forward-only access policy optimization')
