"""Initial normalized relational foundation, database invariants and ledger."""
from pathlib import Path
from alembic import op

revision = "0001_foundation"
down_revision = None
branch_labels = None
depends_on = None


def upgrade():
    op.get_bind().exec_driver_sql(Path(__file__).with_suffix(".sql").read_text(), execution_options={"no_parameters": True})


def downgrade():
    raise RuntimeError("Destructive downgrade disabled. Restore a tested backup or use a fresh demo database.")
