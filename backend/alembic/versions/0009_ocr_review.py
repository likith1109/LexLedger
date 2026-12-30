"""Leased OCR jobs, source-bound results, advocate decisions and append-only audit."""
from pathlib import Path
from alembic import op

revision='0009_ocr_review'
down_revision='0008_vault_registration_fence'
branch_labels=None
depends_on=None


def upgrade():
    c=op.get_bind()
    # Retain every old status edge; only the authorized replay function sets this local flag.
    definition=c.exec_driver_sql("SELECT pg_get_functiondef('enforce_transition()'::regprocedure)").scalar()
    definition=definition.replace("IF NEW.status = OLD.status THEN RETURN NEW; END IF;", """IF NEW.status = OLD.status THEN RETURN NEW; END IF;
 IF TG_TABLE_NAME='job_outbox' AND OLD.status='succeeded' AND NEW.status='queued'
 AND current_setting('lexledger.replay',true)='authorized' THEN RETURN NEW; END IF;""")
    c.exec_driver_sql(definition,execution_options={'no_parameters':True})
    c.exec_driver_sql(Path(__file__).with_suffix('.sql').read_text(),execution_options={'no_parameters':True})


def downgrade():
    raise RuntimeError('OCR provenance and review history must be retained.')
