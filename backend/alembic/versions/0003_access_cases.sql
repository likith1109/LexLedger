DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='lexledger_runtime') THEN
  CREATE ROLE lexledger_runtime LOGIN;
 END IF;
END $$;
ALTER ROLE lexledger_runtime NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
CREATE SCHEMA auth;
REVOKE ALL ON SCHEMA auth FROM PUBLIC;
GRANT USAGE ON SCHEMA public,auth TO lexledger_runtime;
CREATE TABLE auth.sessions (
 token_hash text PRIMARY KEY,
 user_id uuid NOT NULL REFERENCES public.users(user_id),
 expires_at timestamptz NOT NULL DEFAULT now()+interval '8 hours'
);
CREATE INDEX sessions_user ON auth.sessions(user_id);
CREATE TABLE auth.login_attempts (
 email text PRIMARY KEY, failures integer NOT NULL DEFAULT 0,
 window_start timestamptz NOT NULL DEFAULT now()
);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT user_id FROM auth.sessions WHERE token_hash=encode(public.digest(
 coalesce(current_setting('lexledger.token',true),''),'sha256'),'hex') AND expires_at>statement_timestamp()
$$;
CREATE FUNCTION auth.app_role() RETURNS text LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ SELECT role FROM public.users WHERE user_id=auth.uid() $$;
CREATE FUNCTION auth.case_read(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT coalesce(auth.app_role()='admin' OR EXISTS(SELECT 1 FROM public.case_access
 WHERE case_id=target AND user_id=auth.uid()),false)
$$;
CREATE FUNCTION auth.case_manage(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT coalesce(auth.app_role()='admin' OR (auth.app_role()='advocate' AND EXISTS(
 SELECT 1 FROM public.case_access WHERE case_id=target AND user_id=auth.uid() AND access_level='manage')),false)
$$;
CREATE FUNCTION auth.case_write(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT coalesce(auth.app_role()='admin' OR (auth.app_role() IN ('advocate','paralegal') AND EXISTS(
 SELECT 1 FROM public.case_access WHERE case_id=target AND user_id=auth.uid() AND access_level IN ('write','manage'))),false)
$$;
CREATE FUNCTION auth.doc_read(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT coalesce(bool_or(auth.case_read(case_id) AND
 (privilege_level='standard' OR (privilege_level='confidential' AND auth.app_role()<>'client')
 OR (privilege_level='privileged' AND auth.app_role() IN ('admin','advocate')))),false)
 FROM public.documents WHERE doc_id=target
$$;
CREATE FUNCTION auth.party_read(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM public.case_party WHERE party_id=target AND auth.case_read(case_id))
$$;
CREATE FUNCTION auth.party_write(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM public.case_party WHERE party_id=target AND auth.case_write(case_id))
 AND NOT EXISTS(SELECT 1 FROM public.case_party WHERE party_id=target AND NOT auth.case_write(case_id))
$$;
CREATE FUNCTION auth.login(address text,secret text,token text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE u public.users; a auth.login_attempts;
BEGIN
 IF length(token)<40 OR length(token)>128 OR octet_length(secret)>72 THEN RETURN NULL; END IF;
 INSERT INTO auth.login_attempts(email) VALUES(lower(address)) ON CONFLICT DO NOTHING;
 SELECT * INTO a FROM auth.login_attempts WHERE email=lower(address) FOR UPDATE;
 IF a.window_start<clock_timestamp()-interval '15 minutes' THEN
  UPDATE auth.login_attempts SET failures=0,window_start=clock_timestamp() WHERE email=lower(address);
 ELSIF a.failures>=5 THEN RETURN NULL;
 END IF;
 SELECT * INTO u FROM public.users WHERE lower(email)=lower(address);
 IF NOT FOUND THEN
  PERFORM public.crypt(secret,public.gen_salt('bf',12));
 ELSIF u.password_hash=public.crypt(secret,u.password_hash) THEN
  DELETE FROM auth.sessions WHERE expires_at<clock_timestamp();
  INSERT INTO auth.sessions(token_hash,user_id) VALUES(encode(public.digest(token,'sha256'),'hex'),u.user_id);
  UPDATE auth.login_attempts SET failures=0 WHERE email=lower(address);
  RETURN jsonb_build_object('user_id',u.user_id,'email',u.email,'display_name',u.display_name,'role',u.role);
 END IF;
 UPDATE auth.login_attempts SET failures=failures+1 WHERE email=lower(address);
 RETURN NULL;
END $$;
CREATE FUNCTION auth.me() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_build_object('user_id',user_id,'email',email,'display_name',display_name,'role',role)
 FROM public.users WHERE user_id=auth.uid()
$$;
CREATE FUNCTION auth.logout() RETURNS void LANGUAGE sql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 DELETE FROM auth.sessions WHERE token_hash=encode(public.digest(coalesce(current_setting('lexledger.token',true),''),'sha256'),'hex')
$$;
CREATE FUNCTION auth.provision(address text,person text,kind text,secret text,bar text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE id uuid;
BEGIN
 IF auth.app_role() IS DISTINCT FROM 'admin' THEN RAISE EXCEPTION 'admin required' USING ERRCODE='42501'; END IF;
 IF octet_length(secret)<12 OR octet_length(secret)>72 THEN RAISE EXCEPTION 'password must be 12-72 bytes' USING ERRCODE='23514'; END IF;
 INSERT INTO public.users(email,display_name,role,password_hash)
 VALUES(lower(address),person,kind,public.crypt(secret,public.gen_salt('bf',12))) RETURNING user_id INTO id;
 IF kind='advocate' THEN
  INSERT INTO public.advocates(user_id,bar_council_no) VALUES(id,bar);
 END IF;
 RETURN id;
END $$;
CREATE FUNCTION auth.directory() RETURNS TABLE(user_id uuid,display_name text,role text,advocate_id uuid,bar_council_no text)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT u.user_id,u.display_name,u.role,a.advocate_id,a.bar_council_no
 FROM public.users u LEFT JOIN public.advocates a USING(user_id) WHERE auth.uid() IS NOT NULL
$$;
CREATE FUNCTION auth.create_case(court uuid,number text,kind text,filed date) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE id uuid;
BEGIN
 IF coalesce(auth.app_role(),'') NOT IN ('admin','advocate') THEN RAISE EXCEPTION 'case creator role required' USING ERRCODE='42501'; END IF;
 INSERT INTO public.cases(court_id,case_no,case_type,filed_on) VALUES(court,number,kind,filed) RETURNING case_id INTO id;
 INSERT INTO public.case_access(case_id,user_id,access_level,granted_by) VALUES(id,auth.uid(),'manage',auth.uid());
 RETURN id;
END $$;

-- Extend (rather than replace) the established date history; manual actions have no fake evidence.
ALTER TABLE hearing_date_revisions ADD COLUMN changed_by uuid REFERENCES users(user_id);
DO $$ DECLARE c record; BEGIN
 FOR c IN SELECT conname FROM pg_constraint WHERE conrelid='hearing_date_revisions'::regclass
 AND contype='c' AND pg_get_constraintdef(oid) LIKE '%origin%' LOOP
  EXECUTE format('ALTER TABLE hearing_date_revisions DROP CONSTRAINT %I',c.conname);
 END LOOP;
END $$;
ALTER TABLE hearing_date_revisions ADD CONSTRAINT hearing_revision_origin CHECK (
 (origin='baseline' AND supersedes_revision_id IS NULL AND effective_at='-infinity'::timestamptz
  AND pending_fact_id IS NULL AND doc_id IS NULL AND version IS NULL AND sha256 IS NULL AND source_page IS NULL
  AND source_entry_id IS NULL AND reviewed_by IS NULL AND reviewed_at IS NULL AND changed_by IS NULL)
 OR (origin='approved' AND supersedes_revision_id IS NOT NULL AND isfinite(effective_at)
  AND pending_fact_id IS NOT NULL AND doc_id IS NOT NULL AND version IS NOT NULL AND sha256 IS NOT NULL
  AND source_page IS NOT NULL AND source_entry_id IS NOT NULL AND reviewed_by IS NOT NULL AND changed_by IS NULL
  AND reviewed_at IS NOT NULL AND isfinite(reviewed_at) AND effective_at<=reviewed_at AND reviewed_at<=recorded_at)
 OR (origin='manual' AND supersedes_revision_id IS NOT NULL AND isfinite(effective_at)
  AND pending_fact_id IS NULL AND doc_id IS NULL AND version IS NULL AND sha256 IS NULL AND source_page IS NULL
  AND source_entry_id IS NULL AND reviewed_by IS NULL AND changed_by IS NOT NULL AND reviewed_at IS NOT NULL
  AND effective_at<=reviewed_at AND reviewed_at<=recorded_at)
);
CREATE OR REPLACE FUNCTION prepare_hearing_revision() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE h hearings; previous hearing_date_revisions; f pending_facts;
BEGIN
 SELECT * INTO h FROM hearings WHERE hearing_id=NEW.hearing_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown hearing' USING ERRCODE='23503'; END IF;
 SELECT * INTO previous FROM hearing_date_revisions WHERE hearing_id=NEW.hearing_id ORDER BY recorded_at DESC LIMIT 1;
 NEW.recorded_at := greatest(clock_timestamp(),previous.recorded_at+interval '1 microsecond');
 IF NEW.origin='baseline' THEN
  IF previous.revision_id IS NOT NULL OR NEW.hearing_date IS DISTINCT FROM h.hearing_date THEN
   RAISE EXCEPTION 'baseline must match hearing and be first' USING ERRCODE='23514'; END IF;
 ELSIF NEW.origin='manual' THEN
  IF NOT auth.case_manage(h.case_id) OR NEW.changed_by IS DISTINCT FROM auth.uid() OR NEW.effective_at<previous.effective_at THEN
   RAISE EXCEPTION 'manual revision needs manager identity and nondecreasing effective time' USING ERRCODE='42501'; END IF;
  NEW.reviewed_at:=clock_timestamp();
  NEW.recorded_at:=greatest(NEW.recorded_at,NEW.reviewed_at);
  NEW.supersedes_revision_id:=previous.revision_id;
 ELSE
  SELECT * INTO f FROM pending_facts WHERE fact_id=NEW.pending_fact_id;
  IF NOT FOUND OR f.status<>'approved' OR f.target_hearing_id IS DISTINCT FROM NEW.hearing_id
   OR f.case_id IS DISTINCT FROM h.case_id OR f.hearing_base_revision_id IS DISTINCT FROM previous.revision_id
   OR (NEW.hearing_date,NEW.effective_at,NEW.doc_id,NEW.version,NEW.sha256,NEW.source_page,
       NEW.source_entry_id,NEW.reviewed_by,NEW.reviewed_at,NEW.review_reason)
      IS DISTINCT FROM (f.proposed_hearing_date,f.hearing_effective_at,f.doc_id,f.version,f.sha256,f.source_page,
       f.source_entry_id,f.reviewed_by,f.reviewed_at,f.review_reason) OR NEW.effective_at<previous.effective_at THEN
   RAISE EXCEPTION 'revision needs matching approved evidence and current base' USING ERRCODE='23514'; END IF;
  NEW.supersedes_revision_id:=previous.revision_id;
 END IF;
 RETURN NEW;
END $$;
ALTER FUNCTION hearing_initial_revision() SECURITY DEFINER;
ALTER FUNCTION hearing_initial_revision() SET search_path=pg_catalog,public,pg_temp;
CREATE FUNCTION auth.reschedule(target uuid,new_date date,next_hearing date,reason text) RETURNS uuid
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE h public.hearings; id uuid;
BEGIN
 SELECT * INTO h FROM public.hearings WHERE hearing_id=target FOR UPDATE;
 IF NOT FOUND OR NOT auth.case_manage(h.case_id) THEN RAISE EXCEPTION 'case manager required' USING ERRCODE='42501'; END IF;
 INSERT INTO public.hearing_date_revisions(hearing_id,hearing_date,effective_at,origin,changed_by,review_reason)
 VALUES(target,new_date,clock_timestamp(),'manual',auth.uid(),reason) RETURNING revision_id INTO id;
 UPDATE public.hearings SET hearing_date=new_date,next_date=next_hearing WHERE hearing_id=target;
 RETURN id;
END $$;

CREATE TABLE task_alerts (
 task_id uuid PRIMARY KEY REFERENCES tasks(task_id), case_id uuid NOT NULL REFERENCES cases(case_id),
 title text NOT NULL,due_date date NOT NULL,status text NOT NULL
);
CREATE FUNCTION refresh_task_alert() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 INSERT INTO public.task_alerts(task_id,case_id,title,due_date,status)
 VALUES(NEW.task_id,NEW.case_id,NEW.title,NEW.due_date,NEW.status)
 ON CONFLICT(task_id) DO UPDATE SET title=EXCLUDED.title,due_date=EXCLUDED.due_date,status=EXCLUDED.status,case_id=EXCLUDED.case_id;
 RETURN NEW;
END $$;
INSERT INTO task_alerts SELECT task_id,case_id,title,due_date,status FROM tasks;
CREATE TRIGGER tasks_alert AFTER INSERT OR UPDATE ON tasks FOR EACH ROW EXECUTE FUNCTION refresh_task_alert();

-- Policies use small security-definer membership predicates to avoid RLS recursion.
ALTER TABLE cases ENABLE ROW LEVEL SECURITY;
CREATE POLICY cases_read ON cases FOR SELECT USING(auth.case_read(case_id));
CREATE POLICY cases_change ON cases FOR UPDATE USING(auth.case_manage(case_id)) WITH CHECK(auth.case_manage(case_id));
ALTER TABLE case_access ENABLE ROW LEVEL SECURITY;
CREATE POLICY access_read ON case_access FOR SELECT USING(auth.case_manage(case_id) OR user_id=auth.uid());
CREATE POLICY access_insert ON case_access FOR INSERT WITH CHECK(auth.case_manage(case_id) AND granted_by=auth.uid());
CREATE POLICY access_update ON case_access FOR UPDATE USING(auth.case_manage(case_id)) WITH CHECK(auth.case_manage(case_id) AND granted_by=auth.uid());
CREATE POLICY access_delete ON case_access FOR DELETE USING(auth.case_manage(case_id) AND user_id<>auth.uid());
ALTER TABLE users ENABLE ROW LEVEL SECURITY;
CREATE POLICY users_read ON users FOR SELECT USING(user_id=auth.uid() OR auth.app_role()='admin');
ALTER TABLE advocates ENABLE ROW LEVEL SECURITY;
CREATE POLICY advocates_read ON advocates FOR SELECT USING(auth.uid() IS NOT NULL);
ALTER TABLE courts ENABLE ROW LEVEL SECURITY;
CREATE POLICY courts_read ON courts FOR SELECT USING(auth.uid() IS NOT NULL);
ALTER TABLE statutes ENABLE ROW LEVEL SECURITY;
CREATE POLICY statutes_read ON statutes FOR SELECT USING(auth.uid() IS NOT NULL);
CREATE POLICY statutes_insert ON statutes FOR INSERT WITH CHECK(auth.app_role() IN ('admin','advocate','paralegal'));
ALTER TABLE parties ENABLE ROW LEVEL SECURITY;
CREATE POLICY parties_read ON parties FOR SELECT USING(auth.party_read(party_id));
CREATE POLICY parties_insert ON parties FOR INSERT WITH CHECK(auth.app_role() IN ('admin','advocate','paralegal'));
CREATE POLICY parties_update ON parties FOR UPDATE USING(auth.party_write(party_id)) WITH CHECK(auth.party_write(party_id));
ALTER TABLE party_contacts ENABLE ROW LEVEL SECURITY;
CREATE POLICY contacts_read ON party_contacts FOR SELECT USING(auth.party_read(party_id));
CREATE POLICY contacts_insert ON party_contacts FOR INSERT WITH CHECK(auth.party_write(party_id));
CREATE POLICY contacts_update ON party_contacts FOR UPDATE USING(auth.party_write(party_id)) WITH CHECK(auth.party_write(party_id));
DO $$ DECLARE t text; predicate text; BEGIN
 FOREACH t IN ARRAY ARRAY['case_party','case_statute','hearings','tasks','invoices','case_advocate','task_alerts'] LOOP
  EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY',t);
  EXECUTE format('CREATE POLICY scoped_read ON %I FOR SELECT USING(auth.case_read(case_id))',t);
  IF t<>'task_alerts' THEN
   predicate:=CASE WHEN t IN ('invoices','case_advocate') THEN 'auth.case_manage(case_id)' ELSE 'auth.case_write(case_id)' END;
   EXECUTE format('CREATE POLICY scoped_insert ON %I FOR INSERT WITH CHECK(%s)',t,predicate);
   EXECUTE format('CREATE POLICY scoped_update ON %I FOR UPDATE USING(%s) WITH CHECK(%s)',t,predicate,predicate);
  END IF;
 END LOOP;
END $$;
ALTER TABLE payments ENABLE ROW LEVEL SECURITY;
CREATE POLICY payment_read ON payments FOR SELECT USING(EXISTS(SELECT 1 FROM invoices i WHERE i.invoice_id=payments.invoice_id));
CREATE POLICY payment_insert ON payments FOR INSERT WITH CHECK(EXISTS(SELECT 1 FROM invoices i WHERE i.invoice_id=payments.invoice_id AND auth.case_manage(i.case_id)));
ALTER TABLE documents ENABLE ROW LEVEL SECURITY;
CREATE POLICY document_read ON documents FOR SELECT USING(auth.doc_read(doc_id));
ALTER TABLE document_versions ENABLE ROW LEVEL SECURITY;
CREATE POLICY version_read ON document_versions FOR SELECT USING(auth.doc_read(doc_id));
ALTER TABLE custody_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY event_read ON custody_events FOR SELECT USING(auth.doc_read(doc_id));
ALTER TABLE pending_facts ENABLE ROW LEVEL SECURITY;
CREATE POLICY fact_read ON pending_facts FOR SELECT USING(auth.case_read(case_id) AND auth.doc_read(doc_id));
ALTER TABLE hearing_date_revisions ENABLE ROW LEVEL SECURITY;
CREATE POLICY history_read ON hearing_date_revisions FOR SELECT USING(
 EXISTS(SELECT 1 FROM hearings h WHERE h.hearing_id=hearing_date_revisions.hearing_id)
 AND (doc_id IS NULL OR auth.doc_read(doc_id)));
ALTER TABLE job_outbox ENABLE ROW LEVEL SECURITY; -- no runtime access/policy; worker is deferred.
ALTER VIEW invoice_balances SET (security_invoker=true);
ALTER VIEW official_hearing_dates SET (security_invoker=true);
CREATE VIEW deadline_alerts WITH(security_invoker=true) AS
 SELECT *,due_date<current_date AS overdue FROM task_alerts WHERE status NOT IN ('done','cancelled') AND due_date<=current_date+7;
CREATE VIEW cause_list WITH(security_invoker=true) AS
 SELECT h.*,c.case_no,c.court_id FROM hearings h JOIN cases c USING(case_id) WHERE c.status<>'closed';
CREATE VIEW advocate_workload WITH(security_invoker=true) AS
 SELECT a.advocate_id,a.case_id,c.case_no,a.role,a.valid_from,a.valid_to,
 (SELECT count(*) FROM tasks t WHERE t.case_id=a.case_id AND t.status NOT IN ('done','cancelled')) open_tasks
 FROM case_advocate a JOIN cases c USING(case_id)
 WHERE c.status<>'closed' AND a.valid_from<=current_date AND (a.valid_to IS NULL OR a.valid_to>current_date);

-- No arbitrary user updates, evidence/approval writes, schema creation, or owner-role membership.
GRANT SELECT ON alembic_version,cases,courts,advocates,statutes,parties,party_contacts,case_access,
 case_party,case_advocate,case_statute,hearings,tasks,invoices,payments,documents,document_versions,
 custody_events,pending_facts,hearing_date_revisions,task_alerts,invoice_balances,deadline_alerts,
 cause_list,advocate_workload TO lexledger_runtime;
GRANT SELECT(user_id,display_name,role) ON users TO lexledger_runtime;
GRANT INSERT ON statutes,parties,party_contacts,case_access,case_party,case_advocate,case_statute,hearings,tasks,invoices,payments TO lexledger_runtime;
GRANT UPDATE ON cases,parties,party_contacts,case_access,case_party,case_advocate,hearings,tasks,invoices TO lexledger_runtime;
GRANT DELETE ON case_access TO lexledger_runtime;
GRANT EXECUTE ON FUNCTION public.digest(text,text),public.pgp_sym_encrypt(text,text),public.pgp_sym_decrypt(bytea,text) TO lexledger_runtime;
REVOKE ALL ON ALL TABLES IN SCHEMA auth FROM PUBLIC,lexledger_runtime;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA auth FROM PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA auth TO lexledger_runtime;
REVOKE EXECUTE ON FUNCTION refresh_task_alert() FROM PUBLIC;
