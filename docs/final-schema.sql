--
-- PostgreSQL database dump
--

\restrict 7MeQZxUrFOOl73iQknvfncp14h8UrJREGsm22mgmuySoDbHxJ6UXGfaK4BCOiUV

-- Dumped from database version 17.6 (Debian 17.6-2.pgdg13+1)
-- Dumped by pg_dump version 17.6 (Debian 17.6-2.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: auth; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA auth;


--
-- Name: ocr; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA ocr;


--
-- Name: vault; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA vault;


--
-- Name: btree_gist; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;


--
-- Name: EXTENSION btree_gist; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION btree_gist IS 'support for indexing common datatypes in GiST';


--
-- Name: pgcrypto; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


--
-- Name: EXTENSION pgcrypto; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';


--
-- Name: account_activity(text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.account_activity(kind text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 IF auth.uid() IS NULL OR kind NOT IN ('login.succeeded','logout') THEN RAISE EXCEPTION 'invalid account event' USING ERRCODE='42501'; END IF;
 INSERT INTO public.activity_events(actor_id,principal,action) VALUES(auth.uid(),'user',kind);
END $$;


--
-- Name: app_role(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.app_role() RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ SELECT role FROM public.users WHERE user_id=auth.uid() $$;


--
-- Name: can_review(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.can_review(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT coalesce(auth.app_role()='advocate' AND auth.case_write(target) AND EXISTS(
 SELECT 1 FROM public.advocates a JOIN public.case_advocate ca USING(advocate_id)
 WHERE a.user_id=auth.uid() AND ca.case_id=target AND ca.valid_from<=current_date
 AND (ca.valid_to IS NULL OR ca.valid_to>current_date)),false)
$$;


--
-- Name: case_manage(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.case_manage(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT coalesce(auth.app_role()='admin' OR (auth.app_role()='advocate' AND EXISTS(
 SELECT 1 FROM public.case_access WHERE case_id=target AND user_id=auth.uid() AND access_level='manage')),false)
$$;


--
-- Name: case_read(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.case_read(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT coalesce(auth.app_role()='admin' OR EXISTS(SELECT 1 FROM public.case_access
 WHERE case_id=target AND user_id=auth.uid()),false)
$$;


--
-- Name: case_write(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.case_write(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT coalesce(auth.app_role()='admin' OR (auth.app_role() IN ('advocate','paralegal') AND EXISTS(
 SELECT 1 FROM public.case_access WHERE case_id=target AND user_id=auth.uid() AND access_level IN ('write','manage'))),false)
$$;


--
-- Name: create_case(uuid, text, text, date); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.create_case(court uuid, number text, kind text, filed date) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE id uuid;
BEGIN
 IF coalesce(auth.app_role(),'') NOT IN ('admin','advocate') THEN RAISE EXCEPTION 'case creator role required' USING ERRCODE='42501'; END IF;
 INSERT INTO public.cases(court_id,case_no,case_type,filed_on) VALUES(court,number,kind,filed) RETURNING case_id INTO id;
 INSERT INTO public.case_access(case_id,user_id,access_level,granted_by) VALUES(id,auth.uid(),'manage',auth.uid());
 RETURN id;
END $$;


--
-- Name: directory(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.directory() RETURNS TABLE(user_id uuid, display_name text, role text, advocate_id uuid, bar_council_no text)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT u.user_id,u.display_name,u.role,a.advocate_id,a.bar_council_no
 FROM public.users u LEFT JOIN public.advocates a USING(user_id) WHERE auth.uid() IS NOT NULL
$$;


--
-- Name: doc_read(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.doc_read(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT coalesce(bool_or(auth.case_read(case_id) AND
 (privilege_level='standard' OR (privilege_level='confidential' AND auth.app_role()<>'client')
 OR (privilege_level='privileged' AND auth.app_role() IN ('admin','advocate')))),false)
 FROM public.documents WHERE doc_id=target
$$;


--
-- Name: document_event(uuid, integer, text, jsonb); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.document_event(target uuid, v integer, kind text, info jsonb) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE id uuid;
BEGIN
 PERFORM auth.lock_document(target);
 IF kind NOT IN ('viewed','downloaded','verified') OR jsonb_typeof(info)<>'object' THEN
  RAISE EXCEPTION 'invalid document action' USING ERRCODE='23514'; END IF;
 INSERT INTO public.custody_events(doc_id,version,action,actor_id,details)
 VALUES(target,v,kind,auth.uid(),info) RETURNING entry_id INTO id;
 RETURN id;
END $$;


--
-- Name: fail_upload(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.fail_upload(id uuid) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 UPDATE vault.uploads SET state='failed',updated_at=clock_timestamp() WHERE upload_id=id AND actor_id=auth.uid() AND state<>'registered'
$$;


--
-- Name: guard_upload_replay(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.guard_upload_replay() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 IF OLD.state='registered' AND auth.uid() IS NOT NULL AND NOT auth.doc_read(OLD.doc_id) THEN
  RAISE EXCEPTION 'document access revoked' USING ERRCODE='42501'; END IF;
 RETURN NEW;
END $$;


--
-- Name: hearing_context(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.hearing_context(target uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE h public.hearings; r public.hearing_date_revisions; visible boolean;
BEGIN
 SELECT * INTO h FROM public.hearings WHERE hearing_id=target;
 IF NOT FOUND OR NOT auth.case_read(h.case_id) THEN RETURN NULL; END IF;
 SELECT * INTO r FROM public.hearing_date_revisions WHERE hearing_id=target ORDER BY recorded_at DESC LIMIT 1;
 visible:=r.doc_id IS NULL OR auth.doc_read(r.doc_id);
 RETURN jsonb_build_object('hearing_id',target,'hearing_date',h.hearing_date,'judge',h.judge,
 'revision_id',CASE WHEN visible THEN r.revision_id END,'source_restricted',NOT visible,
 'source_doc_id',CASE WHEN visible THEN r.doc_id END,'source_version',CASE WHEN visible THEN r.version END,
 'source_page',CASE WHEN visible THEN r.source_page END,'source_sha256',CASE WHEN visible THEN r.sha256 END);
END $$;


--
-- Name: history_at(uuid, timestamp with time zone, timestamp with time zone); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.history_at(target uuid, effective_time timestamp with time zone, known_time timestamp with time zone) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE r public.hearing_date_revisions; cid uuid;
BEGIN
 SELECT case_id INTO cid FROM public.hearings WHERE hearing_id=target;
 IF NOT auth.case_read(cid) THEN RETURN NULL; END IF;
 SELECT * INTO r FROM public.hearing_date_revisions WHERE hearing_id=target AND effective_at<=effective_time AND recorded_at<=known_time
 ORDER BY effective_at DESC,recorded_at DESC LIMIT 1;
 IF NOT FOUND OR (r.doc_id IS NOT NULL AND NOT auth.doc_read(r.doc_id)) THEN RETURN NULL; END IF;
 RETURN to_jsonb(r);
END $$;


--
-- Name: lock_document(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.lock_document(target uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 IF NOT auth.doc_read(target) THEN RAISE EXCEPTION 'document not accessible' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.documents WHERE doc_id=target FOR UPDATE;
END $$;


--
-- Name: log_activity(uuid, uuid, integer, text, jsonb); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.log_activity(cid uuid, did uuid, v integer, kind text, info jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 IF auth.uid() IS NULL OR (cid IS NOT NULL AND NOT auth.case_read(cid))
 OR (did IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.documents WHERE doc_id=did AND case_id=cid AND auth.doc_read(doc_id))) THEN
  RAISE EXCEPTION 'activity access denied' USING ERRCODE='42501'; END IF;
 INSERT INTO public.activity_events(actor_id,principal,case_id,doc_id,version,action,details)
 VALUES(auth.uid(),'user',cid,did,v,kind,info);
END $$;


--
-- Name: login(text, text, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.login(address text, secret text, token text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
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


--
-- Name: logout(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.logout() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 DELETE FROM auth.sessions WHERE token_hash=encode(public.digest(coalesce(current_setting('lexledger.token',true),''),'sha256'),'hex')
$$;


--
-- Name: me(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.me() RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT jsonb_build_object('user_id',user_id,'email',email,'display_name',display_name,'role',role)
 FROM public.users WHERE user_id=auth.uid()
$$;


--
-- Name: ocr_jobs(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.ocr_jobs(target uuid) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('job_id',job_id,'version',version,'sha256',sha256,
 'state',CASE status WHEN 'succeeded' THEN 'completed' ELSE status END,'attempts',attempts,'language',language,
 'last_error',last_error,'completed_at',completed_at) ORDER BY version),'[]')
 FROM public.job_outbox WHERE doc_id=target AND job_type='ocr_analysis' AND auth.doc_read(target)
$$;


--
-- Name: party_link(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.party_link(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT coalesce(bool_or(created_by=auth.uid() OR auth.party_read(target)),false) FROM public.parties WHERE party_id=target
$$;


--
-- Name: party_read(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.party_read(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT EXISTS(SELECT 1 FROM public.case_party WHERE party_id=target AND auth.case_read(case_id))
$$;


--
-- Name: party_write(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.party_write(target uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT EXISTS(SELECT 1 FROM public.case_party WHERE party_id=target AND auth.case_write(case_id))
 AND NOT EXISTS(SELECT 1 FROM public.case_party WHERE party_id=target AND NOT auth.case_write(case_id))
$$;


--
-- Name: provision(text, text, text, text, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.provision(address text, person text, kind text, secret text, bar text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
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


--
-- Name: readable_cases(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.readable_cases() RETURNS SETOF uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT case_id FROM public.case_access WHERE user_id=(SELECT auth.uid())
$$;


--
-- Name: register_trained(text, uuid, integer, text, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.register_trained(key text, d uuid, v integer, m text, h text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ DECLARE source text; old_hash text; BEGIN
 IF NOT auth.doc_read(d) THEN RAISE EXCEPTION 'source denied' USING ERRCODE='42501'; END IF;
 SELECT sha256 INTO source FROM public.document_versions WHERE doc_id=d AND version=v;
 INSERT INTO public.trained_analysis_registry(analysis_key,doc_id,version,sha256,model_sha256,result_sha256) VALUES(key,d,v,source,m,h) ON CONFLICT DO NOTHING;
 SELECT result_sha256 INTO old_hash FROM public.trained_analysis_registry WHERE analysis_key=key AND doc_id=d AND version=v AND model_sha256=m;
 IF old_hash IS DISTINCT FROM h THEN RAISE EXCEPTION 'trained result immutable' USING ERRCODE='23514'; END IF;
END $$;


--
-- Name: register_upload(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.register_upload(id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE registered_doc uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended('vault:'||id::text,0));
 SELECT doc_id INTO registered_doc FROM vault.uploads WHERE upload_id=id AND state='registered';
 IF registered_doc IS NOT NULL AND NOT auth.doc_read(registered_doc) THEN
  RAISE EXCEPTION 'document access revoked' USING ERRCODE='42501'; END IF;
 RETURN auth.register_upload_internal(id);
END $$;


--
-- Name: register_upload_internal(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.register_upload_internal(id uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE u vault.uploads; d public.documents; cid uuid; did uuid; v integer; p jsonb; existing integer;
BEGIN
 SELECT * INTO u FROM vault.uploads WHERE upload_id=id FOR UPDATE;
 IF NOT FOUND OR u.actor_id IS DISTINCT FROM auth.uid() OR NOT auth.upload_allowed(u.payload) THEN
  RAISE EXCEPTION 'upload forbidden' USING ERRCODE='42501'; END IF;
 IF u.state='registered' THEN RETURN jsonb_build_object('case_id',u.case_id,'doc_id',u.doc_id,'version',u.version,'upload_id',id,'replayed',true); END IF;
 IF u.state<>'staging' THEN RAISE EXCEPTION 'upload is not staged' USING ERRCODE='23514'; END IF;
 p:=u.payload;
 IF p->>'doc_id' IS NOT NULL THEN
  SELECT * INTO d FROM public.documents WHERE doc_id=(p->>'doc_id')::uuid FOR UPDATE;
  did:=d.doc_id; cid:=d.case_id;
 ELSE
  IF p->>'case_id' IS NOT NULL THEN cid:=(p->>'case_id')::uuid;
  ELSE
   cid:=auth.create_case((p->'new_case'->>'court_id')::uuid,p->'new_case'->>'case_no',
     p->'new_case'->>'case_type',(p->'new_case'->>'filed_on')::date);
  END IF;
  INSERT INTO public.documents(case_id,title,doc_type,privilege_level)
  VALUES(cid,p->>'title',p->>'doc_type',p->>'privilege_level') RETURNING doc_id INTO did;
 END IF;
 SELECT coalesce(max(version),0) INTO existing FROM public.document_versions WHERE doc_id=did;
 IF p->>'expected_version' IS NOT NULL AND (p->>'expected_version')::integer<>existing THEN
  RAISE EXCEPTION 'version changed; refresh before uploading' USING ERRCODE='23514'; END IF;
 v:=existing+1;
 -- The existing AFTER INSERT trigger appends uploaded and creates the outbox atomically.
 INSERT INTO public.document_versions(doc_id,version,sha256,storage_key,byte_size,mime_type,uploaded_by)
 VALUES(did,v,u.sha256,'gridfs:'||id::text,u.byte_size,u.mime_type,auth.uid());
 INSERT INTO public.version_blobs(doc_id,version,gridfs_id,filename) VALUES(did,v,id,u.filename);
 UPDATE vault.uploads SET state='registered',case_id=cid,doc_id=did,version=v,updated_at=clock_timestamp() WHERE upload_id=id;
 RETURN jsonb_build_object('case_id',cid,'doc_id',did,'version',v,'upload_id',id,'replayed',false);
END $$;


--
-- Name: requeue_ocr(uuid, integer, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.requeue_ocr(target uuid, v integer, lang text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE j public.job_outbox; cid uuid; previous text;
BEGIN
 SELECT case_id INTO cid FROM public.documents WHERE doc_id=target;
 IF NOT auth.doc_read(target) OR NOT auth.case_write(cid) THEN RAISE EXCEPTION 'OCR retry access denied' USING ERRCODE='42501'; END IF;
 IF lang NOT IN ('eng','hin','kan','eng+hin+kan') THEN RAISE EXCEPTION 'unsupported language' USING ERRCODE='23514'; END IF;
 SELECT * INTO j FROM public.job_outbox WHERE doc_id=target AND version=v AND job_type='ocr_analysis' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'version job not found' USING ERRCODE='23503'; END IF;
 IF j.status='processing' AND j.lease_expires_at>clock_timestamp() THEN RAISE EXCEPTION 'job is processing' USING ERRCODE='23514'; END IF;
 IF j.status='processing' THEN UPDATE public.job_outbox SET status='failed' WHERE job_id=j.job_id; END IF;
 previous:=current_setting('lexledger.replay',true);
 PERFORM set_config('lexledger.replay','authorized',true);
 UPDATE public.job_outbox SET status='queued',attempts=0,language=lang,last_error=NULL,completed_at=NULL,
 lease_token=NULL,lease_expires_at=NULL,available_at=clock_timestamp() WHERE job_id=j.job_id;
 PERFORM set_config('lexledger.replay',coalesce(previous,''),true);
 PERFORM auth.log_activity(cid,target,v,'ocr.requeued',jsonb_build_object('job_id',j.job_id,'language',lang));
 RETURN j.job_id;
END $$;


--
-- Name: reschedule(uuid, date, date, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.reschedule(target uuid, new_date date, next_hearing date, reason text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE h public.hearings; id uuid;
BEGIN
 SELECT * INTO h FROM public.hearings WHERE hearing_id=target FOR UPDATE;
 IF NOT FOUND OR NOT auth.case_manage(h.case_id) THEN RAISE EXCEPTION 'case manager required' USING ERRCODE='42501'; END IF;
 INSERT INTO public.hearing_date_revisions(hearing_id,hearing_date,effective_at,origin,changed_by,review_reason)
 VALUES(target,new_date,clock_timestamp(),'manual',auth.uid(),reason) RETURNING revision_id INTO id;
 UPDATE public.hearings SET hearing_date=new_date,next_date=next_hearing WHERE hearing_id=target;
 RETURN id;
END $$;


--
-- Name: reserve_upload(uuid, text, jsonb, text, bigint, text, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.reserve_upload(id uuid, fp text, p jsonb, sha text, size bigint, mime text, name text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE registered_doc uuid;
BEGIN
 SELECT doc_id INTO registered_doc FROM vault.uploads WHERE upload_id=id AND state='registered';
 IF registered_doc IS NOT NULL AND NOT auth.doc_read(registered_doc) THEN
  RAISE EXCEPTION 'document access revoked' USING ERRCODE='42501'; END IF;
 RETURN auth.reserve_upload_internal(id,fp,p,sha,size,mime,name);
END $$;


--
-- Name: reserve_upload_internal(uuid, text, jsonb, text, bigint, text, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.reserve_upload_internal(id uuid, fp text, p jsonb, sha text, size bigint, mime text, name text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE u vault.uploads;
BEGIN
 IF NOT auth.upload_allowed(p) THEN RAISE EXCEPTION 'upload forbidden' USING ERRCODE='42501'; END IF;
 SELECT * INTO u FROM vault.uploads WHERE upload_id=id FOR UPDATE;
 IF FOUND THEN
  IF u.actor_id IS DISTINCT FROM auth.uid() OR u.fingerprint<>fp THEN
   RAISE EXCEPTION 'idempotency key belongs to another operation' USING ERRCODE='23514'; END IF;
  IF u.state<>'registered' THEN UPDATE vault.uploads SET state='staging',updated_at=clock_timestamp() WHERE upload_id=id; END IF;
 ELSE
  INSERT INTO vault.uploads(upload_id,actor_id,fingerprint,payload,sha256,byte_size,mime_type,filename)
  VALUES(id,auth.uid(),fp,p,sha,size,mime,name) RETURNING * INTO u;
 END IF;
 RETURN jsonb_build_object('state',u.state,'case_id',u.case_id,'doc_id',u.doc_id,'version',u.version,'upload_id',id);
END $$;


--
-- Name: review_fact(uuid, text, text, uuid, uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.review_fact(id uuid, decision text, reason text, target uuid, expected uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE f public.pending_facts; advocate uuid; current_revision uuid; result_revision uuid; statute uuid;
BEGIN
 SELECT * INTO f FROM public.pending_facts WHERE fact_id=id FOR UPDATE;
 IF NOT FOUND OR f.analysis_key IS NULL OR NOT auth.doc_read(f.doc_id) OR NOT auth.can_review(f.case_id) THEN
  RAISE EXCEPTION 'assigned advocate and source access required' USING ERRCODE='42501'; END IF;
 IF decision NOT IN ('approved','rejected') OR reason IS NULL OR length(trim(reason))=0 THEN RAISE EXCEPTION 'review decision/reason required' USING ERRCODE='23514'; END IF;
 IF f.status<>'pending' THEN
  IF f.status<>decision OR (f.fact_type='hearing' AND decision='approved' AND target IS DISTINCT FROM f.target_hearing_id) THEN
   RAISE EXCEPTION 'fact already reviewed' USING ERRCODE='23514'; END IF;
  SELECT revision_id INTO result_revision FROM public.hearing_date_revisions WHERE pending_fact_id=id;
  RETURN jsonb_build_object('fact_id',id,'status',f.status,'revision_id',result_revision,'replayed',true);
 END IF;
 SELECT advocate_id INTO advocate FROM public.advocates WHERE user_id=auth.uid();
 IF decision='approved' AND f.fact_type='hearing' THEN
  IF target IS NULL OR NOT EXISTS(SELECT 1 FROM public.hearings WHERE hearing_id=target AND case_id=f.case_id) THEN
   RAISE EXCEPTION 'choose target hearing' USING ERRCODE='23514'; END IF;
  PERFORM 1 FROM public.hearings WHERE hearing_id=target FOR UPDATE;
  SELECT revision_id INTO current_revision FROM public.hearing_date_revisions WHERE hearing_id=target ORDER BY recorded_at DESC LIMIT 1;
  IF expected IS DISTINCT FROM current_revision THEN RAISE EXCEPTION 'official date changed; refresh review' USING ERRCODE='23514'; END IF;
  UPDATE public.pending_facts SET status=decision,reviewed_by=advocate,reviewed_at=clock_timestamp(),review_reason=reason,
   target_hearing_id=target,proposed_hearing_date=(proposed_value->>'hearing_date')::date,hearing_effective_at=clock_timestamp() WHERE fact_id=id;
 ELSIF decision='approved' AND f.fact_type='statute' THEN
  INSERT INTO public.statutes(act_name,section) VALUES(f.proposed_value->>'act_name',f.proposed_value->>'section') ON CONFLICT DO NOTHING;
  SELECT statute_id INTO statute FROM public.statutes WHERE act_name=f.proposed_value->>'act_name' AND section=f.proposed_value->>'section';
  INSERT INTO public.case_statute(case_id,statute_id) VALUES(f.case_id,statute) ON CONFLICT DO NOTHING;
  UPDATE public.pending_facts SET status=decision,reviewed_by=advocate,reviewed_at=clock_timestamp(),review_reason=reason WHERE fact_id=id;
 ELSE
  UPDATE public.pending_facts SET status=decision,reviewed_by=advocate,reviewed_at=clock_timestamp(),review_reason=reason WHERE fact_id=id;
 END IF;
 SELECT revision_id INTO result_revision FROM public.hearing_date_revisions WHERE pending_fact_id=id;
 PERFORM auth.log_activity(f.case_id,f.doc_id,f.version,'fact.'||decision,jsonb_build_object('fact_id',id,'revision_id',result_revision));
 RETURN jsonb_build_object('fact_id',id,'status',decision,'revision_id',result_revision,'replayed',false);
END $$;


--
-- Name: save_report(uuid, uuid, text); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.save_report(id uuid, target uuid, body text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 PERFORM auth.lock_document(target);
 INSERT INTO public.integrity_reports(report_id,doc_id,generated_by,report_body) VALUES(id,target,auth.uid(),body);
END $$;


--
-- Name: uid(); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.uid() RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT user_id FROM auth.sessions WHERE token_hash=encode(public.digest(
 coalesce(current_setting('lexledger.token',true),''),'sha256'),'hex') AND expires_at>statement_timestamp()
$$;


--
-- Name: upload_allowed(jsonb); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.upload_allowed(p jsonb) RETURNS boolean
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE d public.documents; kind text;
BEGIN
 IF auth.uid() IS NULL THEN RETURN false; END IF;
 IF p->>'doc_id' IS NOT NULL THEN
  SELECT * INTO d FROM public.documents WHERE doc_id=(p->>'doc_id')::uuid;
  RETURN FOUND AND auth.case_write(d.case_id) AND auth.doc_read(d.doc_id);
 END IF;
 kind:=p->>'privilege_level';
 IF kind IS NULL OR kind NOT IN ('standard','confidential','privileged') THEN RETURN false; END IF;
 IF kind='privileged' AND auth.app_role() NOT IN ('admin','advocate') THEN RETURN false; END IF;
 IF p->>'case_id' IS NOT NULL THEN RETURN auth.case_write((p->>'case_id')::uuid); END IF;
 RETURN p->'new_case' IS NOT NULL AND auth.app_role() IN ('admin','advocate');
END $$;


--
-- Name: upload_status(uuid); Type: FUNCTION; Schema: auth; Owner: -
--

CREATE FUNCTION auth.upload_status(id uuid) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT state FROM vault.uploads WHERE upload_id=id AND actor_id=auth.uid()
$$;


--
-- Name: audit_ack(uuid, text); Type: FUNCTION; Schema: ocr; Owner: -
--

CREATE FUNCTION ocr.audit_ack(id uuid, sha text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 INSERT INTO ocr.audit_deliveries(event_id,body_sha256) VALUES(id,sha) ON CONFLICT DO NOTHING
$$;


--
-- Name: audit_pending(); Type: FUNCTION; Schema: ocr; Owner: -
--

CREATE FUNCTION ocr.audit_pending() RETURNS SETOF jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
 SELECT to_jsonb(a) FROM public.activity_events a LEFT JOIN ocr.audit_deliveries d USING(event_id)
 WHERE d.event_id IS NULL ORDER BY a.recorded_at LIMIT 100
$$;


--
-- Name: claim(uuid); Type: FUNCTION; Schema: ocr; Owner: -
--

CREATE FUNCTION ocr.claim(target uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE j public.job_outbox; b public.version_blobs; v public.document_versions; cid uuid;
BEGIN
 UPDATE public.job_outbox SET status='failed',last_error='Worker lease expired',available_at=clock_timestamp()
 WHERE status='processing' AND lease_expires_at<clock_timestamp() AND (target IS NULL OR job_id=target);
 UPDATE public.job_outbox SET status='queued' WHERE status='failed' AND attempts<3 AND available_at<=clock_timestamp()
 AND job_type='ocr_analysis' AND (target IS NULL OR job_id=target);
 SELECT * INTO j FROM public.job_outbox WHERE status='queued' AND job_type='ocr_analysis'
 AND available_at<=clock_timestamp() AND (target IS NULL OR job_id=target)
 ORDER BY available_at,job_id FOR UPDATE SKIP LOCKED LIMIT 1;
 IF NOT FOUND THEN RETURN NULL; END IF;
 UPDATE public.job_outbox SET status='processing',attempts=attempts+1,locked_at=clock_timestamp(),
 lease_token=gen_random_uuid(),lease_expires_at=clock_timestamp()+interval '10 minutes'
 WHERE job_id=j.job_id RETURNING * INTO j;
 SELECT * INTO v FROM public.document_versions WHERE doc_id=j.doc_id AND version=j.version;
 SELECT * INTO b FROM public.version_blobs WHERE doc_id=j.doc_id AND version=j.version;
 SELECT case_id INTO cid FROM public.documents WHERE doc_id=j.doc_id;
 INSERT INTO public.activity_events(principal,case_id,doc_id,version,action,details)
 VALUES('worker',cid,j.doc_id,j.version,'ocr.claimed',jsonb_build_object('job_id',j.job_id,'attempt',j.attempts));
 RETURN to_jsonb(j)||jsonb_build_object('gridfs_id',b.gridfs_id,'mime_type',v.mime_type,'byte_size',v.byte_size,
 'upload_seal',(SELECT details FROM public.custody_events WHERE doc_id=j.doc_id AND version=j.version AND action='uploaded' ORDER BY sequence_no LIMIT 1));
END $$;


--
-- Name: claim_case(uuid); Type: FUNCTION; Schema: ocr; Owner: -
--

CREATE FUNCTION ocr.claim_case(target uuid) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ DECLARE id uuid; BEGIN
 SELECT j.job_id INTO id FROM public.job_outbox j JOIN public.documents d USING(doc_id)
 WHERE d.case_id=target AND j.job_type='ocr_analysis' AND j.available_at<=clock_timestamp()
 AND (j.status='queued' OR (j.status='failed' AND j.attempts<3) OR (j.status='processing' AND j.lease_expires_at<clock_timestamp()))
 ORDER BY j.available_at,j.job_id LIMIT 1;
 IF id IS NULL THEN RETURN NULL; END IF;
 RETURN ocr.claim(id);
END $$;


--
-- Name: fail(uuid, uuid, text); Type: FUNCTION; Schema: ocr; Owner: -
--

CREATE FUNCTION ocr.fail(id uuid, token uuid, message text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE j public.job_outbox; cid uuid;
BEGIN
 UPDATE public.job_outbox SET status='failed',last_error=left(message,300),available_at=clock_timestamp()+interval '30 seconds',lease_expires_at=NULL
 WHERE job_id=id AND lease_token=token AND status='processing' RETURNING * INTO j;
 IF FOUND THEN
  SELECT case_id INTO cid FROM public.documents WHERE doc_id=j.doc_id;
  INSERT INTO public.activity_events(principal,case_id,doc_id,version,action,details)
  VALUES('worker',cid,j.doc_id,j.version,'ocr.failed',jsonb_build_object('job_id',id,'error',left(message,300)));
 END IF;
END $$;


--
-- Name: finish(uuid, uuid, text, text, jsonb); Type: FUNCTION; Schema: ocr; Owner: -
--

CREATE FUNCTION ocr.finish(id uuid, token uuid, key text, result_hash text, p jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
DECLARE j public.job_outbox; cid uuid; source uuid; candidate jsonb; old_hash text; inserted integer; uploader uuid;
BEGIN
 SELECT * INTO j FROM public.job_outbox WHERE job_id=id FOR UPDATE;
 IF NOT FOUND OR j.status<>'processing' OR j.lease_token IS DISTINCT FROM token OR j.lease_expires_at<clock_timestamp() THEN
  RAISE EXCEPTION 'worker lease lost' USING ERRCODE='23514'; END IF;
 IF (p->>'doc_id',p->>'version',p->>'sha256',p->>'language') IS DISTINCT FROM
 (j.doc_id::text,j.version::text,j.sha256,j.language) THEN RAISE EXCEPTION 'analysis source mismatch' USING ERRCODE='23514'; END IF;
 SELECT case_id INTO cid FROM public.documents WHERE doc_id=j.doc_id;
 SELECT entry_id INTO source FROM public.custody_events WHERE doc_id=j.doc_id AND version=j.version AND action='uploaded' ORDER BY sequence_no LIMIT 1;
 INSERT INTO public.analysis_results(analysis_key,doc_id,version,sha256,pipeline_version,language,result_sha256,job_id)
 VALUES(key,j.doc_id,j.version,j.sha256,p->>'pipeline_version',j.language,result_hash,id) ON CONFLICT DO NOTHING;
 GET DIAGNOSTICS inserted=ROW_COUNT;
 IF inserted=1 THEN
  SELECT uploaded_by INTO uploader FROM public.document_versions WHERE doc_id=j.doc_id AND version=j.version;
  INSERT INTO public.custody_events(doc_id,version,action,actor_id,details)
  VALUES(j.doc_id,j.version,'annotated',uploader,jsonb_build_object('resource','ocr_analysis','principal','system_worker',
   'on_behalf_of_uploader',uploader,'analysis_key',key,'sha256',j.sha256));
 END IF;

 SELECT result_sha256 INTO old_hash FROM public.analysis_results WHERE analysis_key=key;
 IF old_hash IS DISTINCT FROM result_hash THEN RAISE EXCEPTION 'analysis is immutable; change pipeline version to reprocess' USING ERRCODE='23514'; END IF;
 FOR candidate IN SELECT * FROM jsonb_array_elements(p->'candidates') LOOP
  INSERT INTO public.pending_facts(case_id,doc_id,version,sha256,fact_type,proposed_value,confidence,source_page,source_entry_id,
   model_version,analysis_key,candidate_key,extraction_method,source_excerpt,confidence_available)
  VALUES(cid,j.doc_id,j.version,j.sha256,candidate->>'fact_type',candidate->'value',coalesce((candidate->>'confidence')::numeric,0),
   (candidate->>'page')::integer,source,p->>'pipeline_version',key,candidate->>'key',candidate->>'method',candidate->>'excerpt',
   candidate->>'confidence' IS NOT NULL) ON CONFLICT DO NOTHING;
 END LOOP;
 UPDATE public.job_outbox SET status='succeeded',completed_at=clock_timestamp(),lease_expires_at=NULL,last_error=NULL WHERE job_id=id;
 INSERT INTO public.activity_events(principal,case_id,doc_id,version,action,details)
 VALUES('worker',cid,j.doc_id,j.version,'ocr.completed',jsonb_build_object('job_id',id,'analysis_key',key));
END $$;


--
-- Name: heartbeat(uuid, uuid); Type: FUNCTION; Schema: ocr; Owner: -
--

CREATE FUNCTION ocr.heartbeat(id uuid, token uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 UPDATE public.job_outbox SET lease_expires_at=clock_timestamp()+interval '10 minutes'
 WHERE job_id=id AND lease_token=token AND status='processing' AND lease_expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'worker lease lost' USING ERRCODE='23514'; END IF;
END $$;


--
-- Name: chain_custody(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.chain_custody() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE last_sequence bigint; last_hash text;
BEGIN
 -- One serialization lock per logical document, shared by all versions/actions.
 PERFORM 1 FROM documents WHERE doc_id=NEW.doc_id FOR UPDATE;
 SELECT sequence_no,entry_hash INTO last_sequence,last_hash FROM custody_events
   WHERE doc_id=NEW.doc_id ORDER BY sequence_no DESC LIMIT 1;
 NEW.sequence_no := coalesce(last_sequence,0)+1;
 NEW.prev_hash := coalesce(last_hash,repeat('0',64));
 NEW.ts := clock_timestamp();
 NEW.entry_hash := custody_hash(NEW);
 RETURN NEW;
END $$;


--
-- Name: check_payment(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_payment() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE inv invoices; paid numeric;
BEGIN
 SELECT * INTO inv FROM invoices WHERE invoice_id=NEW.invoice_id FOR UPDATE;
 IF NOT FOUND THEN RETURN NEW; END IF; -- FK supplies missing-invoice error.
 SELECT coalesce(sum(amount),0) INTO paid FROM payments WHERE invoice_id=NEW.invoice_id;
 IF inv.status <> 'issued' OR paid + NEW.amount > inv.amount OR NEW.paid_on < inv.issued_on THEN
   RAISE EXCEPTION 'payment requires issued invoice, valid date and remaining balance' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: custody_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.custody_events (
    entry_id uuid DEFAULT gen_random_uuid() NOT NULL,
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sequence_no bigint NOT NULL,
    action text NOT NULL,
    actor_id uuid NOT NULL,
    ts timestamp with time zone NOT NULL,
    details jsonb DEFAULT '{}'::jsonb NOT NULL,
    prev_hash text NOT NULL,
    entry_hash text NOT NULL,
    CONSTRAINT custody_events_action_check CHECK ((action = ANY (ARRAY['uploaded'::text, 'viewed'::text, 'downloaded'::text, 'verified'::text, 'annotated'::text]))),
    CONSTRAINT custody_events_details_check CHECK ((jsonb_typeof(details) = 'object'::text)),
    CONSTRAINT custody_events_entry_hash_check CHECK ((entry_hash ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT custody_events_prev_hash_check CHECK ((prev_hash ~ '^[0-9a-f]{64}$'::text))
);


--
-- Name: custody_hash(public.custody_events); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.custody_hash(e public.custody_events) RETURNS text
    LANGUAGE sql IMMUTABLE STRICT
    AS $$
 SELECT encode(digest(convert_to(jsonb_build_object(
   'entry_id',e.entry_id,'doc_id',e.doc_id,'version',e.version,'sequence_no',e.sequence_no,
   'action',e.action,'actor_id',e.actor_id,'ts',to_char(e.ts AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
   'details',e.details,'prev_hash',e.prev_hash)::text,'UTF8'),'sha256'),'hex')
$$;


--
-- Name: enforce_transition(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enforce_transition() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE initial_status text; allowed boolean;
BEGIN
 initial_status := CASE TG_TABLE_NAME WHEN 'cases' THEN 'filed' WHEN 'tasks' THEN 'todo'
   WHEN 'invoices' THEN 'draft' WHEN 'pending_facts' THEN 'pending' WHEN 'job_outbox' THEN 'queued' END;
 IF TG_OP = 'INSERT' THEN
   IF NEW.status <> initial_status THEN RAISE EXCEPTION 'invalid initial status on %', TG_TABLE_NAME USING ERRCODE='23514'; END IF;
   RETURN NEW;
 END IF;
 IF NEW.status = OLD.status THEN RETURN NEW; END IF;
 IF TG_TABLE_NAME='job_outbox' AND OLD.status='succeeded' AND NEW.status='queued'
 AND current_setting('lexledger.replay',true)='authorized' THEN RETURN NEW; END IF;
 allowed := CASE TG_TABLE_NAME
 WHEN 'cases' THEN (OLD.status,NEW.status) IN (('filed','active'),('filed','closed'),('active','stayed'),('active','closed'),('stayed','active'),('stayed','closed'))
 WHEN 'tasks' THEN (OLD.status,NEW.status) IN (('todo','in_progress'),('todo','cancelled'),('in_progress','done'),('in_progress','cancelled'))
 WHEN 'invoices' THEN (OLD.status,NEW.status) IN (('draft','issued'),('draft','void'),('issued','void'))
 WHEN 'pending_facts' THEN (OLD.status,NEW.status) IN (('pending','approved'),('pending','rejected'))
 WHEN 'job_outbox' THEN (OLD.status,NEW.status) IN (('queued','processing'),('processing','succeeded'),('processing','failed'),('failed','queued'))
 ELSE false END;
 IF NOT allowed THEN RAISE EXCEPTION 'invalid % transition: % -> %',TG_TABLE_NAME,OLD.status,NEW.status USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;


--
-- Name: guard_hearing_fact(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_hearing_fact() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE retarget boolean:=false;
BEGIN
 IF TG_OP='DELETE' THEN
  IF OLD.target_hearing_id IS NOT NULL OR OLD.analysis_key IS NOT NULL THEN RAISE EXCEPTION 'correction proposals retained' USING ERRCODE='23514'; END IF;
  RETURN OLD;
 END IF;
 IF TG_OP='UPDATE' THEN
  IF OLD.analysis_key IS NOT NULL THEN
   IF OLD.status<>'pending' OR (to_jsonb(NEW)-ARRAY['status','reviewed_by','reviewed_at','review_reason','target_hearing_id','proposed_hearing_date','hearing_effective_at','hearing_base_revision_id'])
    IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['status','reviewed_by','reviewed_at','review_reason','target_hearing_id','proposed_hearing_date','hearing_effective_at','hearing_base_revision_id']) THEN
    RAISE EXCEPTION 'analysis source and completed reviews immutable' USING ERRCODE='23514'; END IF;
  END IF;
  IF OLD.target_hearing_id IS NOT NULL THEN
   IF OLD.status<>'pending' OR (to_jsonb(NEW)-ARRAY['status','reviewed_by','reviewed_at','review_reason']) IS DISTINCT FROM
    (to_jsonb(OLD)-ARRAY['status','reviewed_by','reviewed_at','review_reason']) THEN
    RAISE EXCEPTION 'correction evidence immutable' USING ERRCODE='23514'; END IF;
  ELSIF NEW.target_hearing_id IS NOT NULL THEN
   retarget:=OLD.analysis_key IS NOT NULL AND NEW.status='approved' AND auth.can_review(OLD.case_id);
   IF NOT retarget THEN RAISE EXCEPTION 'target hearing requires authorized review' USING ERRCODE='23514'; END IF;
  END IF;
 END IF;
 IF NEW.target_hearing_id IS NOT NULL THEN
  IF TG_OP='INSERT' OR retarget THEN
   PERFORM 1 FROM hearings WHERE hearing_id=NEW.target_hearing_id FOR UPDATE;
   SELECT revision_id INTO NEW.hearing_base_revision_id FROM hearing_date_revisions WHERE hearing_id=NEW.target_hearing_id ORDER BY recorded_at DESC LIMIT 1;
   IF TG_OP='INSERT' THEN NEW.recorded_at:=clock_timestamp(); END IF;
  END IF;
  IF TG_OP='UPDATE' AND NEW.status IS DISTINCT FROM OLD.status THEN NEW.reviewed_at:=clock_timestamp(); END IF;
 END IF;
 RETURN NEW;
END $$;


--
-- Name: guard_official_hearing(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_official_hearing() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE official date;
BEGIN
 IF (NEW.hearing_id,NEW.case_id) IS DISTINCT FROM (OLD.hearing_id,OLD.case_id) THEN
  RAISE EXCEPTION 'hearing identity and case are stable' USING ERRCODE='23514';
 END IF;
 IF NEW.hearing_date IS DISTINCT FROM OLD.hearing_date THEN
  SELECT hearing_date INTO official FROM hearing_date_revisions
   WHERE hearing_id=OLD.hearing_id ORDER BY recorded_at DESC LIMIT 1;
  IF NEW.hearing_date IS DISTINCT FROM official THEN
   RAISE EXCEPTION 'hearing date changes require an approved evidence revision' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $$;


--
-- Name: guard_party_link(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_party_link() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 IF current_user='lexledger_runtime' AND NOT auth.party_link(NEW.party_id) THEN
  RAISE EXCEPTION 'cannot link a party from an inaccessible case' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END $$;


--
-- Name: hearing_date_revisions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.hearing_date_revisions (
    revision_id uuid DEFAULT gen_random_uuid() NOT NULL,
    hearing_id uuid NOT NULL,
    hearing_date date NOT NULL,
    effective_at timestamp with time zone NOT NULL,
    recorded_at timestamp with time zone NOT NULL,
    origin text NOT NULL,
    supersedes_revision_id uuid,
    pending_fact_id uuid,
    doc_id uuid,
    version integer,
    sha256 text,
    source_page integer,
    source_entry_id uuid,
    reviewed_by uuid,
    reviewed_at timestamp with time zone,
    review_reason text NOT NULL,
    changed_by uuid,
    CONSTRAINT hearing_date_revisions_check CHECK ((isfinite(recorded_at) AND isfinite(hearing_date))),
    CONSTRAINT hearing_date_revisions_review_reason_check CHECK ((length(TRIM(BOTH FROM review_reason)) > 0)),
    CONSTRAINT hearing_date_revisions_source_page_check CHECK ((source_page > 0)),
    CONSTRAINT hearing_revision_origin CHECK ((((origin = 'baseline'::text) AND (supersedes_revision_id IS NULL) AND (effective_at = '-infinity'::timestamp with time zone) AND (pending_fact_id IS NULL) AND (doc_id IS NULL) AND (version IS NULL) AND (sha256 IS NULL) AND (source_page IS NULL) AND (source_entry_id IS NULL) AND (reviewed_by IS NULL) AND (reviewed_at IS NULL) AND (changed_by IS NULL)) OR ((origin = 'approved'::text) AND (supersedes_revision_id IS NOT NULL) AND isfinite(effective_at) AND (pending_fact_id IS NOT NULL) AND (doc_id IS NOT NULL) AND (version IS NOT NULL) AND (sha256 IS NOT NULL) AND (source_page IS NOT NULL) AND (source_entry_id IS NOT NULL) AND (reviewed_by IS NOT NULL) AND (changed_by IS NULL) AND (reviewed_at IS NOT NULL) AND isfinite(reviewed_at) AND (effective_at <= reviewed_at) AND (reviewed_at <= recorded_at)) OR ((origin = 'manual'::text) AND (supersedes_revision_id IS NOT NULL) AND isfinite(effective_at) AND (pending_fact_id IS NULL) AND (doc_id IS NULL) AND (version IS NULL) AND (sha256 IS NULL) AND (source_page IS NULL) AND (source_entry_id IS NULL) AND (reviewed_by IS NULL) AND (changed_by IS NOT NULL) AND (reviewed_at IS NOT NULL) AND (effective_at <= reviewed_at) AND (reviewed_at <= recorded_at))))
);


--
-- Name: hearing_date_as_of(uuid, timestamp with time zone, timestamp with time zone); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.hearing_date_as_of(target uuid, effective_time timestamp with time zone, known_time timestamp with time zone) RETURNS SETOF public.hearing_date_revisions
    LANGUAGE sql STABLE
    AS $$
 SELECT r.* FROM hearing_date_revisions r
 WHERE r.hearing_id=target AND r.effective_at<=effective_time AND r.recorded_at<=known_time
 ORDER BY r.effective_at DESC,r.recorded_at DESC LIMIT 1
$$;


--
-- Name: hearing_initial_revision(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.hearing_initial_revision() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$
BEGIN
 INSERT INTO hearing_date_revisions(hearing_id,hearing_date,effective_at,origin,review_reason)
 VALUES (NEW.hearing_id,NEW.hearing_date,'-infinity','baseline','Initial hearing value; no approved correction yet');
 RETURN NEW;
END $$;


--
-- Name: prepare_hearing_revision(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prepare_hearing_revision() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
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


--
-- Name: protect_invoice(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_invoice() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
 IF OLD.status <> 'draft' AND (NEW.amount,NEW.case_id,NEW.currency,NEW.issued_on,NEW.invoice_no) IS DISTINCT FROM
                             (OLD.amount,OLD.case_id,OLD.currency,OLD.issued_on,OLD.invoice_no) THEN
   RAISE EXCEPTION 'issued invoice identity and amount are immutable' USING ERRCODE='23514';
 END IF;
 IF NEW.status='void' AND EXISTS (SELECT 1 FROM payments WHERE invoice_id=OLD.invoice_id) THEN
   RAISE EXCEPTION 'cannot void paid invoice' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;


--
-- Name: record_hearing_approval(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_hearing_approval() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
 IF NEW.target_hearing_id IS NOT NULL AND OLD.status='pending' AND NEW.status='approved' THEN
  INSERT INTO hearing_date_revisions(hearing_id,hearing_date,effective_at,origin,pending_fact_id,
    doc_id,version,sha256,source_page,source_entry_id,reviewed_by,reviewed_at,review_reason)
  VALUES (NEW.target_hearing_id,NEW.proposed_hearing_date,NEW.hearing_effective_at,'approved',NEW.fact_id,
    NEW.doc_id,NEW.version,NEW.sha256,NEW.source_page,NEW.source_entry_id,NEW.reviewed_by,NEW.reviewed_at,NEW.review_reason);
  UPDATE hearings SET hearing_date=NEW.proposed_hearing_date WHERE hearing_id=NEW.target_hearing_id;
 END IF;
 RETURN NEW;
END $$;


--
-- Name: refresh_task_alert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refresh_task_alert() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $$ BEGIN
 INSERT INTO public.task_alerts(task_id,case_id,title,due_date,status)
 VALUES(NEW.task_id,NEW.case_id,NEW.title,NEW.due_date,NEW.status)
 ON CONFLICT(task_id) DO UPDATE SET title=EXCLUDED.title,due_date=EXCLUDED.due_date,status=EXCLUDED.status,case_id=EXCLUDED.case_id;
 RETURN NEW;
END $$;


--
-- Name: register_version(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.register_version() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE latest integer;
BEGIN
 PERFORM 1 FROM documents WHERE doc_id=NEW.doc_id FOR UPDATE;
 SELECT coalesce(max(version),0) INTO latest FROM document_versions WHERE doc_id=NEW.doc_id;
 IF NEW.version <> latest+1 THEN RAISE EXCEPTION 'versions must be contiguous starting at 1' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;


--
-- Name: reject_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reject_mutation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN RAISE EXCEPTION '% is append-only', TG_TABLE_NAME USING ERRCODE='23514'; END $$;


--
-- Name: verify_custody(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.verify_custody(target uuid) RETURNS boolean
    LANGUAGE sql STABLE
    AS $$
 SELECT count(*) > 0 AND bool_and(s.expected_sequence=e.sequence_no AND s.expected_previous=e.prev_hash AND e.entry_hash=custody_hash(e))
 FROM (SELECT c.*,row_number() OVER (ORDER BY sequence_no) expected_sequence,
 coalesce(lag(entry_hash) OVER (ORDER BY sequence_no),repeat('0',64)) expected_previous
 FROM custody_events c WHERE doc_id=target) s
 JOIN custody_events e USING(entry_id)
$$;


--
-- Name: version_side_effects(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.version_side_effects() RETURNS trigger
    LANGUAGE plpgsql
    AS $$ BEGIN
 INSERT INTO custody_events(doc_id,version,action,actor_id,details)
 VALUES(NEW.doc_id,NEW.version,'uploaded',NEW.uploaded_by,
 jsonb_build_object('sha256',NEW.sha256,'byte_size',NEW.byte_size,'storage_key',NEW.storage_key));
 INSERT INTO job_outbox(doc_id,version,sha256,job_type) VALUES(NEW.doc_id,NEW.version,NEW.sha256,'ocr_analysis');
 RETURN NEW;
END $$;


--
-- Name: login_attempts; Type: TABLE; Schema: auth; Owner: -
--

CREATE TABLE auth.login_attempts (
    email text NOT NULL,
    failures integer DEFAULT 0 NOT NULL,
    window_start timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: sessions; Type: TABLE; Schema: auth; Owner: -
--

CREATE TABLE auth.sessions (
    token_hash text NOT NULL,
    user_id uuid NOT NULL,
    expires_at timestamp with time zone DEFAULT (now() + '08:00:00'::interval) NOT NULL
);


--
-- Name: audit_deliveries; Type: TABLE; Schema: ocr; Owner: -
--

CREATE TABLE ocr.audit_deliveries (
    event_id uuid NOT NULL,
    body_sha256 text NOT NULL,
    delivered_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


--
-- Name: activity_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.activity_events (
    event_id uuid DEFAULT gen_random_uuid() NOT NULL,
    actor_id uuid,
    principal text NOT NULL,
    case_id uuid,
    doc_id uuid,
    version integer,
    action text NOT NULL,
    details jsonb DEFAULT '{}'::jsonb NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT activity_events_principal_check CHECK ((principal = ANY (ARRAY['user'::text, 'worker'::text, 'reconciler'::text])))
);


--
-- Name: case_advocate; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_advocate (
    case_id uuid NOT NULL,
    advocate_id uuid NOT NULL,
    role text NOT NULL,
    valid_from date NOT NULL,
    valid_to date,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT case_advocate_check CHECK (((valid_to IS NULL) OR (valid_to > valid_from))),
    CONSTRAINT case_advocate_role_check CHECK ((length(TRIM(BOTH FROM role)) > 0))
);


--
-- Name: cases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cases (
    case_id uuid DEFAULT gen_random_uuid() NOT NULL,
    court_id uuid NOT NULL,
    case_no text NOT NULL,
    case_type text NOT NULL,
    status text DEFAULT 'filed'::text NOT NULL,
    filed_on date NOT NULL,
    closed_on date,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT cases_case_no_check CHECK ((length(TRIM(BOTH FROM case_no)) > 0)),
    CONSTRAINT cases_check CHECK (((status = 'closed'::text) = (closed_on IS NOT NULL))),
    CONSTRAINT cases_check1 CHECK (((closed_on IS NULL) OR (closed_on >= filed_on))),
    CONSTRAINT cases_status_check CHECK ((status = ANY (ARRAY['filed'::text, 'active'::text, 'stayed'::text, 'closed'::text])))
);


--
-- Name: tasks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tasks (
    task_id uuid DEFAULT gen_random_uuid() NOT NULL,
    case_id uuid NOT NULL,
    assigned_to uuid,
    title text NOT NULL,
    due_date date NOT NULL,
    status text DEFAULT 'todo'::text NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT tasks_status_check CHECK ((status = ANY (ARRAY['todo'::text, 'in_progress'::text, 'done'::text, 'cancelled'::text])))
);


--
-- Name: advocate_workload; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.advocate_workload WITH (security_invoker='true') AS
 SELECT a.advocate_id,
    a.case_id,
    c.case_no,
    a.role,
    a.valid_from,
    a.valid_to,
    ( SELECT count(*) AS count
           FROM public.tasks t
          WHERE ((t.case_id = a.case_id) AND (t.status <> ALL (ARRAY['done'::text, 'cancelled'::text])))) AS open_tasks
   FROM (public.case_advocate a
     JOIN public.cases c USING (case_id))
  WHERE ((c.status <> 'closed'::text) AND (a.valid_from <= CURRENT_DATE) AND ((a.valid_to IS NULL) OR (a.valid_to > CURRENT_DATE)));


--
-- Name: advocates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.advocates (
    advocate_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    bar_council_no text NOT NULL,
    CONSTRAINT advocates_bar_council_no_check CHECK ((length(TRIM(BOTH FROM bar_council_no)) > 0))
);


--
-- Name: alembic_version; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.alembic_version (
    version_num character varying(32) NOT NULL
);


--
-- Name: analysis_results; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.analysis_results (
    analysis_key text NOT NULL,
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sha256 text NOT NULL,
    pipeline_version text NOT NULL,
    language text NOT NULL,
    result_sha256 text NOT NULL,
    job_id uuid NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT analysis_results_result_sha256_check CHECK ((result_sha256 ~ '^[0-9a-f]{64}$'::text))
);


--
-- Name: case_access; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_access (
    case_id uuid NOT NULL,
    user_id uuid NOT NULL,
    access_level text NOT NULL,
    granted_by uuid NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT case_access_access_level_check CHECK ((access_level = ANY (ARRAY['read'::text, 'write'::text, 'manage'::text])))
);


--
-- Name: case_party; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_party (
    case_id uuid NOT NULL,
    party_id uuid NOT NULL,
    role text NOT NULL,
    valid_from date NOT NULL,
    valid_to date,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT case_party_check CHECK (((valid_to IS NULL) OR (valid_to > valid_from))),
    CONSTRAINT case_party_role_check CHECK ((length(TRIM(BOTH FROM role)) > 0))
);


--
-- Name: case_statute; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_statute (
    case_id uuid NOT NULL,
    statute_id uuid NOT NULL
);


--
-- Name: hearings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.hearings (
    hearing_id uuid DEFAULT gen_random_uuid() NOT NULL,
    case_id uuid NOT NULL,
    hearing_date date NOT NULL,
    judge text NOT NULL,
    outcome text,
    next_date date,
    delay_days integer GENERATED ALWAYS AS ((next_date - hearing_date)) STORED,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT hearings_check CHECK (((next_date IS NULL) OR (next_date >= hearing_date)))
);


--
-- Name: cause_list; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.cause_list WITH (security_invoker='true') AS
 SELECT h.hearing_id,
    h.case_id,
    h.hearing_date,
    h.judge,
    h.outcome,
    h.next_date,
    h.delay_days,
    h.recorded_at,
    c.case_no,
    c.court_id
   FROM (public.hearings h
     JOIN public.cases c USING (case_id))
  WHERE (c.status <> 'closed'::text);


--
-- Name: courts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.courts (
    court_id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    level text NOT NULL,
    city text NOT NULL
);


--
-- Name: task_alerts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.task_alerts (
    task_id uuid NOT NULL,
    case_id uuid NOT NULL,
    title text NOT NULL,
    due_date date NOT NULL,
    status text NOT NULL
);


--
-- Name: deadline_alerts; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.deadline_alerts WITH (security_invoker='true') AS
 SELECT task_id,
    case_id,
    title,
    due_date,
    status,
    (due_date < CURRENT_DATE) AS overdue
   FROM public.task_alerts
  WHERE ((status <> ALL (ARRAY['done'::text, 'cancelled'::text])) AND (due_date <= (CURRENT_DATE + 7)));


--
-- Name: document_versions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.document_versions (
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sha256 text NOT NULL,
    storage_key text NOT NULL,
    byte_size bigint NOT NULL,
    mime_type text NOT NULL,
    uploaded_by uuid NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT document_versions_byte_size_check CHECK ((byte_size > 0)),
    CONSTRAINT document_versions_sha256_check CHECK ((sha256 ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT document_versions_storage_key_check CHECK ((length(TRIM(BOTH FROM storage_key)) > 0)),
    CONSTRAINT document_versions_version_check CHECK ((version > 0))
);


--
-- Name: documents; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.documents (
    doc_id uuid DEFAULT gen_random_uuid() NOT NULL,
    case_id uuid NOT NULL,
    title text NOT NULL,
    doc_type text NOT NULL,
    privilege_level text NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT documents_privilege_level_check CHECK ((privilege_level = ANY (ARRAY['standard'::text, 'confidential'::text, 'privileged'::text])))
);


--
-- Name: integrity_reports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.integrity_reports (
    report_id uuid NOT NULL,
    doc_id uuid NOT NULL,
    generated_by uuid NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    report_body text NOT NULL,
    sha256 text GENERATED ALWAYS AS (encode(public.digest(report_body, 'sha256'::text), 'hex'::text)) STORED,
    CONSTRAINT integrity_reports_check CHECK ((((report_body)::jsonb ->> 'doc_id'::text) = (doc_id)::text)),
    CONSTRAINT integrity_reports_check1 CHECK ((((report_body)::jsonb ->> 'report_id'::text) = (report_id)::text)),
    CONSTRAINT integrity_reports_report_body_check CHECK ((jsonb_typeof((report_body)::jsonb) = 'object'::text)),
    CONSTRAINT report_identity_required CHECK (((NOT (((report_body)::jsonb ->> 'doc_id'::text) IS DISTINCT FROM (doc_id)::text)) AND (NOT (((report_body)::jsonb ->> 'report_id'::text) IS DISTINCT FROM (report_id)::text)) AND (NOT (((report_body)::jsonb ->> 'generated_by'::text) IS DISTINCT FROM (generated_by)::text))))
);


--
-- Name: invoices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.invoices (
    invoice_id uuid DEFAULT gen_random_uuid() NOT NULL,
    case_id uuid NOT NULL,
    invoice_no text NOT NULL,
    amount numeric(12,2) NOT NULL,
    currency text DEFAULT 'INR'::text NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    issued_on date NOT NULL,
    due_on date NOT NULL,
    CONSTRAINT invoices_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT invoices_check CHECK ((due_on >= issued_on)),
    CONSTRAINT invoices_currency_check CHECK ((currency = 'INR'::text)),
    CONSTRAINT invoices_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'issued'::text, 'void'::text])))
);


--
-- Name: payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.payments (
    payment_id uuid DEFAULT gen_random_uuid() NOT NULL,
    invoice_id uuid NOT NULL,
    amount numeric(12,2) NOT NULL,
    paid_on date NOT NULL,
    reference text NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT payments_amount_check CHECK ((amount > (0)::numeric))
);


--
-- Name: invoice_balances; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.invoice_balances WITH (security_invoker='true') AS
 SELECT i.invoice_id,
    i.case_id,
    i.invoice_no,
    i.amount,
    i.currency,
    i.status,
    i.issued_on,
    i.due_on,
    COALESCE(p.paid, (0)::numeric) AS paid_amount,
    (i.amount - COALESCE(p.paid, (0)::numeric)) AS balance,
        CASE
            WHEN (i.status = 'void'::text) THEN 'void'::text
            WHEN (i.status = 'draft'::text) THEN 'draft'::text
            WHEN (COALESCE(p.paid, (0)::numeric) = i.amount) THEN 'paid'::text
            WHEN (COALESCE(p.paid, (0)::numeric) > (0)::numeric) THEN 'partial'::text
            ELSE 'unpaid'::text
        END AS payment_status
   FROM (public.invoices i
     LEFT JOIN ( SELECT payments.invoice_id,
            sum(payments.amount) AS paid
           FROM public.payments
          GROUP BY payments.invoice_id) p ON ((p.invoice_id = i.invoice_id)));


--
-- Name: job_outbox; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.job_outbox (
    job_id uuid DEFAULT gen_random_uuid() NOT NULL,
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sha256 text NOT NULL,
    job_type text NOT NULL,
    status text DEFAULT 'queued'::text NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    available_at timestamp with time zone DEFAULT now() NOT NULL,
    locked_at timestamp with time zone,
    last_error text,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    lease_token uuid,
    lease_expires_at timestamp with time zone,
    language text DEFAULT 'eng'::text NOT NULL,
    completed_at timestamp with time zone,
    CONSTRAINT job_outbox_attempts_check CHECK ((attempts >= 0)),
    CONSTRAINT job_outbox_job_type_check CHECK ((job_type = ANY (ARRAY['ocr_analysis'::text, 'reconcile'::text]))),
    CONSTRAINT job_outbox_language_check CHECK ((language = ANY (ARRAY['eng'::text, 'hin'::text, 'kan'::text, 'eng+hin+kan'::text]))),
    CONSTRAINT job_outbox_status_check CHECK ((status = ANY (ARRAY['queued'::text, 'processing'::text, 'succeeded'::text, 'failed'::text])))
);


--
-- Name: official_hearing_dates; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.official_hearing_dates WITH (security_invoker='true') AS
 SELECT r.revision_id,
    r.hearing_id,
    r.hearing_date,
    r.effective_at,
    r.recorded_at,
    r.origin,
    r.supersedes_revision_id,
    r.pending_fact_id,
    r.doc_id,
    r.version,
    r.sha256,
    r.source_page,
    r.source_entry_id,
    r.reviewed_by,
    r.reviewed_at,
    r.review_reason
   FROM (public.hearings h
     CROSS JOIN LATERAL public.hearing_date_as_of(h.hearing_id, statement_timestamp(), statement_timestamp()) r(revision_id, hearing_id, hearing_date, effective_at, recorded_at, origin, supersedes_revision_id, pending_fact_id, doc_id, version, sha256, source_page, source_entry_id, reviewed_by, reviewed_at, review_reason));


--
-- Name: parties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.parties (
    party_id uuid DEFAULT gen_random_uuid() NOT NULL,
    name_ciphertext bytea NOT NULL,
    party_type text NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid DEFAULT auth.uid(),
    CONSTRAINT parties_party_type_check CHECK ((party_type = ANY (ARRAY['person'::text, 'organization'::text])))
);


--
-- Name: party_contacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.party_contacts (
    contact_id uuid DEFAULT gen_random_uuid() NOT NULL,
    party_id uuid NOT NULL,
    kind text NOT NULL,
    label text DEFAULT 'primary'::text NOT NULL,
    value_ciphertext bytea NOT NULL,
    CONSTRAINT party_contacts_kind_check CHECK ((kind = ANY (ARRAY['email'::text, 'phone'::text, 'address'::text])))
);


--
-- Name: pending_facts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pending_facts (
    fact_id uuid DEFAULT gen_random_uuid() NOT NULL,
    case_id uuid NOT NULL,
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sha256 text NOT NULL,
    fact_type text NOT NULL,
    proposed_value jsonb NOT NULL,
    confidence numeric(5,4) NOT NULL,
    source_page integer NOT NULL,
    source_entry_id uuid NOT NULL,
    model_version text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    reviewed_by uuid,
    reviewed_at timestamp with time zone,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    target_hearing_id uuid,
    proposed_hearing_date date,
    hearing_effective_at timestamp with time zone,
    hearing_base_revision_id uuid,
    review_reason text,
    analysis_key text,
    candidate_key text,
    extraction_method text,
    source_excerpt text,
    confidence_available boolean DEFAULT false NOT NULL,
    CONSTRAINT analysis_fact_shape CHECK (((analysis_key IS NULL) OR ((candidate_key IS NOT NULL) AND (length(source_excerpt) > 0) AND (extraction_method IS NOT NULL) AND ((status = 'pending'::text) OR ((review_reason IS NOT NULL) AND (length(TRIM(BOTH FROM review_reason)) > 0)))))),
    CONSTRAINT fact_hearing_shape CHECK ((((target_hearing_id IS NULL) AND (proposed_hearing_date IS NULL) AND (hearing_effective_at IS NULL) AND (hearing_base_revision_id IS NULL)) OR ((target_hearing_id IS NOT NULL) AND (fact_type = 'hearing'::text) AND (proposed_hearing_date IS NOT NULL) AND isfinite(proposed_hearing_date) AND (hearing_effective_at IS NOT NULL) AND isfinite(hearing_effective_at) AND (hearing_base_revision_id IS NOT NULL) AND (NOT ((proposed_value ->> 'hearing_date'::text) IS DISTINCT FROM to_char((proposed_hearing_date)::timestamp with time zone, 'YYYY-MM-DD'::text))) AND (((status = 'pending'::text) AND (review_reason IS NULL)) OR ((status <> 'pending'::text) AND (length(TRIM(BOTH FROM review_reason)) > 0) AND (review_reason IS NOT NULL)))))),
    CONSTRAINT pending_facts_check CHECK ((((status = 'pending'::text) AND (reviewed_by IS NULL) AND (reviewed_at IS NULL)) OR ((status <> 'pending'::text) AND (reviewed_by IS NOT NULL) AND (reviewed_at IS NOT NULL)))),
    CONSTRAINT pending_facts_confidence_check CHECK (((confidence >= (0)::numeric) AND (confidence <= (1)::numeric))),
    CONSTRAINT pending_facts_fact_type_check CHECK ((fact_type = ANY (ARRAY['hearing'::text, 'party'::text, 'statute'::text]))),
    CONSTRAINT pending_facts_proposed_value_check CHECK ((jsonb_typeof(proposed_value) = 'object'::text)),
    CONSTRAINT pending_facts_source_page_check CHECK ((source_page > 0)),
    CONSTRAINT pending_facts_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text])))
);


--
-- Name: report_billing; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_billing WITH (security_invoker='true') AS
 SELECT b.case_id,
    c.case_no,
    b.invoice_no,
    b.amount,
    b.paid_amount,
    b.balance,
    b.payment_status
   FROM (public.invoice_balances b
     JOIN public.cases c USING (case_id));


--
-- Name: report_cases; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_cases WITH (security_invoker='true') AS
 SELECT c.case_id,
    c.case_no,
    c.case_type,
    c.status,
    c.filed_on,
    c.closed_on,
    ct.level AS court_level,
    GREATEST((CURRENT_DATE - c.filed_on), 0) AS age_days
   FROM (public.cases c
     JOIN public.courts ct USING (court_id));


--
-- Name: report_hearings; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_hearings WITH (security_invoker='true') AS
 SELECT h.hearing_id,
    h.case_id,
    c.case_no,
    h.hearing_date,
    h.judge,
    h.delay_days,
    h.outcome
   FROM (public.hearings h
     JOIN public.cases c USING (case_id));


--
-- Name: report_tasks; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.report_tasks WITH (security_invoker='true') AS
 SELECT t.task_id,
    t.case_id,
    c.case_no,
    t.title,
    t.due_date,
    t.status
   FROM (public.tasks t
     JOIN public.cases c USING (case_id));


--
-- Name: statutes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.statutes (
    statute_id uuid DEFAULT gen_random_uuid() NOT NULL,
    act_name text NOT NULL,
    section text NOT NULL
);


--
-- Name: trained_analysis_registry; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.trained_analysis_registry (
    analysis_key text NOT NULL,
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sha256 text NOT NULL,
    model_sha256 text NOT NULL,
    result_sha256 text NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT trained_analysis_registry_model_sha256_check CHECK ((model_sha256 ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT trained_analysis_registry_result_sha256_check CHECK ((result_sha256 ~ '^[0-9a-f]{64}$'::text))
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    user_id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text NOT NULL,
    password_hash text NOT NULL,
    display_name text NOT NULL,
    role text NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT users_display_name_check CHECK ((length(TRIM(BOTH FROM display_name)) > 0)),
    CONSTRAINT users_email_check CHECK ((email ~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'::text)),
    CONSTRAINT users_password_hash_check CHECK ((password_hash ~ '^\$2[aby]\$[0-9]{2}\$.{53}$'::text)),
    CONSTRAINT users_role_check CHECK ((role = ANY (ARRAY['advocate'::text, 'paralegal'::text, 'client'::text, 'admin'::text, 'auditor'::text])))
);


--
-- Name: version_blobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.version_blobs (
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    gridfs_id uuid NOT NULL,
    filename text NOT NULL,
    recorded_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL
);


--
-- Name: uploads; Type: TABLE; Schema: vault; Owner: -
--

CREATE TABLE vault.uploads (
    upload_id uuid NOT NULL,
    actor_id uuid NOT NULL,
    fingerprint text NOT NULL,
    payload jsonb NOT NULL,
    sha256 text NOT NULL,
    byte_size bigint NOT NULL,
    mime_type text NOT NULL,
    filename text NOT NULL,
    state text DEFAULT 'staging'::text NOT NULL,
    case_id uuid,
    doc_id uuid,
    version integer,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT uploads_byte_size_check CHECK (((byte_size > 0) AND (byte_size <= 20971520))),
    CONSTRAINT uploads_check CHECK ((((state = 'registered'::text) AND (case_id IS NOT NULL) AND (doc_id IS NOT NULL) AND (version IS NOT NULL)) OR ((state <> 'registered'::text) AND (doc_id IS NULL) AND (version IS NULL) AND (case_id IS NULL)))),
    CONSTRAINT uploads_fingerprint_check CHECK ((fingerprint ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT uploads_payload_check CHECK ((jsonb_typeof(payload) = 'object'::text)),
    CONSTRAINT uploads_sha256_check CHECK ((sha256 ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT uploads_state_check CHECK ((state = ANY (ARRAY['staging'::text, 'registered'::text, 'failed'::text, 'cleaned'::text])))
);


--
-- Name: login_attempts login_attempts_pkey; Type: CONSTRAINT; Schema: auth; Owner: -
--

ALTER TABLE ONLY auth.login_attempts
    ADD CONSTRAINT login_attempts_pkey PRIMARY KEY (email);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: auth; Owner: -
--

ALTER TABLE ONLY auth.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (token_hash);


--
-- Name: audit_deliveries audit_deliveries_pkey; Type: CONSTRAINT; Schema: ocr; Owner: -
--

ALTER TABLE ONLY ocr.audit_deliveries
    ADD CONSTRAINT audit_deliveries_pkey PRIMARY KEY (event_id);


--
-- Name: activity_events activity_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_events
    ADD CONSTRAINT activity_events_pkey PRIMARY KEY (event_id);


--
-- Name: advocates advocates_bar_council_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.advocates
    ADD CONSTRAINT advocates_bar_council_no_key UNIQUE (bar_council_no);


--
-- Name: advocates advocates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.advocates
    ADD CONSTRAINT advocates_pkey PRIMARY KEY (advocate_id);


--
-- Name: advocates advocates_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.advocates
    ADD CONSTRAINT advocates_user_id_key UNIQUE (user_id);


--
-- Name: alembic_version alembic_version_pkc; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.alembic_version
    ADD CONSTRAINT alembic_version_pkc PRIMARY KEY (version_num);


--
-- Name: analysis_results analysis_results_doc_id_version_sha256_pipeline_version_lan_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_results
    ADD CONSTRAINT analysis_results_doc_id_version_sha256_pipeline_version_lan_key UNIQUE (doc_id, version, sha256, pipeline_version, language);


--
-- Name: analysis_results analysis_results_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_results
    ADD CONSTRAINT analysis_results_pkey PRIMARY KEY (analysis_key);


--
-- Name: case_access case_access_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_access
    ADD CONSTRAINT case_access_pkey PRIMARY KEY (case_id, user_id);


--
-- Name: case_advocate case_advocate_case_id_advocate_id_role_daterange_excl; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_advocate
    ADD CONSTRAINT case_advocate_case_id_advocate_id_role_daterange_excl EXCLUDE USING gist (case_id WITH =, advocate_id WITH =, role WITH =, daterange(valid_from, valid_to, '[)'::text) WITH &&);


--
-- Name: case_advocate case_advocate_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_advocate
    ADD CONSTRAINT case_advocate_pkey PRIMARY KEY (case_id, advocate_id, role, valid_from);


--
-- Name: case_party case_party_case_id_party_id_role_daterange_excl; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_party
    ADD CONSTRAINT case_party_case_id_party_id_role_daterange_excl EXCLUDE USING gist (case_id WITH =, party_id WITH =, role WITH =, daterange(valid_from, valid_to, '[)'::text) WITH &&);


--
-- Name: case_party case_party_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_party
    ADD CONSTRAINT case_party_pkey PRIMARY KEY (case_id, party_id, role, valid_from);


--
-- Name: case_statute case_statute_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_statute
    ADD CONSTRAINT case_statute_pkey PRIMARY KEY (case_id, statute_id);


--
-- Name: cases cases_court_id_case_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_court_id_case_no_key UNIQUE (court_id, case_no);


--
-- Name: cases cases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_pkey PRIMARY KEY (case_id);


--
-- Name: courts courts_name_level_city_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.courts
    ADD CONSTRAINT courts_name_level_city_key UNIQUE (name, level, city);


--
-- Name: courts courts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.courts
    ADD CONSTRAINT courts_pkey PRIMARY KEY (court_id);


--
-- Name: custody_events custody_events_doc_id_sequence_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custody_events
    ADD CONSTRAINT custody_events_doc_id_sequence_no_key UNIQUE (doc_id, sequence_no);


--
-- Name: custody_events custody_events_entry_id_doc_id_version_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custody_events
    ADD CONSTRAINT custody_events_entry_id_doc_id_version_key UNIQUE (entry_id, doc_id, version);


--
-- Name: custody_events custody_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custody_events
    ADD CONSTRAINT custody_events_pkey PRIMARY KEY (entry_id);


--
-- Name: document_versions document_versions_doc_id_version_sha256_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_versions
    ADD CONSTRAINT document_versions_doc_id_version_sha256_key UNIQUE (doc_id, version, sha256);


--
-- Name: document_versions document_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_versions
    ADD CONSTRAINT document_versions_pkey PRIMARY KEY (doc_id, version);


--
-- Name: document_versions document_versions_storage_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_versions
    ADD CONSTRAINT document_versions_storage_key_key UNIQUE (storage_key);


--
-- Name: documents documents_case_id_doc_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.documents
    ADD CONSTRAINT documents_case_id_doc_id_key UNIQUE (case_id, doc_id);


--
-- Name: documents documents_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.documents
    ADD CONSTRAINT documents_pkey PRIMARY KEY (doc_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_hearing_id_recorded_at_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_hearing_id_recorded_at_key UNIQUE (hearing_id, recorded_at);


--
-- Name: hearing_date_revisions hearing_date_revisions_pending_fact_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_pending_fact_id_key UNIQUE (pending_fact_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_pkey PRIMARY KEY (revision_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_revision_id_hearing_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_revision_id_hearing_id_key UNIQUE (revision_id, hearing_id);


--
-- Name: hearings hearings_identity_case; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearings
    ADD CONSTRAINT hearings_identity_case UNIQUE (hearing_id, case_id);


--
-- Name: hearings hearings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearings
    ADD CONSTRAINT hearings_pkey PRIMARY KEY (hearing_id);


--
-- Name: integrity_reports integrity_reports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.integrity_reports
    ADD CONSTRAINT integrity_reports_pkey PRIMARY KEY (report_id);


--
-- Name: invoices invoices_invoice_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices
    ADD CONSTRAINT invoices_invoice_no_key UNIQUE (invoice_no);


--
-- Name: invoices invoices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices
    ADD CONSTRAINT invoices_pkey PRIMARY KEY (invoice_id);


--
-- Name: job_outbox job_outbox_doc_id_version_job_type_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.job_outbox
    ADD CONSTRAINT job_outbox_doc_id_version_job_type_key UNIQUE (doc_id, version, job_type);


--
-- Name: job_outbox job_outbox_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.job_outbox
    ADD CONSTRAINT job_outbox_pkey PRIMARY KEY (job_id);


--
-- Name: parties parties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties
    ADD CONSTRAINT parties_pkey PRIMARY KEY (party_id);


--
-- Name: party_contacts party_contacts_party_id_kind_label_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contacts
    ADD CONSTRAINT party_contacts_party_id_kind_label_key UNIQUE (party_id, kind, label);


--
-- Name: party_contacts party_contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contacts
    ADD CONSTRAINT party_contacts_pkey PRIMARY KEY (contact_id);


--
-- Name: payments payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_pkey PRIMARY KEY (payment_id);


--
-- Name: payments payments_reference_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_reference_key UNIQUE (reference);


--
-- Name: pending_facts pending_facts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT pending_facts_pkey PRIMARY KEY (fact_id);


--
-- Name: statutes statutes_act_name_section_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.statutes
    ADD CONSTRAINT statutes_act_name_section_key UNIQUE (act_name, section);


--
-- Name: statutes statutes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.statutes
    ADD CONSTRAINT statutes_pkey PRIMARY KEY (statute_id);


--
-- Name: task_alerts task_alerts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.task_alerts
    ADD CONSTRAINT task_alerts_pkey PRIMARY KEY (task_id);


--
-- Name: tasks tasks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT tasks_pkey PRIMARY KEY (task_id);


--
-- Name: trained_analysis_registry trained_analysis_registry_doc_id_version_model_sha256_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.trained_analysis_registry
    ADD CONSTRAINT trained_analysis_registry_doc_id_version_model_sha256_key UNIQUE (doc_id, version, model_sha256);


--
-- Name: trained_analysis_registry trained_analysis_registry_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.trained_analysis_registry
    ADD CONSTRAINT trained_analysis_registry_pkey PRIMARY KEY (analysis_key);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (user_id);


--
-- Name: version_blobs version_blobs_gridfs_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.version_blobs
    ADD CONSTRAINT version_blobs_gridfs_id_key UNIQUE (gridfs_id);


--
-- Name: version_blobs version_blobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.version_blobs
    ADD CONSTRAINT version_blobs_pkey PRIMARY KEY (doc_id, version);


--
-- Name: uploads uploads_pkey; Type: CONSTRAINT; Schema: vault; Owner: -
--

ALTER TABLE ONLY vault.uploads
    ADD CONSTRAINT uploads_pkey PRIMARY KEY (upload_id);


--
-- Name: sessions_user; Type: INDEX; Schema: auth; Owner: -
--

CREATE INDEX sessions_user ON auth.sessions USING btree (user_id);


--
-- Name: case_access_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX case_access_user ON public.case_access USING btree (user_id);


--
-- Name: case_advocate_advocate; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX case_advocate_advocate ON public.case_advocate USING btree (advocate_id);


--
-- Name: case_party_party; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX case_party_party ON public.case_party USING btree (party_id);


--
-- Name: case_statute_statute; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX case_statute_statute ON public.case_statute USING btree (statute_id);


--
-- Name: cases_case_no; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX cases_case_no ON public.cases USING btree (case_no);


--
-- Name: documents_case; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX documents_case ON public.documents USING btree (case_id);


--
-- Name: fact_analysis_candidate; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX fact_analysis_candidate ON public.pending_facts USING btree (analysis_key, candidate_key) WHERE (analysis_key IS NOT NULL);


--
-- Name: hearing_one_baseline; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX hearing_one_baseline ON public.hearing_date_revisions USING btree (hearing_id) WHERE (origin = 'baseline'::text);


--
-- Name: hearing_one_successor; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX hearing_one_successor ON public.hearing_date_revisions USING btree (supersedes_revision_id) WHERE (supersedes_revision_id IS NOT NULL);


--
-- Name: hearing_revision_as_of; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX hearing_revision_as_of ON public.hearing_date_revisions USING btree (hearing_id, effective_at DESC, recorded_at DESC);


--
-- Name: hearings_case_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX hearings_case_date ON public.hearings USING btree (case_id, hearing_date);


--
-- Name: hearings_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX hearings_date ON public.hearings USING btree (hearing_date);


--
-- Name: invoices_case; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX invoices_case ON public.invoices USING btree (case_id);


--
-- Name: job_outbox_poll; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX job_outbox_poll ON public.job_outbox USING btree (status, available_at);


--
-- Name: payments_invoice; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX payments_invoice ON public.payments USING btree (invoice_id);


--
-- Name: pending_facts_case_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX pending_facts_case_status ON public.pending_facts USING btree (case_id, status);


--
-- Name: pending_facts_hearing; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX pending_facts_hearing ON public.pending_facts USING btree (target_hearing_id) WHERE (target_hearing_id IS NOT NULL);


--
-- Name: tasks_case_due; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX tasks_case_due ON public.tasks USING btree (case_id, due_date);


--
-- Name: users_email_ci; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX users_email_ci ON public.users USING btree (lower(email));


--
-- Name: uploads_recovery; Type: INDEX; Schema: vault; Owner: -
--

CREATE INDEX uploads_recovery ON vault.uploads USING btree (state, updated_at);


--
-- Name: activity_events activity_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER activity_immutable BEFORE DELETE OR UPDATE ON public.activity_events FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: activity_events activity_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER activity_no_truncate BEFORE TRUNCATE ON public.activity_events FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: analysis_results analysis_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER analysis_immutable BEFORE DELETE OR UPDATE ON public.analysis_results FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: analysis_results analysis_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER analysis_no_truncate BEFORE TRUNCATE ON public.analysis_results FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: version_blobs blobs_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER blobs_immutable BEFORE DELETE OR UPDATE ON public.version_blobs FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: version_blobs blobs_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER blobs_no_truncate BEFORE TRUNCATE ON public.version_blobs FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: case_party case_party_link; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER case_party_link BEFORE INSERT OR UPDATE ON public.case_party FOR EACH ROW EXECUTE FUNCTION public.guard_party_link();


--
-- Name: cases cases_transition; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER cases_transition BEFORE INSERT OR UPDATE ON public.cases FOR EACH ROW EXECUTE FUNCTION public.enforce_transition();


--
-- Name: custody_events custody_chain; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER custody_chain BEFORE INSERT ON public.custody_events FOR EACH ROW EXECUTE FUNCTION public.chain_custody();


--
-- Name: custody_events custody_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER custody_immutable BEFORE DELETE OR UPDATE ON public.custody_events FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: custody_events custody_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER custody_no_truncate BEFORE TRUNCATE ON public.custody_events FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: pending_facts facts_hearing_approved; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER facts_hearing_approved AFTER UPDATE ON public.pending_facts FOR EACH ROW EXECUTE FUNCTION public.record_hearing_approval();


--
-- Name: pending_facts facts_hearing_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER facts_hearing_guard BEFORE INSERT OR DELETE OR UPDATE ON public.pending_facts FOR EACH ROW EXECUTE FUNCTION public.guard_hearing_fact();


--
-- Name: pending_facts facts_transition; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER facts_transition BEFORE INSERT OR UPDATE ON public.pending_facts FOR EACH ROW EXECUTE FUNCTION public.enforce_transition();


--
-- Name: hearings hearing_date_guard; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER hearing_date_guard BEFORE UPDATE ON public.hearings FOR EACH ROW EXECUTE FUNCTION public.guard_official_hearing();


--
-- Name: hearings hearing_initial_revision; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER hearing_initial_revision AFTER INSERT ON public.hearings FOR EACH ROW EXECUTE FUNCTION public.hearing_initial_revision();


--
-- Name: hearing_date_revisions hearing_revision_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER hearing_revision_immutable BEFORE DELETE OR UPDATE ON public.hearing_date_revisions FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: hearing_date_revisions hearing_revision_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER hearing_revision_no_truncate BEFORE TRUNCATE ON public.hearing_date_revisions FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: hearing_date_revisions hearing_revision_prepare; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER hearing_revision_prepare BEFORE INSERT ON public.hearing_date_revisions FOR EACH ROW EXECUTE FUNCTION public.prepare_hearing_revision();


--
-- Name: invoices invoices_protect; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER invoices_protect BEFORE UPDATE ON public.invoices FOR EACH ROW EXECUTE FUNCTION public.protect_invoice();


--
-- Name: invoices invoices_transition; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER invoices_transition BEFORE INSERT OR UPDATE ON public.invoices FOR EACH ROW EXECUTE FUNCTION public.enforce_transition();


--
-- Name: job_outbox outbox_transition; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER outbox_transition BEFORE INSERT OR UPDATE ON public.job_outbox FOR EACH ROW EXECUTE FUNCTION public.enforce_transition();


--
-- Name: payments payments_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER payments_immutable BEFORE DELETE OR UPDATE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: payments payments_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER payments_no_truncate BEFORE TRUNCATE ON public.payments FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: payments payments_validate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER payments_validate BEFORE INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION public.check_payment();


--
-- Name: integrity_reports reports_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER reports_immutable BEFORE DELETE OR UPDATE ON public.integrity_reports FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: integrity_reports reports_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER reports_no_truncate BEFORE TRUNCATE ON public.integrity_reports FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: tasks tasks_alert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tasks_alert AFTER INSERT OR UPDATE ON public.tasks FOR EACH ROW EXECUTE FUNCTION public.refresh_task_alert();


--
-- Name: tasks tasks_transition; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tasks_transition BEFORE INSERT OR UPDATE ON public.tasks FOR EACH ROW EXECUTE FUNCTION public.enforce_transition();


--
-- Name: trained_analysis_registry trained_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trained_immutable BEFORE DELETE OR UPDATE ON public.trained_analysis_registry FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: trained_analysis_registry trained_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trained_no_truncate BEFORE TRUNCATE ON public.trained_analysis_registry FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: document_versions versions_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER versions_immutable BEFORE DELETE OR UPDATE ON public.document_versions FOR EACH ROW EXECUTE FUNCTION public.reject_mutation();


--
-- Name: document_versions versions_no_truncate; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER versions_no_truncate BEFORE TRUNCATE ON public.document_versions FOR EACH STATEMENT EXECUTE FUNCTION public.reject_mutation();


--
-- Name: document_versions versions_registered; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER versions_registered AFTER INSERT ON public.document_versions FOR EACH ROW EXECUTE FUNCTION public.version_side_effects();


--
-- Name: document_versions versions_sequence; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER versions_sequence BEFORE INSERT ON public.document_versions FOR EACH ROW EXECUTE FUNCTION public.register_version();


--
-- Name: uploads upload_replay_guard; Type: TRIGGER; Schema: vault; Owner: -
--

CREATE TRIGGER upload_replay_guard BEFORE UPDATE ON vault.uploads FOR EACH ROW EXECUTE FUNCTION auth.guard_upload_replay();


--
-- Name: sessions sessions_user_id_fkey; Type: FK CONSTRAINT; Schema: auth; Owner: -
--

ALTER TABLE ONLY auth.sessions
    ADD CONSTRAINT sessions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(user_id);


--
-- Name: audit_deliveries audit_deliveries_event_id_fkey; Type: FK CONSTRAINT; Schema: ocr; Owner: -
--

ALTER TABLE ONLY ocr.audit_deliveries
    ADD CONSTRAINT audit_deliveries_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.activity_events(event_id);


--
-- Name: activity_events activity_events_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_events
    ADD CONSTRAINT activity_events_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(user_id);


--
-- Name: activity_events activity_events_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_events
    ADD CONSTRAINT activity_events_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: activity_events activity_events_doc_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.activity_events
    ADD CONSTRAINT activity_events_doc_id_fkey FOREIGN KEY (doc_id) REFERENCES public.documents(doc_id);


--
-- Name: advocates advocates_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.advocates
    ADD CONSTRAINT advocates_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(user_id);


--
-- Name: analysis_results analysis_results_doc_id_version_sha256_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_results
    ADD CONSTRAINT analysis_results_doc_id_version_sha256_fkey FOREIGN KEY (doc_id, version, sha256) REFERENCES public.document_versions(doc_id, version, sha256);


--
-- Name: analysis_results analysis_results_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_results
    ADD CONSTRAINT analysis_results_job_id_fkey FOREIGN KEY (job_id) REFERENCES public.job_outbox(job_id);


--
-- Name: case_access case_access_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_access
    ADD CONSTRAINT case_access_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: case_access case_access_granted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_access
    ADD CONSTRAINT case_access_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES public.users(user_id);


--
-- Name: case_access case_access_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_access
    ADD CONSTRAINT case_access_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(user_id);


--
-- Name: case_advocate case_advocate_advocate_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_advocate
    ADD CONSTRAINT case_advocate_advocate_id_fkey FOREIGN KEY (advocate_id) REFERENCES public.advocates(advocate_id);


--
-- Name: case_advocate case_advocate_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_advocate
    ADD CONSTRAINT case_advocate_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: case_party case_party_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_party
    ADD CONSTRAINT case_party_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: case_party case_party_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_party
    ADD CONSTRAINT case_party_party_id_fkey FOREIGN KEY (party_id) REFERENCES public.parties(party_id);


--
-- Name: case_statute case_statute_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_statute
    ADD CONSTRAINT case_statute_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: case_statute case_statute_statute_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_statute
    ADD CONSTRAINT case_statute_statute_id_fkey FOREIGN KEY (statute_id) REFERENCES public.statutes(statute_id);


--
-- Name: cases cases_court_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_court_id_fkey FOREIGN KEY (court_id) REFERENCES public.courts(court_id);


--
-- Name: custody_events custody_events_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custody_events
    ADD CONSTRAINT custody_events_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(user_id);


--
-- Name: custody_events custody_events_doc_id_version_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.custody_events
    ADD CONSTRAINT custody_events_doc_id_version_fkey FOREIGN KEY (doc_id, version) REFERENCES public.document_versions(doc_id, version);


--
-- Name: document_versions document_versions_doc_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_versions
    ADD CONSTRAINT document_versions_doc_id_fkey FOREIGN KEY (doc_id) REFERENCES public.documents(doc_id);


--
-- Name: document_versions document_versions_uploaded_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.document_versions
    ADD CONSTRAINT document_versions_uploaded_by_fkey FOREIGN KEY (uploaded_by) REFERENCES public.users(user_id);


--
-- Name: documents documents_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.documents
    ADD CONSTRAINT documents_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: pending_facts fact_hearing_base; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT fact_hearing_base FOREIGN KEY (hearing_base_revision_id, target_hearing_id) REFERENCES public.hearing_date_revisions(revision_id, hearing_id);


--
-- Name: pending_facts fact_hearing_case; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT fact_hearing_case FOREIGN KEY (target_hearing_id, case_id) REFERENCES public.hearings(hearing_id, case_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_changed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_changed_by_fkey FOREIGN KEY (changed_by) REFERENCES public.users(user_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_doc_id_version_sha256_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_doc_id_version_sha256_fkey FOREIGN KEY (doc_id, version, sha256) REFERENCES public.document_versions(doc_id, version, sha256);


--
-- Name: hearing_date_revisions hearing_date_revisions_hearing_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_hearing_id_fkey FOREIGN KEY (hearing_id) REFERENCES public.hearings(hearing_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_pending_fact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_pending_fact_id_fkey FOREIGN KEY (pending_fact_id) REFERENCES public.pending_facts(fact_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES public.advocates(advocate_id);


--
-- Name: hearing_date_revisions hearing_date_revisions_source_entry_id_doc_id_version_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_source_entry_id_doc_id_version_fkey FOREIGN KEY (source_entry_id, doc_id, version) REFERENCES public.custody_events(entry_id, doc_id, version);


--
-- Name: hearing_date_revisions hearing_date_revisions_supersedes_revision_id_hearing_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearing_date_revisions
    ADD CONSTRAINT hearing_date_revisions_supersedes_revision_id_hearing_id_fkey FOREIGN KEY (supersedes_revision_id, hearing_id) REFERENCES public.hearing_date_revisions(revision_id, hearing_id);


--
-- Name: hearings hearings_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.hearings
    ADD CONSTRAINT hearings_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: integrity_reports integrity_reports_doc_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.integrity_reports
    ADD CONSTRAINT integrity_reports_doc_id_fkey FOREIGN KEY (doc_id) REFERENCES public.documents(doc_id);


--
-- Name: integrity_reports integrity_reports_generated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.integrity_reports
    ADD CONSTRAINT integrity_reports_generated_by_fkey FOREIGN KEY (generated_by) REFERENCES public.users(user_id);


--
-- Name: invoices invoices_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices
    ADD CONSTRAINT invoices_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: job_outbox job_outbox_doc_id_version_sha256_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.job_outbox
    ADD CONSTRAINT job_outbox_doc_id_version_sha256_fkey FOREIGN KEY (doc_id, version, sha256) REFERENCES public.document_versions(doc_id, version, sha256);


--
-- Name: parties parties_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties
    ADD CONSTRAINT parties_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(user_id);


--
-- Name: party_contacts party_contacts_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contacts
    ADD CONSTRAINT party_contacts_party_id_fkey FOREIGN KEY (party_id) REFERENCES public.parties(party_id);


--
-- Name: payments payments_invoice_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.payments
    ADD CONSTRAINT payments_invoice_id_fkey FOREIGN KEY (invoice_id) REFERENCES public.invoices(invoice_id);


--
-- Name: pending_facts pending_facts_analysis_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT pending_facts_analysis_key_fkey FOREIGN KEY (analysis_key) REFERENCES public.analysis_results(analysis_key);


--
-- Name: pending_facts pending_facts_case_id_doc_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT pending_facts_case_id_doc_id_fkey FOREIGN KEY (case_id, doc_id) REFERENCES public.documents(case_id, doc_id);


--
-- Name: pending_facts pending_facts_doc_id_version_sha256_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT pending_facts_doc_id_version_sha256_fkey FOREIGN KEY (doc_id, version, sha256) REFERENCES public.document_versions(doc_id, version, sha256);


--
-- Name: pending_facts pending_facts_reviewed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT pending_facts_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES public.advocates(advocate_id);


--
-- Name: pending_facts pending_facts_source_entry_id_doc_id_version_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_facts
    ADD CONSTRAINT pending_facts_source_entry_id_doc_id_version_fkey FOREIGN KEY (source_entry_id, doc_id, version) REFERENCES public.custody_events(entry_id, doc_id, version);


--
-- Name: task_alerts task_alerts_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.task_alerts
    ADD CONSTRAINT task_alerts_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: task_alerts task_alerts_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.task_alerts
    ADD CONSTRAINT task_alerts_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(task_id);


--
-- Name: tasks tasks_assigned_to_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT tasks_assigned_to_fkey FOREIGN KEY (assigned_to) REFERENCES public.users(user_id);


--
-- Name: tasks tasks_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT tasks_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: trained_analysis_registry trained_analysis_registry_doc_id_version_sha256_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.trained_analysis_registry
    ADD CONSTRAINT trained_analysis_registry_doc_id_version_sha256_fkey FOREIGN KEY (doc_id, version, sha256) REFERENCES public.document_versions(doc_id, version, sha256);


--
-- Name: version_blobs version_blobs_doc_id_version_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.version_blobs
    ADD CONSTRAINT version_blobs_doc_id_version_fkey FOREIGN KEY (doc_id, version) REFERENCES public.document_versions(doc_id, version);


--
-- Name: uploads uploads_actor_id_fkey; Type: FK CONSTRAINT; Schema: vault; Owner: -
--

ALTER TABLE ONLY vault.uploads
    ADD CONSTRAINT uploads_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(user_id);


--
-- Name: uploads uploads_case_id_fkey; Type: FK CONSTRAINT; Schema: vault; Owner: -
--

ALTER TABLE ONLY vault.uploads
    ADD CONSTRAINT uploads_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(case_id);


--
-- Name: uploads uploads_doc_id_version_fkey; Type: FK CONSTRAINT; Schema: vault; Owner: -
--

ALTER TABLE ONLY vault.uploads
    ADD CONSTRAINT uploads_doc_id_version_fkey FOREIGN KEY (doc_id, version) REFERENCES public.document_versions(doc_id, version);


--
-- Name: case_access access_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY access_delete ON public.case_access FOR DELETE USING ((auth.case_manage(case_id) AND (user_id <> auth.uid())));


--
-- Name: case_access access_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY access_insert ON public.case_access FOR INSERT WITH CHECK ((auth.case_manage(case_id) AND (granted_by = auth.uid())));


--
-- Name: case_access access_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY access_read ON public.case_access FOR SELECT USING ((auth.case_manage(case_id) OR (user_id = auth.uid())));


--
-- Name: case_access access_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY access_update ON public.case_access FOR UPDATE USING (auth.case_manage(case_id)) WITH CHECK ((auth.case_manage(case_id) AND (granted_by = auth.uid())));


--
-- Name: activity_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.activity_events ENABLE ROW LEVEL SECURITY;

--
-- Name: activity_events activity_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY activity_read ON public.activity_events FOR SELECT USING ((((case_id IS NULL) AND (auth.app_role() = 'admin'::text)) OR (auth.case_read(case_id) AND ((doc_id IS NULL) OR auth.doc_read(doc_id)))));


--
-- Name: advocates; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.advocates ENABLE ROW LEVEL SECURITY;

--
-- Name: advocates advocates_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY advocates_read ON public.advocates FOR SELECT USING ((auth.uid() IS NOT NULL));


--
-- Name: analysis_results analysis_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY analysis_read ON public.analysis_results FOR SELECT USING (auth.doc_read(doc_id));


--
-- Name: analysis_results; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.analysis_results ENABLE ROW LEVEL SECURITY;

--
-- Name: version_blobs blob_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY blob_read ON public.version_blobs FOR SELECT USING (auth.doc_read(doc_id));


--
-- Name: case_access; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_access ENABLE ROW LEVEL SECURITY;

--
-- Name: case_advocate; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_advocate ENABLE ROW LEVEL SECURITY;

--
-- Name: case_party; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_party ENABLE ROW LEVEL SECURITY;

--
-- Name: case_statute; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_statute ENABLE ROW LEVEL SECURITY;

--
-- Name: cases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cases ENABLE ROW LEVEL SECURITY;

--
-- Name: cases cases_change; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cases_change ON public.cases FOR UPDATE USING (auth.case_manage(case_id)) WITH CHECK (auth.case_manage(case_id));


--
-- Name: cases cases_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cases_read ON public.cases FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: party_contacts contacts_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY contacts_insert ON public.party_contacts FOR INSERT WITH CHECK (auth.party_write(party_id));


--
-- Name: party_contacts contacts_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY contacts_read ON public.party_contacts FOR SELECT USING (auth.party_read(party_id));


--
-- Name: party_contacts contacts_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY contacts_update ON public.party_contacts FOR UPDATE USING (auth.party_write(party_id)) WITH CHECK (auth.party_write(party_id));


--
-- Name: courts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.courts ENABLE ROW LEVEL SECURITY;

--
-- Name: courts courts_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY courts_read ON public.courts FOR SELECT USING ((auth.uid() IS NOT NULL));


--
-- Name: custody_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.custody_events ENABLE ROW LEVEL SECURITY;

--
-- Name: documents document_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY document_read ON public.documents FOR SELECT USING (auth.doc_read(doc_id));


--
-- Name: document_versions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.document_versions ENABLE ROW LEVEL SECURITY;

--
-- Name: documents; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.documents ENABLE ROW LEVEL SECURITY;

--
-- Name: custody_events event_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY event_read ON public.custody_events FOR SELECT USING (auth.doc_read(doc_id));


--
-- Name: pending_facts fact_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY fact_read ON public.pending_facts FOR SELECT USING ((auth.case_read(case_id) AND auth.doc_read(doc_id)));


--
-- Name: hearing_date_revisions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.hearing_date_revisions ENABLE ROW LEVEL SECURITY;

--
-- Name: hearings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.hearings ENABLE ROW LEVEL SECURITY;

--
-- Name: hearing_date_revisions history_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY history_read ON public.hearing_date_revisions FOR SELECT USING (((EXISTS ( SELECT 1
   FROM public.hearings h
  WHERE (h.hearing_id = hearing_date_revisions.hearing_id))) AND ((doc_id IS NULL) OR auth.doc_read(doc_id))));


--
-- Name: integrity_reports; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.integrity_reports ENABLE ROW LEVEL SECURITY;

--
-- Name: invoices; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;

--
-- Name: job_outbox; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.job_outbox ENABLE ROW LEVEL SECURITY;

--
-- Name: parties; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.parties ENABLE ROW LEVEL SECURITY;

--
-- Name: parties parties_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY parties_insert ON public.parties FOR INSERT WITH CHECK (((auth.app_role() = ANY (ARRAY['admin'::text, 'advocate'::text, 'paralegal'::text])) AND (created_by = auth.uid())));


--
-- Name: parties parties_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY parties_read ON public.parties FOR SELECT USING (auth.party_read(party_id));


--
-- Name: parties parties_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY parties_update ON public.parties FOR UPDATE USING (auth.party_write(party_id)) WITH CHECK (auth.party_write(party_id));


--
-- Name: party_contacts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.party_contacts ENABLE ROW LEVEL SECURITY;

--
-- Name: payments payment_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payment_insert ON public.payments FOR INSERT WITH CHECK ((EXISTS ( SELECT 1
   FROM public.invoices i
  WHERE ((i.invoice_id = payments.invoice_id) AND auth.case_manage(i.case_id)))));


--
-- Name: payments payment_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY payment_read ON public.payments FOR SELECT USING ((EXISTS ( SELECT 1
   FROM public.invoices i
  WHERE (i.invoice_id = payments.invoice_id))));


--
-- Name: payments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;

--
-- Name: pending_facts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pending_facts ENABLE ROW LEVEL SECURITY;

--
-- Name: integrity_reports report_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY report_read ON public.integrity_reports FOR SELECT USING (auth.doc_read(doc_id));


--
-- Name: case_advocate scoped_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_insert ON public.case_advocate FOR INSERT WITH CHECK (auth.case_manage(case_id));


--
-- Name: case_party scoped_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_insert ON public.case_party FOR INSERT WITH CHECK (auth.case_write(case_id));


--
-- Name: case_statute scoped_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_insert ON public.case_statute FOR INSERT WITH CHECK (auth.case_write(case_id));


--
-- Name: hearings scoped_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_insert ON public.hearings FOR INSERT WITH CHECK (auth.case_write(case_id));


--
-- Name: invoices scoped_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_insert ON public.invoices FOR INSERT WITH CHECK (auth.case_manage(case_id));


--
-- Name: tasks scoped_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_insert ON public.tasks FOR INSERT WITH CHECK (auth.case_write(case_id));


--
-- Name: case_advocate scoped_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_read ON public.case_advocate FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: case_party scoped_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_read ON public.case_party FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: case_statute scoped_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_read ON public.case_statute FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: hearings scoped_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_read ON public.hearings FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: invoices scoped_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_read ON public.invoices FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: task_alerts scoped_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_read ON public.task_alerts FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: tasks scoped_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_read ON public.tasks FOR SELECT USING (((( SELECT auth.app_role() AS app_role) = 'admin'::text) OR (case_id IN ( SELECT auth.readable_cases() AS readable_cases))));


--
-- Name: case_advocate scoped_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_update ON public.case_advocate FOR UPDATE USING (auth.case_manage(case_id)) WITH CHECK (auth.case_manage(case_id));


--
-- Name: case_party scoped_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_update ON public.case_party FOR UPDATE USING (auth.case_write(case_id)) WITH CHECK (auth.case_write(case_id));


--
-- Name: case_statute scoped_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_update ON public.case_statute FOR UPDATE USING (auth.case_write(case_id)) WITH CHECK (auth.case_write(case_id));


--
-- Name: hearings scoped_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_update ON public.hearings FOR UPDATE USING (auth.case_write(case_id)) WITH CHECK (auth.case_write(case_id));


--
-- Name: invoices scoped_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_update ON public.invoices FOR UPDATE USING (auth.case_manage(case_id)) WITH CHECK (auth.case_manage(case_id));


--
-- Name: tasks scoped_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY scoped_update ON public.tasks FOR UPDATE USING (auth.case_write(case_id)) WITH CHECK (auth.case_write(case_id));


--
-- Name: statutes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.statutes ENABLE ROW LEVEL SECURITY;

--
-- Name: statutes statutes_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY statutes_insert ON public.statutes FOR INSERT WITH CHECK ((auth.app_role() = ANY (ARRAY['admin'::text, 'advocate'::text, 'paralegal'::text])));


--
-- Name: statutes statutes_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY statutes_read ON public.statutes FOR SELECT USING ((auth.uid() IS NOT NULL));


--
-- Name: task_alerts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.task_alerts ENABLE ROW LEVEL SECURITY;

--
-- Name: tasks; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY;

--
-- Name: trained_analysis_registry; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.trained_analysis_registry ENABLE ROW LEVEL SECURITY;

--
-- Name: trained_analysis_registry trained_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY trained_read ON public.trained_analysis_registry FOR SELECT USING (auth.doc_read(doc_id));


--
-- Name: users; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;

--
-- Name: users users_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY users_read ON public.users FOR SELECT USING (((user_id = auth.uid()) OR (auth.app_role() = 'admin'::text)));


--
-- Name: version_blobs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.version_blobs ENABLE ROW LEVEL SECURITY;

--
-- Name: document_versions version_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY version_read ON public.document_versions FOR SELECT USING (auth.doc_read(doc_id));


--
-- PostgreSQL database dump complete
--

\unrestrict 7MeQZxUrFOOl73iQknvfncp14h8UrJREGsm22mgmuySoDbHxJ6UXGfaK4BCOiUV

