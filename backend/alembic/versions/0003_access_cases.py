"""Phase 2 authentication, RLS, manual history and operational views."""
from pathlib import Path
from alembic import op

revision = "0003_access_cases"
down_revision = "0002_hearing_history"
branch_labels = None
depends_on = None


def upgrade():
    op.get_bind().exec_driver_sql(Path(__file__).with_suffix(".sql").read_text(),
                                 execution_options={"no_parameters": True})


def downgrade():
    raise RuntimeError("Restore a tested backup; access/history downgrade is intentionally disabled.")
