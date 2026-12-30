"""Optional case-scoped worker consumption for reproducible local demos."""
from alembic import op
revision='0010_worker_scope'
down_revision='0009_ocr_review'
branch_labels=None
depends_on=None

def upgrade():
    op.get_bind().exec_driver_sql("""
CREATE FUNCTION ocr.claim_case(target uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
 SET search_path=pg_catalog,public,pg_temp AS $$ DECLARE id uuid; BEGIN
 SELECT j.job_id INTO id FROM public.job_outbox j JOIN public.documents d USING(doc_id)
 WHERE d.case_id=target AND j.job_type='ocr_analysis' AND j.available_at<=clock_timestamp()
 AND (j.status='queued' OR (j.status='failed' AND j.attempts<3) OR (j.status='processing' AND j.lease_expires_at<clock_timestamp()))
 ORDER BY j.available_at,j.job_id LIMIT 1;
 IF id IS NULL THEN RETURN NULL; END IF;
 RETURN ocr.claim(id);
END $$;
REVOKE EXECUTE ON FUNCTION ocr.claim_case(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ocr.claim_case(uuid) TO lexledger_worker;
""")

def downgrade():raise RuntimeError('Worker schema is retained.')
