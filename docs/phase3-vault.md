> Phase 4 now extends this vault with [OCR, advocate review and reconciliation](phase4-ocr-review.md).
> Earlier Phase 4 deferrals below describe the preserved Phase 3 checkpoint.

# Phase 3: Document Vault and Evidence Ledger

Scope: real GridFS bytes, immutable PostgreSQL versions, recoverable staging, existing custody
hash chain, privilege-controlled byte access, technical verification/report download, and React
case/document screens. OCR processing and advocate approval/review UI remain Phase 4.

## Exact setup and browser demo

From the existing repository root, using the already configured/running databases:

```bash
uv pip sync --python .venv/bin/python backend/requirements.lock
.venv/bin/alembic -c backend/alembic.ini upgrade head
PYTHONPATH=backend .venv/bin/python -m app.import_demo_blobs
python3 scripts/make_demo_pdfs.py
.venv/bin/python scripts/demo_logins.py
.venv/bin/python scripts/run_local.py
```

Expected head: `0008_vault_registration_fence`. No new database credentials are needed. For a fresh
checkout first follow README's Compose/environment/runtime-role/Phase 2 seed setup. The importer
is repeatable and only imports bytes matching the known fictitious fixture's original SHA/size.
It creates a GridFS binding without changing any original version, uploader, custody ID or hash.
Unknown historical bytes are not invented or read from arbitrary database-supplied file paths.

Open **http://127.0.0.1:5173**. Use the five existing local accounts and password printed by the
demo-login command; credentials remain in ignored .env, not this document or Git.

1. Sign in as `advocate@lexledger.example.invalid`. Open **PH2-2026-A**, scroll to **Document vault**,
   expand **Upload a document**, enter a title/type and choose **privileged**. Select
   `data/demo-pdfs/synthetic-order-v1.pdf` and submit. A document vault screen opens after SQL commit.
2. Inspect **Version history**: version 1 shows its SHA-256, uploader and stable upload custody ID.
   Use **Open version 1** and **Download version 1**; the latter yields the exact uploaded PDF.
3. Expand **Upload new version**, choose `synthetic-order-v2.pdf` and submit. Version 1 remains;
   open/download either version. Privilege is inherited from the logical document and cannot be
   downgraded by submitting another version. The first PDF says 12 March, the second 19 March;
   these are file contents only—no OCR or hearing-date approval occurs in Phase 3.
4. Click **Verify Integrity**. A clean result checks every registered version, not just the newest,
   plus the custody chain. Click **Download integrity report** to save immutable technical JSON.
   Its HTTP `X-Report-SHA256` header equals the SHA-256 of the exact downloaded bytes.
5. Click **Load custody history**. Sequences, actors, exact versions, timestamps, entry IDs and
   previous/current hashes show uploads, views, downloads and verification actions. Viewing the
   history itself appends a successful viewed action against the selected/latest exact version.
6. Copy the document-screen, raw-byte and report URLs. Sign out and sign in as the unrelated
   `client@lexledger.example.invalid`: case A, metadata, bytes and reports are denied. Sign in as
   `paralegal@lexledger.example.invalid`: case A is readable but this privileged document and its
   direct byte/report URLs are still denied. A fresh denied API request returns 404, not file data.
7. To demonstrate **atomic initial filing**, return to Cases as advocate, choose **File case with
   document**, enter a unique case number/court/type/date and initial document metadata/file.
   The case, creator membership, logical document, v1, first custody event, outbox job and blob
   binding register in one SQL transaction; the document screen opens after successful commit.

HTTP byte endpoints use `/api/documents/{doc_id}/versions/{version}/content` (inline) or append
`?download=true`. Report downloads use `/api/integrity-reports/{report_id}`. No endpoint serves
an arbitrary GridFS ID, filename, staged file, or local filesystem path.

To reproduce automated browser proof while the app runs:

```bash
python3 scripts/make_demo_pdfs.py
cd frontend
node node_modules/@playwright/test/cli.js test
```

The configuration uses installed `/usr/bin/google-chrome`. Tests cover the old Phase 2 flows and
new initial filing/v1/v2/open/download/report/custody flows, plus unrelated-client and member-
paralegal direct-URL denial. Screenshots are local ignored artifacts in `data/phase3-vault.png`.
Synthetic test cases/documents remain clearly labeled; registered evidence is retained rather
than silently deleted by teardown. Test PDFs and screenshots under data/ are disposable artifacts.

## Role and privilege rules

The [Phase 2 policy](phase2-access.md) still governs case and document reads. Admins can upload
to any case; advocates/paralegals need write/manage membership. Paralegals can create standard
or confidential documents, but cannot create/read a privileged document. Clients/auditors cannot
upload or replace versions. Every authorized document reader may open/download, inspect custody,
verify and download reports, with their own authenticated actor recorded in the ledger. An
auditor's verification action adds audit history; it does not edit case/file metadata.

