> Current Phase 5 verification and open items: [phase5-verification.md](phase5-verification.md). Earlier checkpoint results below are historical.

# Phase 4: OCR, source-backed review and reconciliation

This checkpoint implements a leased background worker, real page OCR, explicitly limited rules,
advocate review, hearing-date history, a case timeline, text diffs and cross-store diagnostics.
It reuses the GridFS vault, PostgreSQL outbox/custody/RLS and existing hearing approval trigger.
Original seed records, migration files and previous test files are preserved. Search, trained NLP
models, prediction and NL-to-SQL remain later work. Use fictitious documents only.

## Exact setup and launch

From the repository root, with the existing Compose databases running and .env retained:

```bash
uv pip sync --python .venv/bin/python backend/requirements.lock
npm ci --prefix frontend
.venv/bin/alembic -c backend/alembic.ini upgrade head
.venv/bin/python scripts/configure_worker.py
.venv/bin/python scripts/make_scanned_fixtures.py
PYTHONPATH=backend .venv/bin/python -m app.seed_phase4
.venv/bin/python scripts/run_local.py
```

Head is `0011_analysis_custody` (new forward migrations 0009, 0010, 0011). configure_worker generates
an independent restricted login and saves WORKER_DATABASE_URL only in ignored .env (0600).
Existing credentials are preserved. Never use the migration owner URL as the worker URL.
The additive seed preserves existing records and decisions and creates case **PH4-OCR-DEMO**,
ID `53c0d03e-e6f3-57c9-b7f8-a5973426e650`, one hearing initially 5 March 2027, next date 1 April,
an active assigned advocate and memberships for the existing five demo accounts.

In a second terminal from the repository root, start the real background worker for that case:

```bash
PYTHONPATH=backend .venv/bin/python -m app.ocr_worker --case-id 53c0d03e-e6f3-57c9-b7f8-a5973426e650
```

Open http://127.0.0.1:5173. API docs: http://127.0.0.1:58000/docs. To print local demo logins:

```bash
.venv/bin/python scripts/demo_logins.py
```

Emails are `{admin,advocate,paralegal,client,auditor}@lexledger.example.invalid`; passwords come
from the existing ignored DEMO_PASSWORD. Do not paste them into source or reports. For all cases,
omit `--case-id`. That consumes legacy queued demo documents too; stop global workers before
running the preserved integration suite, whose legacy fixture jobs intentionally remain queued.
A deterministic one-job diagnostic is:

```bash
PYTHONPATH=backend .venv/bin/python -m app.ocr_worker --once --job-id JOB_UUID_FROM_DOCUMENT_UI
```

Ctrl-C stops each owned process. Keep PostgreSQL/MongoDB volumes; do not reset the database.
For a fresh installation, use README's Compose/environment/runtime configuration first.

## Fedora OCR prerequisites and verified languages

Install host tools using Fedora's repositories, then check the actual installed traineddata:

```bash
sudo dnf install tesseract tesseract-langpack-eng tesseract-langpack-hin tesseract-langpack-kan poppler-utils
fc-match 'Noto Sans'
fc-match 'Noto Sans Devanagari'
fc-match 'Noto Sans Kannada'
tesseract --list-langs
.venv/bin/python scripts/make_scanned_fixtures.py
```

The generator uses Pillow and fontconfig-resolved Noto fonts. Check the fc-match results above
for the requested family before using Indic fixtures; fontconfig can otherwise substitute a
fallback. This host resolved all three requested Noto families.
Generated, ignored fixtures are:

- `data/scanned-fixtures/order-v1-eng-scanned.pdf`: 12 March 2027, page 1.
- `data/scanned-fixtures/order-v2-eng-scanned.pdf`: 19 March 2027, page 1.
- `data/scanned-fixtures/hin-scanned.pdf` and `kan-scanned.pdf`: native-script OCR probes.
- `data/scanned-fixtures/manifest.json`: expected text and shaping support.

