# Requirements baseline and traceability

RVCE DBMS (CD252IA). Baseline: `reference/LexLedger_Requirement_Specification.pdf`.
All three supplied files were read before editing, including the synopsis DOCX and ER PNG.
Original references are unchanged. **Implemented** means the requirement is exercised in the delivered phases. **Partial** names the working
subset and remaining acceptance evidence. **Deferred** means no functional implementation.
Current scope: Phase 5 (local synthetic demonstrator); historical checkpoint notes are retained below.
Current commands/results/open items are in [phase5-verification.md](phase5-verification.md); historical results are in [verification.md](verification.md); keys and assumptions in
[schema.md](schema.md). See [Phase 4 OCR/review verification and demo](phase4-ocr-review.md), [Phase 3 vault](phase3-vault.md) and [role policy](phase2-access.md).

| ID | Specification | Current status and implementation | Verification evidence now; still needed |
|---|---|---|---|
| FR1 | Registration/authentication; five roles; RBAC and database RLS | Implemented: five-role login and admin-only provisioning; hashed passwords, server-side sessions, transaction identity and case/document RLS with restricted runtime role | SQL/API tests cover every role, escalation denial, pooled commit/rollback isolation, logout and private session/hash access. Chrome tests exercise all five roles. Public self-registration is intentionally disabled. |
| FR2 | Case CRUD/closure, court/number/type/filing date, status transitions | Implemented: create/view/update/close case API and React flows, court/type/filing validation, explicit status edges | Runtime API workflow and Chrome create/edit/close pass; unrelated client direct URL returns 404. Closed-case reopening is rejected. |
| FR3 | Parties/advocates linked by role and tenure | Implemented: parties with encrypted normalized contacts, case junctions, advocate assignment and exclusive-end tenure; guarded party linking | API tests cover assignments/party creation, encrypted storage and access; original tenure tests retained. UI supports add/edit contacts and tenure; cross-case guessed-party linking is rejected by PostgreSQL. |
| FR4 | Hearings/judge/outcome/next date, tasks/due dates, automatic alerts | Implemented for in-app delivery: hearings/tasks, automatic deadline trigger/view, manual date revisions with actor/reason and preserved effective/recorded history | Deadline appears on creation and disappears on completion; manual reschedule tested through API and Chrome; original evidence correction scenario still passes. Email/SMS is not part of this implementation. |
| FR5 | Acts/sections tagged to cases | Implemented: acts/sections catalog, case-statute junction, tagging API and UI | API and Chrome create/retrieve a statute tag; database uniqueness/FKs remain authoritative. |
| FR6 | Generate case invoices, track payments | Implemented: draft/issued/void invoices, positive receipts and derived payment status/balance; React billing workflow | SQL/API overpayment guards pass; Chrome issues INR 1000 invoice, records INR 400, shows partial/balance 600. Multicurrency/tax/line items are outside the baseline. |
| FR7 | Upload/version/type/privilege, SHA-256, preserve versions | Implemented: case-page upload/new-version/open/download, raw GridFS bytes, immutable SQL metadata/privilege/uploader and server SHA-256; bounded accepted formats | Real PDF API/Chrome checks prove clean v1, preserved v1 bytes after v2, exact hashes, authenticated uploader and direct-URL privilege denial. Legacy fixture imports preserve original IDs and rows. |
| FR8 | Hash chain every action, block ledger edits, verify() and certificate | Implemented for technical integrity: existing serialized hash chain, permissions+immutability triggers, successful version actions, all-version byte/chain verification, custody screen and immutable downloadable technical reports | Runtime UPDATE/DELETE/TRUNCATE denied; six concurrent appends stay contiguous; altered v1 fails while v2 passes. Report bytes match SQL digest. Reports are unsigned technical snapshots, not legal certificates/external anchors. |
| FR9 | OCR/entities/clauses/citations/risks in Mongo linked by doc_id/hash | Partial: real eng/hin/kan raster OCR; English date/statute rules; trained synthetic context-token entities and TF-IDF/logistic clause model with advisory risk labels, Mongo/SQL source digest linkage | English dates/statutes asserted; Hindi recognition similarity 96.3%, Kannada 100% on short image-only probes. Five held-out clause wording probes and four unseen-name entity probes pass. Native-language semantics, legal-domain BERT/Transformers/PyTorch and evaluated real legal documents remain open. |
| FR10 | Keyword/semantic search and cited similar precedents | Partial: permission-first keyword search, trained six-topic semantic embeddings/cosine ranking, source-backed synthetic precedent recommendations and React flows | Unseen paraphrase retrieves tenant-notice source; six tiny held-out retrieval probes pass. Titles/excerpts/citations/counts are filtered before ranking, with restricted-account API/Chrome checks. Local cap 1000 authorized versions, top 50 results; no general sentence encoder, vector index or real precedent corpus. |
| FR11 | Hold facts pending; relational commit only after advocate approval | Implemented for hearing dates/statute references: pending candidates, assigned-advocate Approve/Reject with reason, exact source verification and atomic relational/history commit; ambiguous hearings require target choice | Real OCR v1 approval → 12 March; pending v2 leaves cause list at 12; approval → 19. SQL/API/Chrome privilege checks, replay, concurrent decision, stale-base and mandatory-target checks pass. Other unsupported extracted fact types are not automatically committed. |
| FR12 | Timeline, date conflicts, unexplained version changes | Partial: protected hearing timeline, pending date conflict/ambiguous-target flags, exact history and source-version OCR text diff | SQL/API/Chrome exercise 12→pending19→approved19 and all sources. General non-hearing event extraction, version-wide change rationales and unexplained-change reasoning remain open. |
| FR13 | Predict hearing delay/duration using court/type/adjournments | Partial: trained Random Forest predicts next-hearing interval and remaining/total case duration using court/type, past recorded adjournments and snapshot age; API/UI and support checks | 480 training / 120 held-out synthetic cases: hearing MAE 2.548 vs median baseline 11.952 days; remaining duration 10.160 vs 48.195. Actual past outcome=adjourned supplies count; corrections are not adjournments. No empirical court forecast, lateness prediction or unsupported-input extrapolation. |
| FR14 | NL-to-read-only-SQL under caller DB role | Implemented for finite supported intents: cases, open/closed cases, hearings/date, overdue tasks, billing and workload compile to bound SQL over approved security-invoker views | Caller restricted role + session identity; separate READ ONLY transaction, 1500 ms statement timeout, 500 ms lock timeout, 200-row cap. Unsupported/injected language and invalid dates rejected. This is an intent compiler, not unrestricted NL-to-SQL. |
| FR15 | Role dashboards, cause list, workload, exports | Implemented for local scope: role dashboards, deadlines/cause list/workload plus bounded CSV exports and report UI | All five roles tested. CSV uses the same authorized approved-view query and neutralizes formula prefixes; client export omits private cases. Export cap 200 rows; no PDF/XLSX or large asynchronous exports. |
| FR16 | User/search audit and cross-store reconciliation | Partial: successful login/logout, search, reporting/export, NLP/prediction and Phase 4 activity; source-scoped append-only SQL events with eventual Mongo copies; reconciliation includes GridFS, OCR, trained NLP and audit | Fault checks detect missing/orphan/altered records; cross-store restore fingerprints and reconciliation pass. Unsupported/failed activity coverage, retention policy, scheduled reconciliation and monitored operations remain open. |

