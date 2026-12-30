"""One command for the local Phase 5 API and Vite; Ctrl-C stops both."""
import os
from pathlib import Path
import subprocess
import sys
import time

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'backend'))
from app.db import runtime_engine

runtime_engine()  # Fail before launch if the runtime role is not safely configured.
children = []
try:
    children.append(subprocess.Popen([sys.executable, '-m', 'uvicorn', 'app.main:app', '--host', '127.0.0.1', '--port', '58000'],
                                    cwd=root, env={**os.environ, 'PYTHONPATH': str(root / 'backend')}))
    children.append(subprocess.Popen(['node', 'node_modules/vite/bin/vite.js', '--host', '127.0.0.1', '--port', '5173'], cwd=root / 'frontend'))
    print('LexLedger: http://127.0.0.1:5173  | API docs: http://127.0.0.1:58000/docs', flush=True)
    while all(p.poll() is None for p in children):
        time.sleep(0.5)
except KeyboardInterrupt:
    pass
finally:
    for p in children:
        if p.poll() is None:
            p.terminate()
    for p in children:
        try:
            p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            p.kill()
