"""Print local fictitious account credentials only on explicit local invocation."""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'backend'))
from app.config import required

for role in ('admin', 'advocate', 'paralegal', 'client', 'auditor'):
    print(f'{role}: {role}@lexledger.example.invalid')
print('Local demo password (all five):', required('DEMO_PASSWORD'))
