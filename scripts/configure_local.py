"""Generate local-only credentials without overwriting an existing environment."""
from pathlib import Path
import os
import secrets

root = Path(__file__).resolve().parents[1]
password, mongo_password, key, demo = (secrets.token_urlsafe(32) for _ in range(4))
content = f"""POSTGRES_USER=lexledger
POSTGRES_PASSWORD={password}
POSTGRES_DB=lexledger
POSTGRES_PORT=55432
DATABASE_URL=postgresql+psycopg2://lexledger:{password}@127.0.0.1:55432/lexledger
MONGO_USER=lexledger
MONGO_PASSWORD={mongo_password}
MONGO_PORT=57017
MONGO_URI=mongodb://lexledger:{mongo_password}@127.0.0.1:57017/?authSource=admin
MONGO_DB=lexledger
PII_KEY={key}
DEMO_PASSWORD={demo}
"""
try:
    fd = os.open(root / ".env", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
except FileExistsError:
    print("Existing .env preserved.")
else:
    with os.fdopen(fd, "w") as handle:
        handle.write(content)
    print("Created .env with random local credentials (mode 0600).")
