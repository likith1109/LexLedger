"""Recoverable GridFS staging, narrow registration/actions, immutable integrity reports."""
from pathlib import Path
from alembic import op

revision = '0005_document_vault'
down_revision = '0004_party_link_guard'
branch_labels = None
depends_on = None


def upgrade():
    op.get_bind().exec_driver_sql(Path(__file__).with_suffix('.sql').read_text(),
                                 execution_options={'no_parameters': True})


def downgrade():
    raise RuntimeError('Evidence and report retention prevent destructive downgrade.')
