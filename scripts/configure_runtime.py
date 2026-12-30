"""Set an independent runtime-role password; write URL only into ignored .env."""
import os
from pathlib import Path
import secrets
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from app.config import ROOT, required
from app.db import engine
from sqlalchemy import text
from sqlalchemy.engine import make_url

path = ROOT / ".env"
existing = os.environ.get("RUNTIME_DATABASE_URL", "")
if existing and "replace_with" not in existing:
    print("Existing runtime credentials preserved.")
else:
    secret = secrets.token_urlsafe(32)
    with engine().begin() as c:
        # psycopg2 binds and quotes the password as data; it is never printed.
        c.exec_driver_sql("ALTER ROLE lexledger_runtime PASSWORD %s", (secret,))
    url = make_url(required("DATABASE_URL")).set(username="lexledger_runtime", password=secret)
    lines = [line for line in path.read_text().splitlines() if not line.startswith("RUNTIME_DATABASE_URL=")]
    lines.append("RUNTIME_DATABASE_URL=" + url.render_as_string(hide_password=False))
    path.write_text("\n".join(lines) + "\n")
    path.chmod(0o600)
    print("Configured independent restricted runtime credential in ignored .env (0600).")
