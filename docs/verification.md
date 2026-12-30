# Phase 5 final local checkpoint

[Actual Phase 5 results and limits](phase5-verification.md): migration 0013, **85 integration tests**
and **11 Chrome tests**, all-three-language OCR probes, fresh scanned correction replay, normal
multi-case worker, local HTTPS and matching 32-table/five-collection backup/restore fingerprints.
The matrix deliberately retains partial requirements. Historical checkpoint logs follow.

# Current checkpoint: Phase 4

See [OCR/review guide and actual results](phase4-ocr-review.md): forward migrations 0009–0011,
**77 passed, 2 optional language skips**; **9 real Chrome checks passed**; TypeScript/Vite build
passed. English image-only OCR was verified. Hindi/Kannada packs are absent and not claimed.
Final report-only reconciliation after draining audit deliveries found **0 issues and 0 pending**
across **117 registered blobs, 21 analyses and 254 delivered audits**. The diagnostic itself
appends a subsequent activity event, delivered on the next worker pass. PostgreSQL/Mongo probes
passed at head 0011_analysis_custody; all five original accounts remain. Tests use synthetic data,
including restored fault fixtures. Historical checkpoint logs follow.

# Phase 1 verification log

**Phase 3 checkpoint results:** [vault protocol, browser demo and verification](phase3-vault.md):
70 integration tests and 7 real Chrome tests pass at head 0008_vault_registration_fence. Earlier
checkpoint results below are historical; original seed and evidence rows remain unchanged.

**Phase 2 checkpoint results:** [access policy, commands and verification](phase2-access.md):
59 integration tests and 5 real Chrome tests pass at head 0004_party_link_guard.
The earlier results below are retained as historical checkpoint evidence.

Subsequent schema checkpoint: [evidence-backed hearing-date corrections](hearing-date-corrections.md).
Forward migration `0002_hearing_history` is now applied. All original seed values are preserved;
the current combined suite passes **42 tests**. The phase 1 commands/results below are retained
as the historical foundation log, including its earlier revision and test totals.

Executed on Fedora Linux, 2026-11-19. Source documents were inspected before edits using
pdftotext, DOCX XML extraction and visual inspection of the ER PNG. They were not modified.
This log records actual commands and outcomes, not merely suggested commands.

## Environment and setup

| Command (repository root unless indicated) | Observed result |
|---|---|
| `git status --short` (initial) | Not a Git repository; empty .git placeholder. |
| `git init` | Initialized empty Git repository. No commit or remote created. |
| `python3 --version`; `node --version`; `npm --version` | Host Python 3.14.10, Node 22.23.1, npm 10.9.8. Backend deliberately uses installed Python 3.11.18 instead of host default. |
| `docker info` | User cannot access /var/run/docker.sock, including outside the sandbox. |
| `podman info` | Rootless Podman 5.8.9 available outside sandbox. |
| `podman system service --time=0 unix:///tmp/lexledger-podman.sock` | Started rootless Compose-compatible API for initial database startup. Session restart later ended this API process; database containers survived. Restart service as in README for further Compose commands. |
| `python3 scripts/configure_local.py` | Created ignored .env with independent random local secrets, mode 0600; no secrets printed. |
| `DOCKER_HOST=unix:///tmp/lexledger-podman.sock docker compose up -d --wait` | Pulled postgres:17.6 and mongo:7.0.24; created named volumes/network; both containers healthy. |
| `UV_CACHE_DIR=/tmp/lexledger-uv-cache uv venv --python /usr/bin/python3.11 .venv` | Created Python 3.11 environment. Cache redirected to writable /tmp. |
| `UV_CACHE_DIR=/tmp/lexledger-uv-cache uv pip compile backend/requirements.in --python-version 3.11 -o backend/requirements.lock` | Resolved and locked 28 backend/test packages. |
| `UV_CACHE_DIR=/tmp/lexledger-uv-cache uv pip sync --python .venv/bin/python backend/requirements.lock` | Installed 28 packages. Hardlink fallback to copy was harmless. |
| `npm install --prefix frontend --cache /tmp/lexledger-npm-cache` | Installed dependencies and produced package-lock.json. |
| `npm audit --prefix frontend --cache /tmp/lexledger-npm-cache --json` | Found Vite 6.4.1 advisories; identified fixed version. |
| `npm install --prefix frontend --save-dev --save-exact vite@6.4.6 --cache /tmp/lexledger-npm-cache` | Updated exact pin and lock; audit reported **0 vulnerabilities**. |

Network access to package registries and database sockets was blocked inside the tool sandbox;
the corresponding commands were rerun with native execution approval. This is an execution
environment restriction, not an application fallback to SQLite/mocks. All database tests used
actual PostgreSQL, and readiness used actual MongoDB. A session restart interrupted some work;
container state and source were checked before resuming.

## Migration, seed and checks