These PDFs contain raster images, not embedded selectable text. The generator and integration
suite assert `pdftotext FILE -` is empty. The worker rasterizes pages with Poppler and invokes
Tesseract TSV; no extraction text or expected date is injected into worker results.
**Verified here: English only**, including actual 12/19 March recognition, statute extraction and
browser approval. Hindi and Kannada traineddata were absent: their two fixture tests skipped;
no Indic OCR accuracy or multilingual semantic extraction is claimed. After installing packs:

```bash
PYTHONPATH=backend .venv/bin/pytest backend/tests/test_phase4.py -q -k optional_indic
```

The optional probes assert nonempty OCR of image-only native-script fixtures; they are not a
language-quality benchmark. Hearing/statute rules currently recognize English date wording and
`Section … of the … Act`. Hindi/Kannada semantic rules and evaluated multilingual models remain
unimplemented even if the language packs are subsequently installed.

## Worker protocol and data authority

The restricted `lexledger_worker` has no direct table grants or application session identity.
It can invoke fixed-search-path functions in the private ocr schema. HTTP still uses the separate
lexledger_runtime role and transaction-local authenticated sessions. The owner is reserved for
migrations, seeds, tests and maintenance.

Claims use row locks with SKIP LOCKED, a fresh lease token and ten-minute expiry. Heartbeats run
per page and before completion. Failed jobs retry after 30 seconds, up to three attempts; expired
leases are reclaimed. Missing tools/languages and bad bytes produce a failed state. An authorized
writer may explicitly queue/replay after fixing the problem. UI displays queued, processing,
completed and failed states (SQL uses succeeded for completed), attempt, language and job ID.
Processing is limited to 20 PDF pages, bounded image dimensions and subprocess timeouts.

Before OCR, the worker reads the exact registered version's GridFS object and verifies its SQL
SHA-256, byte length and available upload seal. Mongo `document_analysis` is keyed by a stable
analysis hash and has a unique compound index on `(doc_id,version,sha256,pipeline_version,language)`.
It stores page text, OCR method/confidence and rule-based analysis. `phase4-rules-v1` results are
immutable: retries reuse them after rechecking source bytes. A deliberate algorithm change needs
a new pipeline version, rather than silently replacing results cited by a review.

Mongo is written before the short completion transaction. A crash between stores leaves an
idempotently reusable result; the lease eventually retries. SQL completion atomically registers
the result digest, inserts unique candidate facts, records one automated custody annotation and
marks the job complete. A stale token cannot finish. Replaying does not duplicate facts, reviews,
hearing revisions or annotations. All custody appends reuse the serialized existing hash chain.
The annotation explicitly says `principal=system_worker` and `on_behalf_of_uploader`; its legacy
actor FK holds the original uploader, not a fabricated human reviewer.

SQL `analysis_results` binds each Mongo payload digest to the exact immutable version/SHA.
API reads validate that digest before exposing analysis/diffs. Approved facts remain relational
authority. Pending proposals never directly change the official hearing or cause list.

Extraction runs hearing-date and statute rules first. Extra entities are only labeled Court,
Judge and Party fields; clauses are keyword matches; risk flags suggest human review for limited
phrases such as unlimited liability. The UI labels these as rules. OCR confidence is the page's
mean recognized-word score, **not probability that a legal fact is correct**. Native UTF-8 text and
heuristics without a score say confidence unavailable. There is no trained entity/clause model,
InLegalBERT inference, embeddings, semantic search or calibrated legal-risk prediction.

## Approval, privacy and history

Only a current application-role **advocate**, with write/manage case membership and active
case_advocate tenure, can approve or reject. An admin can read privileged sources but does not
acquire advocate approval authority. Clients/auditors cannot edit; paralegals cannot approve.
Every metadata/excerpt/diff/source link uses the existing case/document privilege predicate.
Mongo has no public raw-analysis endpoint. The API rechecks analysis and current source bytes
before a decision. Direct runtime table writes to pending facts/history remain denied.

