"""Recheck replay access and bind new upload events to their version digest."""
from alembic import op

revision='0006_vault_binding'
down_revision='0005_document_vault'
branch_labels=None
depends_on=None


def upgrade():
    op.get_bind().exec_driver_sql("""
CREATE FUNCTION auth.guard_upload_replay() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ BEGIN
 IF OLD.state='registered' AND auth.uid() IS NOT NULL AND NOT auth.doc_read(OLD.doc_id) THEN
  RAISE EXCEPTION 'document access revoked' USING ERRCODE='42501'; END IF;
 RETURN NEW;
END $$;
-- Reservation can return without UPDATE, so wrap its existing implementation with a gate.
ALTER FUNCTION auth.reserve_upload(uuid,text,jsonb,text,bigint,text,text) RENAME TO reserve_upload_internal;
CREATE FUNCTION auth.reserve_upload(id uuid,fp text,p jsonb,sha text,size bigint,mime text,name text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE registered_doc uuid;
BEGIN
 SELECT doc_id INTO registered_doc FROM vault.uploads WHERE upload_id=id AND state='registered';
 IF registered_doc IS NOT NULL AND NOT auth.doc_read(registered_doc) THEN
  RAISE EXCEPTION 'document access revoked' USING ERRCODE='42501'; END IF;
 RETURN auth.reserve_upload_internal(id,fp,p,sha,size,mime,name);
END $$;
REVOKE EXECUTE ON FUNCTION auth.reserve_upload_internal(uuid,text,jsonb,text,bigint,text,text) FROM lexledger_runtime,PUBLIC;
REVOKE EXECUTE ON FUNCTION auth.reserve_upload(uuid,text,jsonb,text,bigint,text,text),auth.guard_upload_replay() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.reserve_upload(uuid,text,jsonb,text,bigint,text,text) TO lexledger_runtime;
CREATE TRIGGER upload_replay_guard BEFORE UPDATE ON vault.uploads FOR EACH ROW EXECUTE FUNCTION auth.guard_upload_replay();
CREATE OR REPLACE FUNCTION version_side_effects() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
 INSERT INTO custody_events(doc_id,version,action,actor_id,details)
 VALUES(NEW.doc_id,NEW.version,'uploaded',NEW.uploaded_by,
 jsonb_build_object('sha256',NEW.sha256,'byte_size',NEW.byte_size,'storage_key',NEW.storage_key));
 INSERT INTO job_outbox(doc_id,version,sha256,job_type) VALUES(NEW.doc_id,NEW.version,NEW.sha256,'ocr_analysis');
 RETURN NEW;
END $$;
""")


def downgrade():
    raise RuntimeError('Evidence binding downgrade is disabled.')