| Command | Observed result |
|---|---|
| `.venv/bin/alembic -c backend/alembic.ini upgrade head` | Exit 0; revision **0001_foundation** applied to PostgreSQL 17.6 (Debian 17.6-2.pgdg13+1). pgcrypto and btree_gist installed. |
| `PYTHONPATH=backend .venv/bin/python -m app.seed` | First attempt rolled back entirely on seed helper name-argument collision; fixed helper, rerun succeeded: **38 rows added**, plus automatic custody/outbox rows. No partial failed seed remained. |
| `PYTHONPATH=backend .venv/bin/pytest backend/tests -q` (initial) | Run before seed fix: failed because demo rows were absent. After seed fix: **29 passed**. Final expanded suite: **30 passed, 1 warning in 3.05s**. |
| Seed called again by `test_seed_repeatability` | No new rows, selected relation counts identical; existing data and immutable ledger preserved. |
| `PYTHONPATH=backend .venv/bin/python -m app.checks` | PostgreSQL ok/revision 0001_foundation; MongoDB authenticated ping ok; Tesseract eng present, **hin and kan missing**. Overall exit 1 correctly reports incomplete OCR prerequisites. |
| `npm run build --prefix frontend` | TypeScript and Vite 6.4.6 build passed; 26 modules; JS ~145.89 kB (~47.16 kB gzip). |
| `.venv/bin/python scripts/smoke_http.py` | First attempt found existing service on port 8000. Moved API and Vite proxy to project-specific 58000; rerun passed: API readiness **200**, Vite HTML **200**, Vite→FastAPI health proxy **200**. Both owned test servers stopped cleanly. |
| `git check-ignore .env .venv frontend/node_modules frontend/dist` | All four paths ignored. |
| `git diff --check` | Exit 0. |
| Python traceability/secret scan over matrix and `git ls-files --others --exclude-standard` | All 16 FR and 12 NFR IDs present exactly once; none of the four generated local secrets occur in unignored files. 31 created source/config/doc files, excluding the original references. |

The warning is Starlette TestClient referring to a deprecated AnyIO BlockingPortal alias.
It did not affect test results. Windows, production dependencies and full security review
were not certified by the successful build or npm audit.

## Demo inventory after tests (rolled-back test writes do not remain)

| Relation | Rows | Relation | Rows |
|---|---:|---|---:|
| users | 5 | advocates | 1 |
| courts | 1 | cases | 2 |
| case_access | 10 | case_advocate | 2 |
| parties | 2 | party_contacts | 4 |
| case_party | 2 | statutes | 1 |
| case_statute | 1 | hearings | 1 |
| tasks | 1 | invoices | 1 |
| payments | 1 | documents | 1 |
| document_versions | 1 | custody_events | 1 |
| pending_facts | 1 | job_outbox | 1 |

alembic_version also has one row. Counts were read from pg_tables and SELECT count(*) through
SQLAlchemy. A synthetic hearing on 2026-02-10 with next date 2026-03-03 derives **21 days**;
invoice_balances shows **partial**, paid 400, balance 600 on amount 1000 INR.

## What the tests establish

`backend/tests/test_foundation.py` uses savepoints and rollback, tests PostgreSQL SQLSTATEs,
and exercises actual database constraints rather than mirroring application validation:

- Seed rerun keeps counts stable; account password hashes verify; encrypted party name roundtrips
  only with configured PII key; non-advocate users need no advocate profile.
- Cases traverse filed→active→stayed→closed; forbidden initial states, backward changes, closed-case
  reopening, unknown status and closure/date mismatch are rejected.
- Task terminal states, pending-review terminal state, job retry path and terminal job state are
  checked; forbidden transition edges cannot be substituted with another allowed status string.
- Missing court FKs, duplicate court-scoped case numbers, overlapping same-role advocate tenure,
  reversed party tenure, hearing next-date reversal and mismatched version hash are rejected.
- Plaintext password, negative receipt, overpayment, paid-invoice voiding and issued invoice amount
  mutation are rejected. Invoice balances match receipts.
- Version gaps and invalid SHA format are rejected. UPDATE/DELETE/TRUNCATE of versions, custody
  and payments are rejected. Valid second version and later viewed action are inserted inside a
  rollback-only test; version registration automatically creates its upload event/outbox job.
- Custody chain verification passes; changed payload changes digest. Fixture bytes match stored
  SHA-256. This does not prove protection from a malicious database owner or immutable file storage.
- Rolling back a filing removes the case, logical document, version, automatic custody and outbox
  together. FastAPI /health/live and /health/ready return 200 with both actual database services up.

## Remaining verification / phase boundary

All FR1–FR16 and NFR1–NFR12 are individually partial/deferred as recorded in the matrix. In
particular: no authentication/RLS/privilege enforcement, production TLS/key rotation/redaction,
business CRUD APIs, OCR/NLP/search/predictions, fact-approval commit service, audit/reconciliation
worker, certificates/anchoring, dashboards/reports, backups or latency/concurrency benchmarks.
Hindi/Kannada language packs are not installed. No browser/mobile/visual accessibility QA,
Windows test or application-container deployment is claimed. Mongo is connection-tested only;
no fabricated OCR records were written. The fictional fixture is text, not a generated scanned order.

## Created files

```text
.gitignore
.env.example
compose.yaml
README.md
scripts/configure_local.py
scripts/smoke_http.py
backend/requirements.in
backend/requirements.lock
backend/alembic.ini
backend/alembic/env.py
backend/alembic/script.py.mako
backend/alembic/versions/0001_foundation.py
backend/alembic/versions/0001_foundation.sql
backend/app/__init__.py
backend/app/config.py
backend/app/db.py
backend/app/checks.py
backend/app/main.py
backend/app/seed.py
backend/tests/test_foundation.py
frontend/package.json
frontend/package-lock.json
frontend/tsconfig.json
frontend/vite.config.ts
frontend/index.html
frontend/src/main.tsx
frontend/src/style.css
fixtures/demo-order.txt
docs/requirements-matrix.md
docs/schema.md
docs/verification.md
```

Local-only artifacts: .env, .venv, node_modules, dist and caches are ignored; database contents
live in named Compose volumes. Git initialized; source changes intentionally remain uncommitted.
