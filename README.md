# LexLedger · RVCE DBMS (CD252IA)

## Features

Phase 5 local synthetic demonstrator: five-role case management, PostgreSQL RLS, a versioned
GridFS vault and custody chain, real OCR, source-backed advocate approval and hearing history,
permission-filtered search, small trained synthetic models, predictions and approved reports.
All data is fictitious. This checkpoint has explicitly recorded partial requirements; it is not
a production legal system or a claim that all 28 requirements are complete.

- [Requirements matrix](docs/requirements-matrix.md) and [actual final verification/open items](docs/phase5-verification.md).
- [Final ER diagram](docs/final-er.svg) ([PDF](docs/final-er.pdf)), [Mermaid source](docs/final-er.mmd), [relational catalog](docs/relational-schema.md), [schema/normalization](docs/schema.md).
- [Runnable SQL examples](docs/sql-examples.sql), [schema-only SQL snapshot](docs/final-schema.sql), [five-minute viva](docs/viva-script.md).
- [Phase 4 correction demo/worker protocol](docs/phase4-ocr-review.md), [vault](docs/phase3-vault.md), [role policy](docs/phase2-access.md).
- [Synopsis extensions](docs/synopsis-extensions.md), including external Merkle anchoring, are tracked separately.

## Tech stack

The React and TypeScript frontend calls a Python FastAPI backend. PostgreSQL enforces row-level access, Alembic manages migrations, and MongoDB GridFS stores document versions. Tesseract handles OCR.

## Fedora/Linux prerequisites

Target Python 3.11, uv, Node 22.12+, npm, Git, Tesseract, Poppler, fontconfig, Graphviz and Docker
Compose or rootless Podman with a Docker Compose client. Backend/npm packages are locked.

```bash
sudo dnf install python3.11 uv nodejs npm git podman docker-compose tesseract tesseract-langpack-eng tesseract-langpack-hin tesseract-langpack-kan poppler-utils fontconfig graphviz
node --version
python3.11 --version
tesseract --list-langs
fc-match 'Noto Sans'
fc-match 'Noto Sans Devanagari'
fc-match 'Noto Sans Kannada'
```

Install the matching Noto font packages if fc-match substitutes another family. A GPU is not
needed for these small CPU models. A Docker Compose client must expose `docker compose`; use
`docker-compose` instead if that is your distribution's packaged command.

## Exact fresh local setup

Run from repository root. Start your Docker daemon, or leave this rootless Podman service in a
separate terminal and export DOCKER_HOST in terminals running Compose:

```bash
podman system service --time=0 unix:///tmp/lexledger-podman.sock
```

```bash
export DOCKER_HOST=unix:///tmp/lexledger-podman.sock
python3 scripts/configure_local.py
docker compose up -d --wait
uv venv --python python3.11 .venv
uv pip sync --python .venv/bin/python backend/requirements.lock
npm ci --prefix frontend
.venv/bin/alembic -c backend/alembic.ini upgrade head
.venv/bin/python scripts/configure_runtime.py
.venv/bin/python scripts/configure_worker.py
PYTHONPATH=backend .venv/bin/python -m app.seed_phase2
PYTHONPATH=backend .venv/bin/python -m app.import_demo_blobs
.venv/bin/python scripts/make_demo_pdfs.py
.venv/bin/python scripts/make_scanned_fixtures.py
PYTHONPATH=backend .venv/bin/python -m app.ml_models
PYTHONPATH=backend .venv/bin/python -m app.seed_phase4
PYTHONPATH=backend .venv/bin/python -m app.seed_phase5
PYTHONPATH=backend .venv/bin/python -m app.checks
```

For Docker Engine do not set DOCKER_HOST. Head is `0013_read_policy_plans`.
configure_local preserves existing .env; runtime/worker scripts preserve their independent logins.
Never use DATABASE_URL (migration owner) as the API or worker URL. API uses RUNTIME_DATABASE_URL;
worker uses WORKER_DATABASE_URL. .env and generated models, files, backups and test artifacts under
data/ are ignored. Keep PII_KEY and backups private. Do not reset volumes or rotate database
passwords merely by editing .env after initialization. Defaults are PostgreSQL 127.0.0.1:55432
and MongoDB 127.0.0.1:57017. Compose is for databases; full app containers remain unverified.

If system Hindi/Kannada packages are unavailable, the tested local alternative is:

```bash
.venv/bin/python scripts/download_ocr_packs.py
.venv/bin/python scripts/configure_ocr.py
PYTHONPATH=backend .venv/bin/python scripts/verify_languages.py
```