Document privilege lives in PostgreSQL on the logical document and applies to **all versions**.
Uploader is one users.user_id per immutable version. File SHA-256, size and MIME are computed
server-side from received bytes; a client cannot submit a trusted hash or storage reference.
The browser's digest is used only to retain a retry key across a tab reload, not as evidence.
Formats are PDF, PNG, JPEG and UTF-8 text, at most 20 MiB per file. Type is detected from bytes,
not trusted from the multipart MIME/filename. Filenames are sanitized and responses set a safe
Content-Disposition, nosniff, no-store and a sandbox policy. Signature checks are not antivirus
or a full document parser. A production reverse proxy should enforce streamed request limits;
the app rejects oversized Content-Length requests and bounds accepted file reads.

PostgreSQL RLS governs documents, versions, custody, `version_blobs` and `integrity_reports`.
Byte/report handlers first select the registered metadata under the restricted runtime role.
Unauthorized callers receive no file lookup, hash, report payload or GridFS identifier. The
existing hearing-date evidence links are unchanged and remain privilege-filtered. Raw MongoDB
is a private service credential boundary: end users never receive its credentials. Per-user
authorization is enforced by SQL-backed API access, not by separate end-user Mongo accounts.

## Staging, atomic registration, retries and recovery

1. After authentication/validation/hash computation, an upload-scoped PostgreSQL **session
   advisory lock** is acquired. It spans the reservation commit, Mongo write and registration
   commit and is always released before pooling. A crashed process loses its lock automatically. The
   SQL registration function also acquires the matching transaction-level fence, so maintenance
   cannot race registration even for a direct SQL caller that omits the service session lock.
2. A durable private `vault.uploads` reservation stores request UUID, actor, fingerprint,
   normalized metadata, SHA/size/MIME/filename and state. Reusing the key with different bytes,
   metadata or actor is rejected. Replays recheck current access. The reservation is not a case
   or document version and is never exposed as a registered file.
3. Bytes are staged in MongoDB GridFS bucket `vault` (`vault.files` / `vault.chunks`) with the
   request UUID as file ID. Matching complete staged bytes can be reused. Interrupted chunks
   or mismatched **unregistered** staged content are discarded and rewritten under the lock.
4. One PostgreSQL transaction calls the narrow registration function. For initial filing it
   creates the case and creator grant, then logical document and v1. For existing documents it
   locks the logical document, checks expected latest version and assigns the next number. The
   existing version trigger appends uploaded and inserts its unique outbox job. Blob binding
   and registered reservation state commit in that same transaction. A failure rolls all of
   these rows back; the original metadata/version/custody IDs are never overwritten.
5. A post-commit Mongo staged-marker update is best effort. **SQL registration is the visibility
   authority**; a stale Mongo marker neither exposes an unregistered object nor hides a committed
   version. A committed request retry returns the same case/document/version IDs and creates
   no duplicate upload event/job. An expected-version conflict cleans the losing staged file.
6. On a known SQL rollback, cleanup removes staged bytes/chunks and marks the reservation failed.
   On an uncertain commit or SQL outage, the app leaves bytes for recovery rather than risk
   deleting committed evidence. A lost HTTP response after a commit is an uncertain client outcome,
   not proof of SQL rollback: retry the identical operation/key to discover the committed result.

The browser retains only an upload fingerprint/UUID in sessionStorage until success. It stores
neither file bytes nor authentication tokens there. Retry the same file/details after an
unconfirmed upload; after a competing-version conflict refresh the document and submit again.

Owner-only maintenance (no public cleanup endpoint):

```bash
PYTHONPATH=backend .venv/bin/python -m app.vault_recovery --older-than-seconds 3600
```

Run periodically (for example with a local systemd timer). Under the same per-upload lock it
rechecks committed blob/version/reservation references before doing anything. Referenced bytes
are never deleted; their stale marker is finalized. Unregistered stale files and partial chunks
are cleaned. Busy uploads are skipped. If SQL cannot establish state, cleanup fails closed.
Orphan staged files from a failed compatibility import are also checked. Missing/corrupt
**registered** bytes are reported by verification, not silently repaired or deleted. This is a
recoverable staging protocol, not a distributed PostgreSQL/MongoDB ACID transaction, an OCR
worker or the full cross-store reconciliation/backups requirement.

## Ledger, integrity and stable evidence IDs

The existing `chain_custody` trigger locks the logical document before choosing sequence and
previous hash; new registration, read/download actions and verification serialize on that same
row. Concurrent actions cannot take the same predecessor. The existing hash encoding is unchanged,
so prior custody hashes/entry IDs remain valid. Runtime has no INSERT/UPDATE/DELETE/TRUNCATE table
grant on custody; the narrow action function only allows viewed/downloaded/verified and derives
actor from the authenticated session. Uploaded is emitted only by version registration.
The existing mutation guards remain in addition to permissions, including TRUNCATE protection.

New uploaded events seal SHA-256, size and storage key in hash-chained details. Verification
compares the SQL metadata with that seal as well as hashing **actual GridFS bytes** for every
version. Old fixture upload events had no such seal: their `upload_metadata_seal` is null, not
fabricated. Their bytes are still independently checked against immutable SQL SHA/size.

