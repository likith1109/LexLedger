"""Allow the pure bytea digest used by the existing custody-hash verifier."""
from alembic import op

revision='0007_integrity_digest'
down_revision='0006_vault_binding'
branch_labels=None
depends_on=None


def upgrade():
    op.execute('GRANT EXECUTE ON FUNCTION digest(bytea,text) TO lexledger_runtime')
    op.execute("""ALTER TABLE integrity_reports ADD CONSTRAINT report_identity_required CHECK(
      (report_body::jsonb->>'doc_id') IS NOT DISTINCT FROM doc_id::text
      AND (report_body::jsonb->>'report_id') IS NOT DISTINCT FROM report_id::text
      AND (report_body::jsonb->>'generated_by') IS NOT DISTINCT FROM generated_by::text)""")


def downgrade():
    raise RuntimeError('Integrity enforcement downgrade is disabled.')