The installer uses official tessdata_fast downloads, checks recorded SHA-256s and keeps them in
ignored data/tessdata. It copies English from the system package. All three languages were tested;
Hindi/Kannada recognition probes are separate from the currently English-only fact rules.
Model artifacts are generated from repository synthetic training code, loaded only from the local
operator-controlled path and checked against their manifest digest. Never load uploaded pickles.

## Launch and demonstration

Terminal 1, repository root:

```bash
.venv/bin/python scripts/run_local.py
```

Terminal 2, for the preserved OCR correction demo:

```bash
PYTHONPATH=backend .venv/bin/python -m app.ocr_worker --case-id 53c0d03e-e6f3-57c9-b7f8-a5973426e650
```

Open http://127.0.0.1:5173. API docs: http://127.0.0.1:58000/docs.
Print the exact local credentials without putting them in Git:

```bash
.venv/bin/python scripts/demo_logins.py
```

Accounts are admin/advocate/paralegal/client/auditor @lexledger.example.invalid. Use the advocate
for PH4-OCR-DEMO and PH5-SYNTHETIC-CORPUS. In Search & precedents, semantic query
“property owner forced the occupant out before giving any notice” retrieves the fictitious tenant
notice source; open the exact cited version/page. A client cannot retrieve privileged/unrelated
sources or their counts. Documents expose trained analysis and similar synthetic precedents.
PH5-SYNTHETIC-CORPUS shows advisory predictions; dates outside training support show no prediction.
Deadlines & reports accepts supported report intents and downloads permission-filtered CSV.

For scanned correction steps, use [the Phase 4 guide](docs/phase4-ocr-review.md): upload
`data/scanned-fixtures/order-v1-eng-scanned.pdf`, approve 12 March; upload v2 proposing 19 March,
confirm cause list still 12 while pending; approve v2 and query both source-backed historical dates.
Seeds never reset prior decisions. To repeat, create a fresh synthetic case with an assigned
advocate and one hearing, or use the isolated clean checkpoint below. Raw files are capped at
20 MiB, OCR at 20 PDF pages. Source files keep their document ACL; display redaction is not a
sanitized replacement PDF. Use standard classification only for material its members may read.

Omit --case-id for the normal global worker. Stop it before the preserved integration suite,
whose original fixture jobs intentionally remain queued. Ctrl-C stops each owned process.
Database volumes persist; `docker compose stop` retains them. Never run `down -v` on needed data.

## Tests, clean replay and operations

```bash
PYTHONPATH=backend .venv/bin/pytest backend/tests -q
npm run build --prefix frontend
PYTHONPATH=backend .venv/bin/python scripts/evaluate_models.py
PYTHONPATH=backend .venv/bin/python scripts/sql_examples.py advocate
```

With app running, browser tests require installed /usr/bin/google-chrome and this working directory:

```bash
cd frontend
node node_modules/@playwright/test/cli.js test
```

Full isolated clean verification (same host/containers, requires DB-owner create-database access
and Podman CLI; existing databases, passwords, seed rows and demo metadata are preserved):

```bash
PYTHONPATH=backend .venv/bin/python scripts/ops_checkpoint.py
```

It creates uniquely named disposable PostgreSQL/Mongo stores, applies every migration, seeds,
runs the full suites including real scanned correction, tests a normal worker across two cases,
checks trusted local HTTPS/Secure cookie, takes a quiescent coordinated backup and restores to
another NEW store. All SQL/Mongo row fingerprints must match. Evidence is in ignored
`data/phase5-clean/`; disposable stores are retained for inspection. It uses ports 5184, 58004,
58944 and stops its own servers. Runtime/worker roles are cluster-wide but passwords are preserved.
This tests clean databases, not a clean OS or independently provisioned machine.

Report-only cross-store diagnostics and lock-safe staged-file cleanup:

```bash
PYTHONPATH=backend .venv/bin/python -m app.reconcile
PYTHONPATH=backend .venv/bin/python -m app.vault_recovery --older-than-seconds 3600
```

Coordinated backups require API/workers/other writers stopped first. Dumps include private data
and sessions and must stay in ignored private storage. Restore always creates new stores:

```bash
PYTHONPATH=backend .venv/bin/python scripts/backup_store.py backup --directory data/backups/manual-checkpoint --quiescent
PYTHONPATH=backend .venv/bin/python scripts/backup_store.py restore --directory data/backups/manual-checkpoint
```

Production TLS for all traffic, rotated secrets, monitored regular backup/reconciliation schedules,
real legal models/evaluation, Windows and non-Chrome QA remain open in the matrix. The TLS drill
uses an explicitly trusted short-lived local certificate, not production certificate management.