Verification holds the document lock while checking the chain/version set and observing file
bytes. It appends a verified event for each exact version, recording success/failure and report
ID. The report records the checked chain head and head after those verification events, source
upload custody IDs, expected/actual hashes/sizes, actor and server time. A later report download
is another downloaded action per included version. Serving bytes also hashes them first;
mismatched/missing content is refused (409), not returned as trusted evidence.

Reports are immutable snapshots with a PostgreSQL-generated SHA-256 over their exact canonical
ASCII JSON text (UTF-8 encoding). The downloadable bytes match that hash. Report downloads never
recompute/replace a historical report. Later actions extend the ledger without invalidating the
reported prior head. These are **technical point-in-time reports**, not externally signed legal
certificates, trusted timestamps or admissibility determinations. The DB/Mongo administrators
remain trusted; a malicious owner can disable DDL guards/rewrite the entire history. A Mongo
administrator may also change bytes after a check; the next check detects a SHA mismatch.

Stable source identifiers are unchanged: document UUID + version integer, immutable version
SHA-256, original upload custody UUID, and each later event UUID. No revision is flattened into
the latest file. Phase 4 can reference these existing keys and source page in pending facts and
approved hearing revisions; this phase does not run OCR or expose approval mutations.

## Schema and dependencies

Forward migrations 0005_document_vault, 0006_vault_binding, 0007_integrity_digest and 0008_vault_registration_fence add:

- private `vault.uploads`: upload_id → actor/fingerprint/payload/hash/file properties/state/result;
  no runtime table grants. These are operational reservations, not another document authority.
- `version_blobs`: (doc_id,version) → GridFS UUID, filename, recorded_at; gridfs_id is also unique.
  Composite FK reuses the existing version identity. Immutable binding permits fixture imports
  without rewriting old `storage_key` values or document-version constraints.
- `integrity_reports`: report_id → doc_id, actor, time, exact JSON body and generated body SHA.
  Body identity/actor must match relational keys. JSON is a deliberately denormalized immutable
  snapshot of the checks, not an editable substitute for normalized source metadata.
- Narrow definer registration/locking/action/report functions, RLS policies, access-rechecking
  retries and the pure bytea digest permission needed by the original custody verifier. No
  owner-role membership or broader table write grants are introduced. Existing migrations,
  seed and integration-test files remain unchanged. `python-multipart==0.0.34` is locked.

## Actual verification

On Fedora/Linux, against the existing PostgreSQL 17.6 and MongoDB 7.0.24 services:

| Command/check | Result |
|---|---|
| `.venv/bin/alembic -c backend/alembic.ini upgrade head` | Forward migrations applied; head 0008_vault_registration_fence. |
| `PYTHONPATH=backend .venv/bin/python -m app.import_demo_blobs` | Imported 7 known fixture versions; existing rows/IDs unchanged. |
| `PYTHONPATH=backend .venv/bin/pytest backend/tests -q` | **70 passed in 26.99 s**, including the original 59 and 11 vault checks; one existing Starlette/AnyIO deprecation warning. |
| `node node_modules/@playwright/test/cli.js test` from frontend | **7 passed in 16.9 s** in real Chrome; original 5 plus 2 vault checks. |
| TypeScript/Vite production build | Passed, 27 modules. |
| Original-data comparison | Every pre-Phase-3 row unchanged across users, cases, documents, versions, custody, pending facts, outbox and hearing revisions. |

New integration checks prove clean upload/replay and v2 preservation; all-version report bytes/hash;
direct metadata/bytes/custody/report denial for unrelated or privilege-restricted callers; runtime
UPDATE/DELETE/TRUNCATE denial; altered **v1** failing while v2 passes and its bytes are refused;
six concurrent downloads yielding one contiguous chain; competing v2 writes with one winner and
loser's staged bytes removed; injected failure **after** SQL case/version/ledger/outbox insertion
but before COMMIT leaving none of those rows visible; retry success; post-commit Mongo marker
failure recovery; interrupted chunks and busy-lock cleanup; and invalid/oversize/unauthorized
files never becoming registered. Test-byte alteration is limited to disposable synthetic data
and restored afterward. No HTTP tampering or fault-injection endpoint exists.

Initial migration validation caught a non-immutable generated digest expression and rolled back;
the applied migration uses the immutable text digest. Runtime tests then identified the missing
pure bytea digest overload permission in the old custody-hash verifier; forward migration 0007
fixed that without granting ledger mutation privileges. Final tests above pass.

Final review added migration 0008: the SQL registration function itself fences cleanup and
rechecks access on registered replays. A runtime SQL regression test leaves that transaction
open and proves recovery skips it; committed bytes remain intact.

Final readiness through both API and Vite proxy returned HTTP 200 with head
0008_vault_registration_fence and MongoDB ping true. Repeating fixture import added zero bindings;
stale-file maintenance reported zero errors and no stale files to remove. All 28 FR/NFR IDs
remain individually tracked; generated credentials are absent from unignored source files.
Test application servers are stopped after verification; database volumes and registered
fictitious evidence are retained. Restart using scripts/run_local.py as shown above.

GridFS implementation reference: [official PyMongo documentation](https://www.mongodb.com/docs/languages/python/pymongo-driver/current/crud/gridfs/).
