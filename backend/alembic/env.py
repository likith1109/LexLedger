from alembic import context
from app.db import engine

# Migrations are the schema authority. Autogeneration is deliberately disabled.
if context.is_offline_mode():
    raise RuntimeError("Run migrations online against PostgreSQL.")
with engine().connect() as connection:
    context.configure(connection=connection, target_metadata=None)
    with context.begin_transaction():
        context.run_migrations()
