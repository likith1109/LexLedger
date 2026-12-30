# Phase 5: actual verification, coverage and open items

This is the final **local synthetic checkpoint**, not a claim that all 28 requirements, legal
compliance or production readiness are complete. The [matrix](requirements-matrix.md) reviews
each FR1–FR16 and NFR1–NFR12 individually. No previous migration/seed/test file was replaced.
Original hearing correction records remain; fresh tests use new isolated PostgreSQL/Mongo stores.

## Actual commands and results (2026-11-19, Fedora/Linux)

| Command/check, from root unless stated | Observed result |
|---|---|
| `uv pip compile backend/requirements.in -o backend/requirements.lock` | 36 locked packages, including scikit-learn 1.7.2; small CPU training/inference, no GPU. |
| `.venv/bin/alembic -c backend/alembic.ini upgrade head` | Applied forward 0012_phase5_reports and 0013_read_policy_plans to actual existing PostgreSQL 17.6. |
| `python -m app.ml_models` with PYTHONPATH=backend and .venv | Reproducible supervised synthetic topic, clause and entity models plus Random Forest; ignored artifact and SHA manifest. |
| `python -m app.seed_phase5` | Added isolated PH5-SYNTHETIC-CORPUS/private case, six fictitious precedents and privilege probes; exact uploaded text versions processed through existing outbox. Repeat upload keys preserve versions. |
| `.venv/bin/python scripts/download_ocr_packs.py`; `scripts/configure_ocr.py` | Official tessdata_fast Hindi/Kannada packs downloaded and hashes checked; English copied from system. Project-local TESSDATA_PREFIX in ignored .env. |
| `PYTHONPATH=backend .venv/bin/python scripts/verify_languages.py` | All fixtures image-only (empty pdftotext). English actual hearing date/statute asserted. Hindi nonempty recognized text, whitespace-normalized character similarity 0.963; Kannada 1.000. |
| `PYTHONPATH=backend .venv/bin/pytest backend/tests -q` | Existing-store final head-0013 run **85 passed** (55.75 s); head-0013 clean-store run **85 passed, one existing Starlette/AnyIO warning, 51.94 s**; no language skips. |
| `npm run build --prefix frontend` | TypeScript and Vite build passed, 29 modules, ~192.63 kB JS / 59.63 kB gzip. |
| `node node_modules/@playwright/test/cli.js test` from frontend | Final clean-store suite **11 passed in 37.5 s**, real installed Chrome. Original role/vault/correction coverage retained; new semantic/source/export and restricted-count checks added. |
| `PYTHONPATH=backend .venv/bin/python scripts/ops_checkpoint.py` | Clean migrations/seeds/full suites; real OCR browser correction on fresh stores; unscoped worker across two cases; verified local HTTPS/Secure cookie; coordinated backup/restore and exact fingerprints. |
| `scripts/verify_performance.py` against a disposable 10k-case DB | 20 warm samples/query under actual lexledger_runtime + verified advocate identity; final maxima 14.169 ms case lookup, 13.971 ms hearing-date lookup, 15.667 ms 200-row approved report, 17.194 ms caller count. Actual JSON plans retained. |
| `scripts/document_schema.py`; container `pg_dump --schema-only --no-owner --no-privileges` | Final ER SVG/PDF/DOT/Mermaid, table/column/key/FK/check/index/view catalog and schema-only SQL generated from migrated PostgreSQL; every FK validated against pg_constraint namespaces. |
| `scripts/sql_examples.py advocate` and `client` | Both executed successfully: parameterized, authenticated, read-only examples for accessible cases, hearings, billing and source-version/ledger joins. |

Full commands, environment and launch are in [README](../README.md). The full clean runner keeps
its logs, screenshots, source cutoffs, backup files and report under ignored `data/phase5-clean/`.
It restores the existing local corpus/demo metadata after its disposable run, stops only its
owned servers, and retains disposable databases for inspection. A clean OS/venv, fresh container
images and independent-machine restoration were not tested.

## OCR: recognition is separate from extraction quality

| Language | Available local pack | Recognition on one short image-only fixture | Fact extraction |
|---|---|---|---|
| English | Yes | Known 12/19 March 2027 text recognized through actual worker and browser | Hearing date and Section 9 statute rules asserted, with page/excerpt/SHA/custody references |
| Hindi | Yes | `यह एक काल्पनिक न्यायालय आदेश है |`; similarity 96.3% to expected, punctuation differs | Native-language hearing/statute semantics unsupported; no accuracy claim |
| Kannada | Yes | `ಇದು ಕಾಲ್ಪನಿಕ ನ್ಯಾಯಾಲಯದ ಆದೇಶವಾಗಿದೆ.`; similarity 100% | Native-language hearing/statute semantics unsupported; no accuracy claim |

