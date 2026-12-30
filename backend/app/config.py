import os
from pathlib import Path
from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parents[2]
load_dotenv(ROOT / ".env")


def required(name: str) -> str:
    value = os.environ.get(name)
    if not value or value.startswith("replace_with"):
        raise RuntimeError(f"Configure {name} in .env; see README.md")
    return value
