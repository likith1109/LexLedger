DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='lexledger_worker') THEN CREATE ROLE lexledger_worker LOGIN; END IF;
END $$;
ALTER ROLE lexledger_worker NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS;
CREATE SCHEMA ocr;
REVOKE ALL ON SCHEMA ocr FROM PUBLIC;
GRANT USAGE ON SCHEMA ocr TO lexledger_worker;
ALTER TABLE job_outbox ADD COLUMN lease_token uuid, ADD COLUMN lease_expires_at timestamptz,
 ADD COLUMN language text NOT NULL DEFAULT 'eng' CHECK(language IN ('eng','hin','kan','eng+hin+kan')),
 ADD COLUMN completed_at timestamptz;
CREATE TABLE analysis_results (
 analysis_key text PRIMARY KEY, doc_id uuid NOT NULL, version integer NOT NULL, sha256 text NOT NULL,
 pipeline_version text NOT NULL, language text NOT NULL, result_sha256 text NOT NULL CHECK(result_sha256 ~ '^[0-9a-f]{64}$'),
 job_id uuid NOT NULL REFERENCES job_outbox(job_id), recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(doc_id,version,sha256) REFERENCES document_versions(doc_id,version,sha256),
 UNIQUE(doc_id,version,sha256,pipeline_version,language)
);
ALTER TABLE analysis_results ENABLE ROW LEVEL SECURITY;
CREATE POLICY analysis_read ON analysis_results FOR SELECT USING(auth.doc_read(doc_id));
CREATE TRIGGER analysis_immutable BEFORE UPDATE OR DELETE ON analysis_results FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER analysis_no_truncate BEFORE TRUNCATE ON analysis_results FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();
ALTER TABLE pending_facts ADD COLUMN analysis_key text REFERENCES analysis_results(analysis_key),
 ADD COLUMN candidate_key text, ADD COLUMN extraction_method text, ADD COLUMN source_excerpt text,
 ADD COLUMN confidence_available boolean NOT NULL DEFAULT false;
CREATE UNIQUE INDEX fact_analysis_candidate ON pending_facts(analysis_key,candidate_key) WHERE analysis_key IS NOT NULL;
ALTER TABLE pending_facts ADD CONSTRAINT analysis_fact_shape CHECK(analysis_key IS NULL OR
 (candidate_key IS NOT NULL AND length(source_excerpt)>0 AND extraction_method IS NOT NULL
 AND (status='pending' OR (review_reason IS NOT NULL AND length(trim(review_reason))>0))));

CREATE TABLE activity_events (
 event_id uuid PRIMARY KEY DEFAULT gen_random_uuid(), actor_id uuid REFERENCES users(user_id),
 principal text NOT NULL CHECK(principal IN ('user','worker','reconciler')),
 case_id uuid REFERENCES cases(case_id), doc_id uuid REFERENCES documents(doc_id), version integer,
 action text NOT NULL, details jsonb NOT NULL DEFAULT '{}', recorded_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
ALTER TABLE activity_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY activity_read ON activity_events FOR SELECT USING(
 (case_id IS NULL AND auth.app_role()='admin') OR
 (auth.case_read(case_id) AND (doc_id IS NULL OR auth.doc_read(doc_id))));
CREATE TRIGGER activity_immutable BEFORE UPDATE OR DELETE ON activity_events FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER activity_no_truncate BEFORE TRUNCATE ON activity_events FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();
CREATE TABLE ocr.audit_deliveries(event_id uuid PRIMARY KEY REFERENCES activity_events(event_id),body_sha256 text NOT NULL,delivered_at timestamptz NOT NULL DEFAULT clock_timestamp());

CREATE FUNCTION auth.can_review(target uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT coalesce(auth.app_role()='advocate' AND auth.case_write(target) AND EXISTS(
 SELECT 1 FROM public.advocates a JOIN public.case_advocate ca USING(advocate_id)
 WHERE a.user_id=auth.uid() AND ca.case_id=target AND ca.valid_from<=current_date
 AND (ca.valid_to IS NULL OR ca.valid_to>current_date)),false)
$$;
CREATE FUNCTION auth.log_activity(cid uuid,did uuid,v integer,kind text,info jsonb) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 IF auth.uid() IS NULL OR (cid IS NOT NULL AND NOT auth.case_read(cid))
 OR (did IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.documents WHERE doc_id=did AND case_id=cid AND auth.doc_read(doc_id))) THEN
  RAISE EXCEPTION 'activity access denied' USING ERRCODE='42501'; END IF;
 INSERT INTO public.activity_events(actor_id,principal,case_id,doc_id,version,action,details)
 VALUES(auth.uid(),'user',cid,did,v,kind,info);
END $$;

CREATE FUNCTION auth.ocr_jobs(target uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('job_id',job_id,'version',version,'sha256',sha256,
 'state',CASE status WHEN 'succeeded' THEN 'completed' ELSE status END,'attempts',attempts,'language',language,
 'last_error',last_error,'completed_at',completed_at) ORDER BY version),'[]')
 FROM public.job_outbox WHERE doc_id=target AND job_type='ocr_analysis' AND auth.doc_read(target)
