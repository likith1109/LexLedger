import json
import shutil
import subprocess
from sqlalchemy import text
from .db import runtime_engine, mongo_client


def check_connections():
    result = {}
    try:
        with runtime_engine().connect() as connection:
            revision = connection.scalar(text("SELECT version_num FROM alembic_version"))
            crypto = connection.scalar(text("SELECT encode(digest('foundation', 'sha256'), 'hex')"))
            result["postgresql"] = {"ok": revision == "0013_read_policy_plans" and len(crypto) == 64,
                                    "revision": revision}
    except Exception:
        result["postgresql"] = {"ok": False, "detail": "Connection/schema check failed; run migrations."}
    try:
        with mongo_client() as client:
            client.admin.command("ping")
            result["mongodb"] = {"ok": True}
    except Exception:
        result["mongodb"] = {"ok": False, "detail": "Connection check failed."}
    return result


def tesseract_check():
    if not shutil.which("tesseract"):
        return {"ok": False, "languages": [], "missing": ["eng", "hin", "kan"]}
    run = subprocess.run(["tesseract", "--list-langs"], capture_output=True, text=True, check=True)
    languages = run.stdout.splitlines()[1:]
    missing = sorted({"eng", "hin", "kan"} - set(languages))
    return {"ok": not missing, "languages": languages, "missing": missing}


if __name__ == "__main__":
    checks = {**check_connections(), "tesseract": tesseract_check()}
    print(json.dumps(checks, indent=2))
    raise SystemExit(0 if all(item["ok"] for item in checks.values()) else 1)