Every decision needs a reason. When multiple hearings exist, the reviewer must explicitly choose
the target; no heuristic automatically selects one. Approval locks the pending fact and target
hearing and checks the displayed base revision against the current revision. A stale review is
rejected with 409 and must be refreshed. In one PostgreSQL transaction the function records
reviewer/time/reason, sets the typed correction target, invokes the existing approval/history
trigger, and updates the official hearing. Rejection changes no official date. Same-decision
replays return the original revision; conflicting decisions are rejected. Concurrent submissions
serialize and produce exactly one new revision.

The timeline flags pending date conflicts or ambiguous targets and shows authorized history and
activity. The version diff is a unified comparison of OCR text; OCR errors can themselves produce
differences, so it is advisory. Latest official date always comes from hearings. Restricted source
fields are redacted rather than falling back to an older accessible date. Runtime two-cutoff query:

```text
GET /api/hearings/HEARING_UUID/as-of?effective_time=ISO_TIMESTAMP&known_time=ISO_TIMESTAMP
```

It chooses the true latest qualifying revision first, then checks source privilege; a restricted
result returns 404 instead of inventing an older answer. It returns exact doc_id/version/SHA,
source_page/source_entry_id, reviewer, rationale and effective/recorded timestamps. For the browser
run, `data/phase4-browser-demo.json` records the exact IDs and revision cutoffs for both sources.

## Browser demonstration

Start the API/UI and scoped demo worker above. Sign in as the assigned advocate, open PH4-OCR-DEMO.
Use a fresh synthetic case with one hearing if repeating after decisions already exist: seeds do
not undo reviews or reset dates. Assign the advocate and give the client read membership.

1. Expand Upload a document, choose **privileged**, upload `order-v1-eng-scanned.pdf`.
   Watch OCR reach completed. Inspect page text and the hearing proposal's source page, exact
   version, SHA and custody event. Compare official 5 March with proposed 12 March 2027.
   Enter a reason and Approve. Deadlines & reports → Cause list shows **12 March**.
2. Upload `order-v2-eng-scanned.pdf` as a new version of the same logical document. After OCR,
   see official **12 March** beside proposed **19 March** and the Date conflict warning.
   Open Version text diff → Compare OCR text. Case timeline also flags the conflict.
   Return to Cause list while the fact is pending: it still says **12 March**.
3. Review the exact v2 page, give a reason and Approve as assigned advocate. Cause list now
   shows **19 March**. Hearing history has the baseline plus both approved revisions, with v1
   and v2 respectively, page 1, source SHA and upload custody IDs. Query as-of using the saved
   known/effective cutoffs to retrieve each date and its exact evidence.
4. Queue / replay v2 OCR, wait for completed again: fact IDs, decisions and three history rows
   remain unchanged. Verify Integrity still checks earlier bytes and the full custody chain.
5. Sign in as the client member and use the copied direct document/analysis/review URLs.
   Privileged metadata/excerpts/source bytes are denied; the API returns 404 for the hidden
   fact/document, and no review controls appear. Timeline omits privileged evidence.

The automated Chrome suite performs these operations with a **separate running worker process**,
real Tesseract, actual databases and disposable synthetic cases. It writes
`data/phase4-conflict.png`, `data/phase4-review.png` and `data/phase4-browser-demo.json`; no credentials are included.

## Audit and reconciliation

Phase 4 SQL activity events record claim/completion/failure, requeue, analysis/diff/timeline views,
approve/reject and reconciliation. They retain actor or explicit system principal, version and
server time. Events are append-only with triggers and runtime read-only permissions; RLS filters
case/document evidence. Workers deliver them idempotently to Mongo `activity_events` with a
canonical payload digest and SQL acknowledgement, retrying after outages. This is eventual
cross-store delivery, not a distributed transaction. General login/search audit is still outside
this checkpoint; custody remains the document-action ledger.

Run the owner-only, report-only diagnostic after writers/workers are quiescent:

```bash
PYTHONPATH=backend .venv/bin/python -m app.reconcile
```

