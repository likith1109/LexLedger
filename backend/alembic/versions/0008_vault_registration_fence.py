"""Fence SQL registration itself against cleanup, including non-HTTP callers."""
from alembic import op

revision='0008_vault_registration_fence'
down_revision='0007_integrity_digest'
branch_labels=None
depends_on=None


def upgrade():
    op.get_bind().exec_driver_sql("""
ALTER FUNCTION auth.register_upload(uuid) RENAME TO register_upload_internal;
CREATE FUNCTION auth.register_upload(id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE registered_doc uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended('vault:'||id::text,0));
 SELECT doc_id INTO registered_doc FROM vault.uploads WHERE upload_id=id AND state='registered';
 IF registered_doc IS NOT NULL AND NOT auth.doc_read(registered_doc) THEN
  RAISE EXCEPTION 'document access revoked' USING ERRCODE='42501'; END IF;
 RETURN auth.register_upload_internal(id);
END $$;
REVOKE EXECUTE ON FUNCTION auth.register_upload_internal(uuid) FROM PUBLIC,lexledger_runtime;
REVOKE EXECUTE ON FUNCTION auth.register_upload(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION auth.register_upload(uuid) TO lexledger_runtime;
""")


def downgrade():
    raise RuntimeError('Registration fencing downgrade is disabled.')