Official downloads: [Hindi](https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/main/hin.traineddata),
[Kannada](https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/main/kan.traineddata).
These are artifact download locations, not claims of externally validated project accuracy.
The installer pins checked hashes and refuses changed upstream bytes. Recognition reports include
all actual SHA-256s and exact text in `data/language-verification.json`. Only this tiny probe was
measured: no multilingual legal extraction, handwriting or degraded-scan benchmark is claimed.

The normal worker was launched **without --case-id or --job-id** on an isolated store. It consumed
the ordinary queue and completed two documents in distinct cases, extracting respectively
2027-03-12 and 2027-03-19. Existing-store original fixture jobs were not consumed by this test.

## Search and trained models

Search loads SQL RLS-authorized version identities first, then verifies their Mongo analysis
payloads. It redacts restricted display text before ranking/counting. Titles, excerpts, source
IDs/citations and counts never come from a global unfiltered query. A restricted sensitive-PII
query yields no result rather than revealing the count of redacted material. Source links point
to the authenticated exact version/page and include SHA and upload custody ID/hash. Similar
precedents exclude the source document and use only documents explicitly tagged synthetic_precedent.

Exposed search excerpts and trained-analysis reads append exact-version custody actions using the
existing serialized chain; search acquires document locks in stable order. Keyword search uses token overlap. Semantic search uses cosine similarity of **six-topic learned
probability embeddings**: TF-IDF + supervised logistic regression, centered against uniform
prior, trained only on public synthetic wording. It is not a general sentence transformer,
InLegalBERT or a vector database. The unseen query “property owner forced the occupant out before
giving any notice” retrieves the tenant-notice source. Six small held-out wording probes retrieve
the intended fixture first (6/6). This is a demonstration, not a retrieval-quality benchmark.
Maximum local corpus is 1000 authorized registered English versions; results return top 50 and
the accessible matched-page count. Exceeding the cap is explicit, not silent truncation.

Trained clause output uses TF-IDF/logistic regression; entity tokens use a learned context-feature
classifier with unseen-name probes. Five held-out clause wording probes and four unseen-name
entity probes pass. Risks derive advisory labels from learned liability/indemnity classes; scores
are uncalibrated classifier scores, not legal risk probabilities. Rules remain accurately labeled
and separate from trained outputs. `data/model-evaluation.json` and model manifest record actual
probes, data split, model digest and limitations. No models are fitted to private case text.
Outputs in Mongo nlp_analysis are immutable snapshots registered by SQL source/digest. They do not
automatically create approved legal facts. Existing date/statute candidates retain mandatory review.

## Prediction evaluation

480 synthetic training cases and 120 disjoint held-out cases are generated with seed 252.
Features are court-level code, case-type code, adjournments known at observation and age in days.
Targets are next-hearing interval and remaining duration. Future closure/outcome values never
enter features. A Random Forest is compared against a training-only median DummyRegressor:

| Held-out target | Model MAE days | Median baseline MAE days |
|---|---:|---:|
| Next hearing interval | 2.548 | 11.952 |
| Remaining case duration | 10.160 | 48.195 |

The API maps observed past hearings whose outcome is exactly `adjourned`; date corrections do not
count as adjournments. Total duration = snapshot age + predicted remaining days. Court levels are
district/high/supreme, types civil/criminal/family, age 0–119 and adjournments 0–6; outside support,
no extrapolated prediction is displayed. Generated outcomes have deliberately learnable structure,
so these results say nothing about empirical legal forecasts, causal effects or real-case fairness.
The predicted interval is separate from observed `delay_days = next_date - hearing_date` and does
not estimate lateness relative to a superseded plan.

## Reporting, redaction, audit and operating limits

Supported NL intents compile to static parameterized SQL over approved security-invoker views.
Each compiled query runs as the same restricted runtime role/session in its own READ ONLY
transaction, statement timeout 1500 ms, lock timeout 500 ms, limit 200. No user text becomes SQL
identifiers/operators. Unsupported questions, injected SQL and invalid dates fail. A separate
short authenticated transaction writes audit; the compiled read query never becomes writable.
CSV uses the same filtered report and neutralizes formula prefixes. Limited export formats/rows
are explicit. Existing role dashboards/cause list/workload and selected financial constraints remain.

Selected relational PII remains encrypted/masked. Restricted OCR, timeline/diff, trained analysis
and search redact recognized email/phone/labeled-name patterns before display or ranking. This
is not complete anonymization or a DPDP compliance claim. Unknown names/addresses and raw
standard-document bytes are not automatically sanitized. Source bytes retain existing document
privilege; only classify material standard if that membership may read the original.