| ID | Specification | Current status and implementation | Verification evidence now; still needed |
|---|---|---|---|
| NFR1 | Detect document/ledger changes, append-only ledger | Implemented within application/runtime threat model: immutable versions/custody/bindings/reports; all-version actual-byte SHA checks and new upload metadata seals | Tampered synthetic v1 is detected and refused for serving; chain verifies, old v1 IDs/bytes persist after v2, ledger mutations denied. DB/Mongo owners and external timestamp anchoring remain explicit trust limits; old fixture events have no invented seals. |
| NFR2 | Hashed passwords, pgcrypto PII, TLS, privilege enforcement | Partial: hashed passwords, selected pgcrypto PII and case/document RLS retained; actual trusted local HTTPS login/report with Secure+HttpOnly cookie verified | Restricted source/search/report tests pass. TLS uses a short-lived self-signed certificate explicitly trusted by client. Default local HTTP and DB links remain plaintext; all-traffic production TLS and rotation are not claimed. |
| NFR3 | PII/privileged-text redaction, DPDP alignment | Partial: selected relational PII masks plus automatic email/phone/labeled-name redaction in restricted OCR, diff, timeline, search and trained NLP views | API tests check raw PII absence and that PII queries cannot expose redacted result counts. Privileged sources are excluded. Arbitrary names/addresses, raw-file sanitization and DPDP compliance assessment remain open; standard file bytes retain their explicit document ACL. |
| NFR4 | Atomic filing+document+ledger commit | Implemented for SQL filing atomicity plus recoverable external staging: case/member/document/version/upload custody/outbox/blob binding commit together | Injected failure after all SQL inserts but before COMMIT leaves no visible case/version/event/job and cleans staged bytes; identical retry succeeds. No distributed cross-database ACID claim; uncertain commits retain bytes for recovery. |
| NFR5 | Queries <2 s; case_no/court_id/doc_id/hearing_date indexes; async OCR | Partial: async OCR and indexes retained; forward 0013 evaluates membership sets per statement for case-scoped reads | 10k synthetic cases: indexed case/hearing queries, 200-row report and caller count sampled 20 times; final maxima <18 ms locally after fixing >1900 ms broad-count timeout. Plans/results saved. Search remains bounded linear scoring; no concurrent HTTP/production SLA. |
| NFR6 | Idempotent workers, eventual consistency, reconciliation, backups | Partial: token-fenced/idempotent workers, staging recovery and full source reconciliation; coordinated logical backup/restore tools and actual quiescent drill | Fresh stores and restored stores have identical fingerprints across all 32 SQL tables and five Mongo collections, including analysis/audit/GridFS; restored reconciliation clean. Regular monitored scheduling, live cross-store snapshots and independent-machine disaster recovery remain open. |
| NFR7 | Large/variable data in Mongo; scalable workers | Partial: GridFS/page OCR/trained outputs in Mongo and restricted independent workers with SKIP LOCKED; normal worker processes multiple cases | Actual unscoped worker completes two distinct fresh cases with 12/19 March extraction. No distributed stress, million-document retrieval or large noisy corpus benchmark. |
| NFR8 | Simple role-specific UI, common browsers/screens | Partial: role workspace, vault, review, timeline/diff, search, trained analysis, predictions and report/export UI | Eleven real Chrome checks include original role/390px checks and Phase 5 retrieval/export/restriction. Firefox/Edge and comprehensive accessibility remain unverified. |
| NFR9 | Confidence, page, ledger source, advisory AI and approval | Partial: exact version/SHA/page/custody ID/hash, method, OCR confidence and uncalibrated learned clause score; advisory output cannot approve itself | Human review and source/privacy tests retained. Training manifest and held-out synthetic probes document limits. Entity/heuristic scores may be unavailable; real legal confidence calibration remains open. |
| NFR10 | Modular, 3NF/BCNF, REST docs, version control | Partial: modular code, forward migrations through 0013, restricted APIs, generated ER/schema catalog/DDL, normalized key/FD rationale and Git repository | 85 integration checks and eleven Chrome checks pass; build, SQL examples and clean migration/restore verified. All 28 IDs individually reviewed; generated snapshots/operational projections have documented normalization exceptions. Changes remain uncommitted. |
| NFR11 | Windows/Linux and Docker deployment | Partial: reproducible Fedora/Linux local setup, pinned dependencies and database Compose; fresh disposable DB migration verified | Same-host clean schema replay and rootless Podman services exercised. Clean OS/venv, Windows/macOS, whole-application containers and independent-host restore are unverified. |
| NFR12 | Synthetic legal-data generator without real client data | Implemented for project synthetic demonstrations: additive deterministic seeds, image-only scans, fictitious precedent corpus, learned-model training generator and 10k-case benchmark | All fixtures are fictitious; original seeds/demo and tests preserved. Fresh scanned-order replay and fault/concurrency fixtures pass. Broad forgery/noisy handwriting corpus remains an extension. |

