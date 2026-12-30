"""Start the local API and Vite briefly, verify HTTP and proxy, then stop both."""
import os
from pathlib import Path
import subprocess
import sys
import time
import urllib.request
import json

root = Path(__file__).resolve().parents[1]
processes = []


def get(url):
    with urllib.request.urlopen(url, timeout=10) as response:
        return response.read()


try:
    processes.append(subprocess.Popen(
        [sys.executable, "-m", "uvicorn", "app.main:app", "--host", "127.0.0.1", "--port", "58000"],
        cwd=root, env={**os.environ, "PYTHONPATH": str(root / "backend")},
        stdout=subprocess.DEVNULL, stderr=None))
    # Invoke Vite directly so the owned process can be terminated without an npm shell child.
    processes.append(subprocess.Popen(
        ["node", "node_modules/vite/bin/vite.js", "--host", "127.0.0.1", "--port", "5173"],
        cwd=root / "frontend", stdout=subprocess.DEVNULL, stderr=None))
    for _ in range(60):
        if any(process.poll() is not None for process in processes):
            raise RuntimeError("Smoke server exited; ensure ports 58000/5173 are free.")
        try:
            api = json.loads(get("http://127.0.0.1:58000/health/ready"))
            html = get("http://127.0.0.1:5173/")
            proxy = json.loads(get("http://127.0.0.1:5173/health/ready"))
            assert all(item["ok"] for item in api.values())
            assert proxy == api
            assert b"LexLedger" in html
            print("HTTP smoke passed: API readiness 200, Vite HTML 200, Vite→FastAPI proxy 200.")
            break
        except (OSError, ValueError):
            time.sleep(0.25)
    else:
        raise RuntimeError("Smoke servers did not become ready.")
finally:
    for process in processes:
        process.terminate()
    for process in processes:
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
