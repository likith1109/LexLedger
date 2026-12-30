CREATE SCHEMA vault;
REVOKE ALL ON SCHEMA vault FROM PUBLIC;
CREATE TABLE vault.uploads (
 upload_id uuid PRIMARY KEY,
 actor_id uuid NOT NULL REFERENCES users(user_id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='object'),
 sha256 text NOT NULL CHECK(sha256 ~ '^[0-9a-f]{64}$'),
 byte_size bigint NOT NULL CHECK(byte_size>0 AND byte_size<=20971520),
 mime_type text NOT NULL,
 filename text NOT NULL,
 state text NOT NULL DEFAULT 'staging' CHECK(state IN ('staging','registered','failed','cleaned')),
 case_id uuid REFERENCES cases(case_id), doc_id uuid, version integer,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(doc_id,version) REFERENCES document_versions(doc_id,version),
 CHECK((state='registered' AND case_id IS NOT NULL AND doc_id IS NOT NULL AND version IS NOT NULL)
    OR (state<>'registered' AND doc_id IS NULL AND version IS NULL AND case_id IS NULL))
);
CREATE INDEX uploads_recovery ON vault.uploads(state,updated_at);
CREATE TABLE version_blobs (
 doc_id uuid NOT NULL, version integer NOT NULL,
 gridfs_id uuid NOT NULL UNIQUE,
 filename text NOT NULL,
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(doc_id,version), FOREIGN KEY(doc_id,version) REFERENCES document_versions(doc_id,version)
);
ALTER TABLE version_blobs ENABLE ROW LEVEL SECURITY;
CREATE POLICY blob_read ON version_blobs FOR SELECT USING(auth.doc_read(doc_id));
CREATE TRIGGER blobs_immutable BEFORE UPDATE OR DELETE ON version_blobs FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER blobs_no_truncate BEFORE TRUNCATE ON version_blobs FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();
CREATE TABLE integrity_reports (
 report_id uuid PRIMARY KEY, doc_id uuid NOT NULL REFERENCES documents(doc_id),
 generated_by uuid NOT NULL REFERENCES users(user_id),
 recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 report_body text NOT NULL CHECK(jsonb_typeof(report_body::jsonb)='object'),
 sha256 text GENERATED ALWAYS AS (encode(digest(report_body,'sha256'),'hex')) STORED,
 CHECK(report_body::jsonb->>'doc_id'=doc_id::text),
 CHECK(report_body::jsonb->>'report_id'=report_id::text)
);
ALTER TABLE integrity_reports ENABLE ROW LEVEL SECURITY;
CREATE POLICY report_read ON integrity_reports FOR SELECT USING(auth.doc_read(doc_id));
CREATE TRIGGER reports_immutable BEFORE UPDATE OR DELETE ON integrity_reports FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER reports_no_truncate BEFORE TRUNCATE ON integrity_reports FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();

CREATE FUNCTION auth.upload_allowed(p jsonb) RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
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
CREATE FUNCTION auth.reserve_upload(id uuid,fp text,p jsonb,sha text,size bigint,mime text,name text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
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
CREATE FUNCTION auth.upload_status(id uuid) RETURNS text LANGUAGE sql STABLE SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT state FROM vault.uploads WHERE upload_id=id AND actor_id=auth.uid()
$$;
CREATE FUNCTION auth.fail_upload(id uuid) RETURNS void LANGUAGE sql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
 UPDATE vault.uploads SET state='failed',updated_at=clock_timestamp() WHERE upload_id=id AND actor_id=auth.uid() AND state<>'registered'
$$;
CREATE FUNCTION auth.register_upload(id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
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

CREATE FUNCTION auth.lock_document(target uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 IF NOT auth.doc_read(target) THEN RAISE EXCEPTION 'document not accessible' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.documents WHERE doc_id=target FOR UPDATE;
END $$;
CREATE FUNCTION auth.document_event(target uuid,v integer,kind text,info jsonb) RETURNS uuid
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE id uuid;
BEGIN
 PERFORM auth.lock_document(target);
 IF kind NOT IN ('viewed','downloaded','verified') OR jsonb_typeof(info)<>'object' THEN
  RAISE EXCEPTION 'invalid document action' USING ERRCODE='23514'; END IF;
 INSERT INTO public.custody_events(doc_id,version,action,actor_id,details)
 VALUES(target,v,kind,auth.uid(),info) RETURNING entry_id INTO id;
 RETURN id;
END $$;
CREATE FUNCTION auth.save_report(id uuid,target uuid,body text) RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 PERFORM auth.lock_document(target);
 INSERT INTO public.integrity_reports(report_id,doc_id,generated_by,report_body) VALUES(id,target,auth.uid(),body);
END $$;
GRANT SELECT ON version_blobs,integrity_reports TO lexledger_runtime;
REVOKE ALL ON ALL TABLES IN SCHEMA vault FROM PUBLIC,lexledger_runtime;
REVOKE EXECUTE ON FUNCTION auth.upload_allowed(jsonb),auth.reserve_upload(uuid,text,jsonb,text,bigint,text,text),
 auth.upload_status(uuid),auth.fail_upload(uuid),auth.register_upload(uuid),auth.lock_document(uuid),
 auth.document_event(uuid,integer,text,jsonb),auth.save_report(uuid,uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.upload_allowed(jsonb),auth.reserve_upload(uuid,text,jsonb,text,bigint,text,text),
 auth.upload_status(uuid),auth.fail_upload(uuid),auth.register_upload(uuid),auth.lock_document(uuid),
 auth.document_event(uuid,integer,text,jsonb),auth.save_report(uuid,uuid,text),verify_custody(uuid),custody_hash(custody_events) TO lexledger_runtime;
-- Still no INSERT/UPDATE/DELETE/TRUNCATE grants on versions, custody, blobs, reports or outbox.