It reports missing, orphaned and hash-mismatched GridFS files, SQL↔Mongo analysis results and
acknowledged activity records, orphan GridFS chunks, staged uploads and pending audit deliveries.
It never deletes or repairs registered evidence. Unknown network read failures are reported as
missing/unreadable; inspect connectivity before treating a report as proof of deletion.
In-flight Mongo-before-SQL completion can temporarily look orphaned; take a quiescent snapshot
or rerun after the lease retry before deciding on repair. Unacknowledged audit deliveries are
pending, not missing. The command itself appends a reconciliation activity after taking its
snapshot, so that new event is delivered on the worker's next pass. Legacy staged-file cleanup
remains `python -m app.vault_recovery` with the Phase 3 precautions.

Tests inject disposable missing/orphan/altered analysis records, GridFS files/chunks and audit
records, assert diagnostics (and API refusal of altered analysis), then restore/delete only their
own fixtures in finally blocks. No original evidence is changed.

## Commands and results (2026-11-19)

| Executed command | Actual result |
|---|---|
| `uv pip compile backend/requirements.in -o backend/requirements.lock`; `uv pip sync --python .venv/bin/python backend/requirements.lock` | Locked/installed Pillow 12.3.0 for synthetic raster fixtures and image processing. |
| `.venv/bin/alembic -c backend/alembic.ini upgrade head` | Applied 0009, 0010 and 0011 against actual existing PostgreSQL; original seed and prior migrations retained. |
| `.venv/bin/python scripts/configure_worker.py` | Independent restricted worker login configured in ignored .env. |
| `.venv/bin/python scripts/make_scanned_fixtures.py` | English v1/v2 plus Hindi/Kannada image-only scans generated; pdftotext empty. |
| `PYTHONPATH=backend .venv/bin/python -m app.seed_phase4` | Additive PH4-OCR-DEMO ready; prior decisions/records preserved. |
| `PYTHONPATH=backend .venv/bin/pytest backend/tests -q` | **77 passed, 2 skipped, 1 existing Starlette/AnyIO warning in 41.47 s**. Original 70 checks plus seven new checks pass; skips are absent hin/kan traineddata. |
| `npm run build --prefix frontend` | TypeScript/Vite production build passed. |
| Chrome/Playwright full suite | **9 passed in 28.2 s**: original seven plus real OCR approval/replay and restricted-source checks. |

Final quiescent reconciliation after audit delivery: **0 issues, 0 pending**, 117 registered
blobs, 21 analyses and 254 delivered audits checked. Both database probes passed; Tesseract probe
reports eng present and hin/kan absent. All five original user accounts remain.

Coverage includes exact English OCR, pending isolation/cause list, atomic history/as-of sources,
concurrent approval, stale-base rejection, mandatory target choice, reject/statute approval,
restricted access, pre-OCR tamper rejection/retry, lease fencing, immutable replay, custody chain
and report-only reconciliation faults across all three Mongo collections/storage areas.

Unverified: Hindi/Kannada OCR accuracy, multilingual extraction, trained/calibrated models,
handwriting/poor/noisy scans, production load/multi-host stress, scheduler/service deployment,
backup/restore, TLS/secret rotation, non-Chrome browsers and comprehensive privacy/accessibility
review. Existing Phase 3 technical integrity trust limits remain. Stop after Phase 4.

## Files delivered

New: migrations 0009–0011 (and 0009 SQL), `backend/app/ocr_pipeline.py`, `ocr_worker.py`,
`analysis_api.py`, `reconcile.py`, `seed_phase4.py`, `backend/tests/test_phase4.py`,
`frontend/src/Analysis.tsx`, `frontend/tests/phase4.spec.ts`, `scripts/configure_worker.py`,
`scripts/make_scanned_fixtures.py` and this guide.

Updated: backend DB/readiness/router modules and dependency lock; frontend case/vault integration
and styles; .env.example; launch-script description; README, role/history/schema/verification docs
and all affected rows in the requirements matrix. Previous migrations, canonical seeds and test
files remain intact. Generated fixtures/screenshots/source cutoffs and `data/phase4-verification.json`
are ignored local artifacts. Actual credentials remain only in ignored .env. All 28 FR/NFR IDs occur
once in the current matrix, source credential/whitespace checks passed, and test API/UI/worker
processes were stopped after checks. Database services and their existing volumes are retained.