## Differences and decisions

| Topic | Synopsis / ER | Specification-led resolution |
|---|---|---|
| User–advocate | ER mandatory 1:1; synopsis repeats bar number on USER | users 1→0..1 advocates via unique user_id; bar number only on advocate, unique. Supports non-advocate accounts. Profile denotes qualification independent of current application role (e.g. qualified admin); future authorization uses role plus profile as appropriate. |
| Party tenure | ER shows role only; synopsis mentions tenure | FR3 wins: case_party has role, valid_from/valid_to, recorded_at. |
| Advocate links | ER M:N with dates; synopsis also role | case_advocate junction with role and tenure; no single advocate on cases. |
| Statute links | ER M:N, act_name/section on STATUTE | case_statute junction; statute is unique act-section pair. Separate acts table unnecessary until act-level metadata exists. |
| Party contact | ER multivalued double oval | party_contacts one encrypted atomic value per kind/label row; no arrays or comma-separated lists. |
| Uploads | ER USER↔DOCUMENT M:N; synopsis puts version/hash on DOCUMENT | Logical document separate from immutable versions, exactly one uploader per version. Later actors recorded as custody events. |
| Mongo documents | Synopsis loosely says documents in NoSQL | Phase 3 stores raw bytes in private Mongo GridFS; SQL remains authoritative for version identity/hash/privilege/uploader. Phase 4 page OCR/rule analysis is linked by doc_id/version/sha256/pipeline/language; embeddings remain deferred. |
| Derived delay | ER dashed delay_days, no formula | next_date − hearing_date, calendar days, NULL when next_date absent; nonnegative. Not elapsed case age, prediction error, or lateness relative to a previous planned hearing. |
| Status rules | Synopsis implies CHECK/ENUM suffices | Vocabulary CHECK plus OLD→NEW transition trigger and initial-state validation. Explicit graphs in schema.md. |
| Case number | ER lacks natural uniqueness | Unique within court; case_no separately indexed. Transfers/renumbering history deferred. |
| Ledger extras | Synopsis public-testnet/daily Merkle anchoring and admissibility | Phase 3 supplies chain+actual-byte verification and an immutable SHA-256 technical JSON integrity report. No legal certificate/admissibility claim, external signing, Merkle anchor or testnet is implemented. |
| Bitemporality | Synopsis arbitrary “what did we know” history | Checkpoint adds effective/recorded hearing-date revisions with two-cutoff as-of queries. Baseline has no fabricated provenance; nondecreasing effective dates and no future activation. Full case-wide bitemporal history remains deferred. |
| AI/views/alerts | Synopsis adds RAG, deadline triggers, workload/cause-list views | Phases 2–4 deliver views, in-app alerts, real OCR and explicit rules/review. RAG and trained legal models remain deferred; rule output is not labeled model inference. |
| Platforms | Specification lists Windows/Ubuntu/macOS development | User requests Fedora/Linux first. Other platform verification deferred under NFR11. |