Successful login/logout/search/report/export/NLP/prediction activity extends Phase 4 events.
SQL events remain immutable and RLS-scoped, Mongo copies are delivered idempotently. Reconciliation
also checks trained-analysis source digests. General failed/rejected-action logging, retention,
scheduling and monitoring remain incomplete. Identity/session/cache isolation tests still pass.

## Fresh correction, TLS and restore evidence

Final fresh DB: `lexledger_verify_ad181a7251`; restore: same name plus `_restore`.
All migrations, seeds and both suites ran there. The image-only Order v1 approved 12 March; v2
proposed 19 while cause list stayed 12; assigned-advocate approval changed it to 19. Historical
queries returned both exact versions, SHA, page 1 and original upload custody events. Restricted
client direct-source/review requests failed. Worker replay/approval replay did not duplicate facts
or revisions. Saved source cutoffs/screenshots are separate from the preserved existing demo.

Trusted local self-signed HTTPS on loopback verified login and authenticated report (200), with
Secure and HttpOnly cookie. This does not establish TLS on default HTTP/DB connections or a
production CA/renewal/key lifecycle. Short-lived certificate/key stay in ignored local artifacts.

After stopping writers, a coordinated PostgreSQL custom dump plus BSON/index archive was restored
into NEW stores. Exact sorted-row fingerprints match across **32 SQL tables and five Mongo
collections**. Restored reconciliation: **0 issues, 0 pending**, 45 registered blobs, 45 OCR analyses,
297 delivered audits checked. Dumps include private data/session material and use private file
permissions. Never commit them. This is a quiescent same-host logical drill, not live distributed
snapshot isolation, independent disaster recovery or an operational regular-backup schedule.
`backup_store.py` was also executed on the preserved local stores: backup into ignored data/backups/
and restore into `lexledger_restore_281865d1d31f`. All row fingerprints matched; reconciliation
found 0 issues/0 pending across 241 blobs, 77 analyses and 988 delivered audits. Existing stores
and .env were preserved. Scheduling remains open.

## Failures found and corrected

- A custom tessdata directory lacked the legacy `tsv` config; Tesseract returned plain text and
  the parser saw no TSV words. Worker now requests `tessedit_create_tsv=1` directly and rejects
  a missing TSV header. All original English and both new Indic tests pass. Early disposable
  failed-run records are not retroactively rewritten as valid OCR results.
- Restricted PII search originally tokenized an email into common words, causing an unrelated
  partial hit. Sensitive restricted queries now produce no matches; redacted bytes never enter
  scoring. The direct-source privilege test remains separate from display redaction.
- Long prediction JSON overflowed 390px; table and paragraph wrapping fixed the existing browser
  assertion without weakening it.
- A 10k-case broad count timed out at 1900 ms under repeated per-row role/session lookups.
  Migration 0013 evaluates the authenticated readable-case set once per statement; unchanged
  isolation tests and final count (<18 ms max sample) pass. No connection-global identity cache.

## Open items and completion boundary

The matrix retains partial statuses. Open: legal-domain Transformers/PyTorch and general sentence
embeddings, native-language legal semantics, real/noisy document evaluation/calibrated confidence,
non-hearing event/anomaly reasoning, unsupported/free-form NL, large retrieval/export workloads,
all-traffic production TLS and rotation, complete PII/raw-file sanitization and privacy assessment,
regular monitored backup/reconciliation, independent recovery, Windows/non-Chrome/accessibility
and distributed stress. External Merkle/testnet anchoring and legal admissibility remain separate
[synopsis extensions](synopsis-extensions.md). The fresh correction replay gate passed; it does not
turn these open items into satisfied requirements.

## Delivered files and final source checks

New forward migrations 0012/0013; discovery, reporting, privacy, trained-model and additive seed
modules; React discovery/prediction/report screens; Phase 5 SQL/API/Chrome tests; OCR-pack,
recognition/model-evaluation, clean replay, normal-worker, benchmark, backup/restore, schema and
SQL-example scripts. Updated routes/readiness, OCR TSV invocation, dependency lock, UI integration,
setup/role/schema/history docs and matrix. Final ER includes all **54 actual foreign keys** across
public/auth/vault/ocr, qualified directly from PostgreSQL namespaces.

All 28 matrix IDs occur once; local submission links, new source whitespace and credential scans
pass. Real .env credentials do not occur in unignored text. .env and dump files are mode 0600,
backup directory 0700. SQL examples ran as advocate and client without printing credentials.
Test API/UI/worker processes are stopped; database services/volumes and private disposable
verification stores are retained. Git is initialized, changes remain uncommitted.
