"""Evidence-backed, effective/recorded-time hearing-date corrections."""
from pathlib import Path
from alembic import op

revision = "0002_hearing_history"
down_revision = "0001_foundation"
branch_labels = None
depends_on = None


def upgrade():
    op.get_bind().exec_driver_sql(
        Path(__file__).with_suffix(".sql").read_text(),
        execution_options={"no_parameters": True},
    )


def downgrade():
    raise RuntimeError("Hearing history is retained; destructive downgrade is disabled.")