## Hearing-date correction checkpoint

Forward migration `0002_hearing_history` reuses hearings, document_versions, custody_events and
pending_facts. No existing seed values or original migration changed. [Schema and verification](hearing-date-corrections.md)
record the approved snapshots, immutable history, exact as-of SQL and limits. PostgreSQL acceptance
checks and the original suite pass: **42 tests**. All 28 FR/NFR rows remain individually tracked;
no end-to-end requirement is promoted to complete. Approval API, OCR and review UI are deferred.

## Phase 2 checkpoint

Current head: `0004_party_link_guard` (after `0003_access_cases`). The owner is only used for
migrations/seeding/original constraint tests; HTTP business requests require lexledger_runtime.
Two additive PH2 cases demonstrate distinct membership without changing the original SYN fixtures.
Original 42 tests remain unchanged and pass with the new SQL/API checks. Real Chrome verifies all
five roles, an advocate workflow and unrelated-client direct-URL denial. Exact results, account
policy, launch and limitations are in [Phase 2 access](phase2-access.md). OCR and evidence-based
approval/API/review UI remain reserved for Phase 4. Stop at Phase 2.

## Phase 3 checkpoint

Current head: `0008_vault_registration_fence`, following 0005_document_vault and 0006_vault_binding.
Raw GridFS bytes and SQL registration reuse the existing version/custody/outbox/role foundations.
All original IDs/rows are retained; no previous migration or integration-test file was rewritten.
70 integration checks and 7 real Chrome checks pass. [Phase 3 guide](phase3-vault.md) documents
the exact browser demo, transaction/retry/recovery protocol, verification/report semantics and
trust limits. Only queued OCR jobs are created; OCR processing and advocate approval/UI remain
Phase 4. Stop at Phase 3. Earlier checkpoint statements above are historical evidence.

## Phase 4 checkpoint

Current head: `0011_analysis_custody`, after `0009_ocr_review` and `0010_worker_scope`.
A restricted worker consumes the existing outbox and verifies exact GridFS source bytes before
real OCR. Mongo payloads and SQL result digests/pending facts are immutable and replay-safe.
Assigned advocates review through the API/UI; existing hearing history remains the atomic official
date authority. Timeline/conflict flags, OCR text diff, activity delivery and report-only
reconciliation reuse case/document privilege rules. All previous integration/browser files and
canonical seed rows are preserved. **77 passed, 2 language skips; 9 Chrome checks passed.**
[Phase 4 guide](phase4-ocr-review.md) gives exact commands, image-only fixture paths, browser steps,
source history cutoffs and limits. Only English OCR was verified. Historical checkpoint deferrals
above describe their earlier delivery dates. Stop at Phase 4.

## Phase 5 final local checkpoint

Head `0013_read_policy_plans` follows `0012_phase5_reports`. Original migrations 0001–0011,
seeds and integration/browser test files remain intact. Search and NLP use trained synthetic
models with explicitly bounded coverage; reporting is a finite intent compiler, never arbitrary
SQL generation. English, Hindi and Kannada OCR recognition were tested separately from semantic
extraction. The scanned correction demo is replayed in Chrome on freshly migrated disposable
PostgreSQL and Mongo stores, then backup/restore fingerprints and reconciliation are checked.

[Phase 5 verification](phase5-verification.md) records actual commands, limits and failures fixed;
[final ER](final-er.svg), [relational catalog](relational-schema.md), [normalization](schema.md),
[SQL examples](sql-examples.sql) and [five-minute viva](viva-script.md) are the submission artifacts.
[Synopsis extensions](synopsis-extensions.md) separately tracks external Merkle anchoring and
other additions. This is a completed local checkpoint with open requirement coverage, not a
claim that all 28 requirements are fully satisfied or production/legal compliance is established.