$$;
CREATE FUNCTION auth.requeue_ocr(target uuid,v integer,lang text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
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

CREATE FUNCTION ocr.claim(target uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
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
CREATE FUNCTION ocr.heartbeat(id uuid,token uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 UPDATE public.job_outbox SET lease_expires_at=clock_timestamp()+interval '10 minutes'
 WHERE job_id=id AND lease_token=token AND status='processing' AND lease_expires_at>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'worker lease lost' USING ERRCODE='23514'; END IF;
END $$;
CREATE FUNCTION ocr.fail(id uuid,token uuid,message text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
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
CREATE FUNCTION ocr.finish(id uuid,token uuid,key text,result_hash text,p jsonb) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE j public.job_outbox; cid uuid; source uuid; candidate jsonb; old_hash text;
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

CREATE OR REPLACE FUNCTION guard_hearing_fact() RETURNS trigger LANGUAGE plpgsql AS $$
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
CREATE FUNCTION auth.review_fact(id uuid,decision text,reason text,target uuid,expected uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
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

CREATE FUNCTION auth.hearing_context(target uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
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
CREATE FUNCTION auth.history_at(target uuid,effective_time timestamptz,known_time timestamptz) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE r public.hearing_date_revisions; cid uuid;
BEGIN
 SELECT case_id INTO cid FROM public.hearings WHERE hearing_id=target;
 IF NOT auth.case_read(cid) THEN RETURN NULL; END IF;
 SELECT * INTO r FROM public.hearing_date_revisions WHERE hearing_id=target AND effective_at<=effective_time AND recorded_at<=known_time
 ORDER BY effective_at DESC,recorded_at DESC LIMIT 1;
 IF NOT FOUND OR (r.doc_id IS NOT NULL AND NOT auth.doc_read(r.doc_id)) THEN RETURN NULL; END IF;
 RETURN to_jsonb(r);
END $$;

CREATE FUNCTION ocr.audit_pending() RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT to_jsonb(a) FROM public.activity_events a LEFT JOIN ocr.audit_deliveries d USING(event_id)
 WHERE d.event_id IS NULL ORDER BY a.recorded_at LIMIT 100
$$;
CREATE FUNCTION ocr.audit_ack(id uuid,sha text) RETURNS void LANGUAGE sql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 INSERT INTO ocr.audit_deliveries(event_id,body_sha256) VALUES(id,sha) ON CONFLICT DO NOTHING
$$;
GRANT SELECT ON analysis_results,activity_events TO lexledger_runtime;
REVOKE ALL ON ALL TABLES IN SCHEMA ocr FROM PUBLIC,lexledger_worker,lexledger_runtime;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA ocr FROM PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA ocr TO lexledger_worker;
REVOKE EXECUTE ON FUNCTION auth.can_review(uuid),auth.log_activity(uuid,uuid,integer,text,jsonb),auth.ocr_jobs(uuid),
 auth.requeue_ocr(uuid,integer,text),auth.review_fact(uuid,text,text,uuid,uuid),auth.hearing_context(uuid),auth.history_at(uuid,timestamptz,timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.can_review(uuid),auth.log_activity(uuid,uuid,integer,text,jsonb),auth.ocr_jobs(uuid),
 auth.requeue_ocr(uuid,integer,text),auth.review_fact(uuid,text,text,uuid,uuid),auth.hearing_context(uuid),auth.history_at(uuid,timestamptz,timestamptz) TO lexledger_runtime;
