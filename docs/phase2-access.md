> Current Phase 5 verification and open items: [phase5-verification.md](phase5-verification.md). Earlier checkpoint results below are historical.

> Current extension: [Phase 4 OCR/review](phase4-ocr-review.md), head `0011_analysis_custody`.
> Earlier results/deferrals below are retained as Phase 2 checkpoint evidence. The role table
> now includes the Phase 4 review rule; direct pending-fact/history table writes remain denied.

# Phase 2: identity, access and case management

Phase 3 now adds [vault uploads, byte access, custody and reports](phase3-vault.md) under these
role/privilege rules. This document retains Phase 2 checkpoint results; current head is
0008_vault_registration_fence. Runtime still has no direct table write grant on versions/custody; new
validated registration/action functions provide the Phase 3 operations.

Phase 2 uses the existing PostgreSQL/MongoDB Compose services. Original migrations 0001/0002,
seed rows, and correction tests are retained. Forward migrations 0003_access_cases and
0004_party_link_guard add access control and manual date-history support. Approval API, OCR,
evidence-based review UI, search and AI are deliberately outside this delivery.

## Role policy

Case membership is separate from advocate tenure. A user has one current application role.
Only an authenticated admin provisions accounts, including privileged roles; there is no public
registration or role-change endpoint. Every provisioned advocate needs a bar council number.
Existing clients/paralegals/admins/auditors do not require an advocate profile.

| Action | Admin | Advocate | Paralegal | Client | Auditor |
|---|---|---|---|---|---|
| Provision accounts/assign global roles | Yes | No | No | No | No |
| Create case | Yes | Yes; creator receives manage membership | No | No | No |
| Read case and operational/billing records | All cases | Member cases | Member cases | Member cases | Member cases |
| Update/close case; manage memberships | All cases | Manage membership | No | No | No |
| Parties/contacts, statutes, hearings metadata, tasks | All cases | Write/manage membership | Write/manage membership | No changes | No changes |
| Advocate assignments/tenure, invoices/payments | All cases | Manage membership | Read only | Read only | Read only |
| Manual hearing-date reschedule | All cases | Manage membership | No | No | No |
| Party/contact plaintext in API | Authorized rows | Authorized rows | Authorized rows | Redacted | Redacted |
| Standard document metadata/versions/custody | All cases | Member cases | Member cases | Member cases | Member cases |
| Confidential document metadata/versions/custody | All cases | Member cases | Member cases | Hidden | Member cases |
| Privileged document metadata/versions/custody | All cases | Member cases | Hidden | Hidden | Hidden |
| Evidence-based approval/rejection | No | Write/manage membership AND active assigned advocate tenure | No | No | No |

A read membership never permits writes, even for an advocate. A manage membership does not
turn a client/auditor into an editor. Application admin's global authority is explicit in policies;
the PostgreSQL runtime account remains NOSUPERUSER/NOBYPASSRLS, including for admin sessions.
The authenticated internal directory exposes display name, application role and advocate profile
for assigning work, not email/password hashes. The self profile includes the user's own email.

Ending advocate tenure does not revoke separately granted case membership. Assignment through
the API grants manage membership if none exists, preserving existing lower grants. Use Access to
change/revoke membership explicitly. valid_to is exclusive; overlaps for the same case/person/role
are still rejected. Closed cases remain readable and their archival metadata can be maintained;
closed→active is prohibited. No hard-delete case endpoint exists.

## PostgreSQL boundary and pooling

`DATABASE_URL` is migration/seed/test owner access. HTTP business routes use only
`RUNTIME_DATABASE_URL`; there is no owner fallback. Startup checks the runtime role name,
NOSUPERUSER, NOCREATEROLE, NOCREATEDB, NOBYPASSRLS and absence of role memberships.
The separate runtime password is generated into ignored .env by scripts/configure_runtime.py.
The runtime account cannot SET ROLE to the owner, read password hashes/session tables, create
objects in public, provision directly in users, or write documents/custody/pending facts/history.

Opaque 256-bit random session tokens live in an HttpOnly, SameSite=Strict cookie, scoped to /api,
with an eight-hour lifetime. Only their SHA-256 digests are stored in private auth.sessions.
PostgreSQL validates credentials with pgcrypto bcrypt. Failed login attempts are serialized and
limited to five failures per email per 15-minute window; API commits failure counters before
returning a generic 401. Logout deletes the server-side session. New passwords require 12–72
UTF-8 bytes (bcrypt limit), not a weaker frontend-only check.

Every authenticated API request opens a SQLAlchemy transaction, binds the cookie token with
`set_config('lexledger.token', token, true)` (SET LOCAL), verifies auth.me(), then binds the PII key
only for admin/advocate/paralegal. auth.uid() derives identity by hashing the token and looking up
an unexpired session. Setting an arbitrary user UUID or role GUC cannot impersonate someone.
Commit and rollback both clear transaction-local identity; a single-connection pool test verifies
backend PID reuse, an empty next transaction, advocate→client separation and exception rollback.
No request accepts a user_id header as authenticated identity.

RLS is enabled on cases, memberships, parties/contacts/junctions, assignments, hearings, tasks,
invoices/payments, documents, document_versions, custody_events, pending_facts, hearing history,
alerts, and the outbox (no runtime policy/access). Lookup catalogs require authentication.
Policy membership predicates are narrowly scoped SECURITY DEFINER functions to avoid recursive
policies, with fixed `search_path=pg_catalog,public,pg_temp`; runtime cannot modify their tables or
schema. Definer functions authorize actions explicitly; functions are revoked from PUBLIC.
Views for balances, deadlines, cause list and workload use security_invoker so their owner cannot
bypass callers' policies. References: [PostgreSQL RLS](https://www.postgresql.org/docs/17/ddl-rowsecurity.html),
[view security](https://www.postgresql.org/docs/17/sql-createview.html),
[definer function safety](https://www.postgresql.org/docs/17/sql-createfunction.html).

The party-link guard prevents a manager attaching a guessed party from an inaccessible case to
expose it through their own case. New parties record created_by; existing rows retain NULL. A
link requires an already readable party or one created by the authenticated actor. Updating a
shared party requires write access to all its linked cases. Normalized contacts remain encrypted.

Cookie mutations require a custom X-LexLedger-Request: 1 header and, when provided, an allowed
local Origin. No cross-origin CORS allowance is enabled. JSON inputs forbid unknown fields,
including attempted roles on login and hearing_date on metadata-only PATCH. Errors suppress
SQL parameters/credentials, return 404 for inaccessible direct case URLs, 403 for unauthorized
writes, 409 for DB constraints and 422 for malformed input. Responses are no-store.

Local HTTP is bound to loopback. Production HTTPS, secure cookies (COOKIE_SECURE=true), secret
rotation, account recovery/deactivation, organization isolation, comprehensive audit and deployment
hardening are not claimed. Whoever holds the runtime DB password and a valid session token can
act as that session; they cannot fabricate a different identity by supplying a UUID. The DB owner
is trusted for migrations and can disable triggers; RLS is not protection from that owner.

## Hearing history and evidence

Manual rescheduling calls auth.reschedule() with a hearing, new date, next date and rationale.
It authorizes the case manager, locks the hearing, appends origin=manual to the existing
hearing_date_revisions chain, and updates the official date atomically. changed_by is the
server-verified user ID; reviewed_at and recorded_at are database times. No pending fact,
document version, source page or custody event is invented for a manual action. effective_at
is the time of that manual change. Previous date, actor and reason remain visible in history.
The existing evidence-backed origin=approved rules and two-time history query remain intact.

Runtime cannot INSERT/UPDATE/DELETE history or approve pending facts, even through direct SQL.
The API exposes no Phase 4 approval route. RLS omits any history row backed by a document outside
the caller's privilege, along with its source identifiers/hash/page/custody link. Authorized
history joins include the exact custody hash. The current official date always comes from
hearings; it is never inferred from a potentially filtered history list. The owner-only
hearing_date_as_of function is not granted to runtime, avoiding misleading fallback to an older
visible source. A guarded runtime as-of/redaction workflow belongs with Phase 4 review.

## Operational flows

Case detail supports case editing/closure, encrypted party names and normalized email/phone/address
contacts (API supports all three kinds), party and advocate tenure, statute tagging, scheduling,
hearing metadata, manual rescheduling/history, task creation/status/dates, invoice issue/void,
positive payment receipts and case memberships. React exposes primary email/phone/address editors; the API also accepts multiple labeled
contacts of each kind, and the case page displays every normalized contact. All mutations have typed validation
and database constraints. Financial rows retain the existing issued-invoice and overpayment guards.

A task trigger maintains task_alerts. deadline_alerts is a dynamic current-date view: unfinished
work due within seven days or overdue appears without running OCR/a scheduler, and completed or
cancelled work disappears. These are in-app alerts; email/SMS delivery is not implemented.
Cause list filters out closed cases and can be filtered by date in the UI. Workload lists current
advocate assignments and open task counts in accessible open cases. Exports remain deferred.

## Demo accounts and distinct memberships

All five existing accounts retain their original password hashes and use DEMO_PASSWORD from
ignored .env. Print the exact local credentials with:

```bash
.venv/bin/python scripts/demo_logins.py
```

| Login | Role | Phase 2 cases |
|---|---|---|
| admin@lexledger.example.invalid | Admin | Both, global manager |
| advocate@lexledger.example.invalid | Advocate | PH2-2026-A, manage |
| paralegal@lexledger.example.invalid | Paralegal | PH2-2026-A, write |
| client@lexledger.example.invalid | Client | PH2-2026-B, read; A denied |
| auditor@lexledger.example.invalid | Auditor | A and B, read |

Original SYN-2026-001/002 fixtures and their original broad memberships remain unchanged for
foundation compatibility. The **new PH2 cases** demonstrate isolation, rather than weakening or
silently rewriting those original grants. Browser tests create additional clearly labeled
BROWSER-SYNTHETIC cases; these are fictitious test artifacts, not canonical seed records.

The six Phase 2 document records reuse the fictitious fixture bytes as metadata-only examples
across privilege levels. No download endpoint or production byte store is provided in this phase.

## Exact run commands

From the existing repository root, with databases already running:

```bash
.venv/bin/alembic -c backend/alembic.ini upgrade head
.venv/bin/python scripts/configure_runtime.py
PYTHONPATH=backend .venv/bin/python -m app.seed_phase2
npm ci --prefix frontend
.venv/bin/python scripts/run_local.py
```

Open http://127.0.0.1:5173. API/OpenAPI: http://127.0.0.1:58000/docs. Ports 5173 and 58000 must be
free. Ctrl-C stops both owned servers. Credentials do not appear in shell arguments or Git.
For a fresh checkout, first follow README's database, environment and Python dependency setup.
Repeated configure_runtime preserves its existing credential; repeated seed_phase2 preserves rows.
Do not substitute the owner URL for RUNTIME_DATABASE_URL.

While the app runs, browser checks use the installed Chrome executable:

```bash
PYTHONPATH=backend .venv/bin/pytest backend/tests -q
npm run build --prefix frontend
cd frontend
node node_modules/@playwright/test/cli.js test
```

Browser tests default to /usr/bin/google-chrome; adjust executablePath in playwright.config.ts for
another local Chrome installation. Python tests use runtime credentials and rollback-only business
writes; existing owner tests remain unchanged. Session login/expiry state is real, not mocked.

## Verification results (2026-11-19, Fedora/Linux)

| Executed command/check | Result |
|---|---|
| `.venv/bin/alembic -c backend/alembic.ini upgrade head` | Applied 0003_access_cases, then the additional 0004_party_link_guard forward migration to actual PostgreSQL 17.6. |
| `.venv/bin/python scripts/configure_runtime.py` | Configured independent lexledger_runtime password/URL in ignored .env; role has no owner memberships or bypass privileges. |
| `PYTHONPATH=backend .venv/bin/python -m app.seed_phase2` | First run added 32 ordinary rows plus automatic version/custody/outbox/baseline/alert rows. Original seed added 0. Repeated Phase 2 run added 0. |
| `PYTHONPATH=backend .venv/bin/pytest backend/tests -q` | **59 passed, 1 warning in 19.26 s**: original 42 plus 17 Phase 2 SQL/API checks. |
| `npm run build --prefix frontend` | TypeScript and Vite production build passed, 26 modules, JS ~165.75 kB / 52.37 kB gzip. |
| `node node_modules/@playwright/test/cli.js test` from frontend | **5 passed in 11.5 s**, actual installed Chrome. All five roles exercised. |
| Owner-vs-runtime SQL, pooled single-connection test | Actual restricted role, RLS active; identity forgery, owner SET ROLE, password/session reads and direct approval writes denied. Backend PID reused with identity cleared on commit and failure rollback. |
| Privileged evidence-backed history check | Advocate sees baseline + approved source; auditor/paralegal see only baseline; unrelated client sees neither. Document/version/custody/fact rows follow the same privilege rule. |
| API and Vite `/health/ready` | Both HTTP 200, PostgreSQL revision 0004_party_link_guard and MongoDB ping true. |
| Original seed preservation fingerprints | Original column values and counts match before/after SHA-256 fingerprints across **21 original data tables**. New nullable party/revision columns excluded. |
| Requirements/secret scan and `git diff --check` | All FR1–FR16 and NFR1–NFR12 tracked once; no generated credentials in unignored source; whitespace check passed. |
| npm installation audit | 0 vulnerabilities reported after installing pinned Playwright 1.65.1. |

The existing warning is Starlette TestClient's deprecated AnyIO BlockingPortal alias. Browser
warnings about NO_COLOR/FORCE_COLOR affect console coloring only. An initial browser run exposed
ambiguous select labels/test locators; explicit control labels and scoped selectors fixed those,
and the final suite passed. No browser tests were replaced with mocked responses.

Chrome verifies actual create/view/edit/close, encrypted party entry/read, statute tagging, hearing
scheduling, manual 12→19 March 2027 history, draft/issue invoice and 400/1000 partial payment.
An unrelated client navigating directly to PH2 case A gets API 404 and the case-unavailable screen.
Its permitted case B shows redacted party/contact data and standard documents only. A 390 px
viewport has no horizontal overflow. Admin provisioning is submitted for every role in rollback-only
API tests; Chrome verifies the admin-only provisioning form, without leaving extra permanent users.
All original five account hashes and the original SYN fixtures remain unchanged.

The original **evidence-backed** 12→19 March scenario remains in the original suite, including
pending isolation, exact v1/v2/page/SHA/custody links and effective/known-time as-of retrieval.
Manual UI changes are a separate origin, not simulated approval of that evidence scenario.

Created: migrations 0003/0004, auth/case API modules, additive phase2 seed, runtime-config/demo-login/
launch scripts, runtime/API tests, Playwright config/browser tests and this policy document.
Updated: runtime DB helper/readiness, FastAPI entry point, React UI/styles/proxy, npm lock,
.env.example, .gitignore, README, schema/history/verification docs and requirements matrix.
Original migrations 0001/0002 and original integration-test files remain untouched. Git is
initialized; changes remain uncommitted. Test servers are stopped after verification; restart
with the single launch command above. Databases and named volumes are retained.

Unverified/deferred: production TLS and key rotation, Windows/Firefox/Edge QA, full accessibility
and concurrency/load audits, report exports, external alert delivery, document upload/storage
service, OCR, AI, audit/reconciliation workers and the Phase 4 evidence approval API/review UI.
Tesseract still has only English installed; Hindi/Kannada language packs remain a setup prerequisite
for later OCR. No Phase 3/4 workflows were implemented.

## Phase 4 policy extension

Case/document privilege applies equally to OCR status, page text, candidates, diffs, timeline
sources and guarded as-of results. Authorized write/manage members may queue/replay OCR, but
only the currently assigned advocate may decide source-backed facts, with a reason and explicit
target selection where ambiguous. Administrator read privilege does not grant review authority.
The new review definer function is the sole runtime decision path; direct table writes are still
forbidden. The API additionally checks Mongo result integrity and GridFS source bytes.

Analysis registry and activity tables have document/case RLS. `auth.history_at` selects the true
latest qualifying revision before checking evidence visibility; it returns no row for restricted
sources. Latest official dates remain visible as operational case data, with source references
redacted when necessary. The restricted lexledger_worker account has only narrow queue/audit
function grants and cannot read users or application tables directly. Mongo remains a private
trusted service; holding its credentials is outside the end-user RLS boundary. See the Phase 4
guide for actual role, concurrency, browser and replay evidence.

## Phase 5 discovery/reporting extension

Search filters source identities with SQL RLS before loading Mongo text, scoring or counting.
Restricted titles/excerpts and trained outputs use conservative display redaction; raw files keep
their document ACL. Source-only similarity and NLP routes recheck document access. Trained model
artifacts are operator-generated synthetic data, never shared private-case training. Reports
compile supported intents to approved security-invoker views in a separate READ ONLY transaction
with the same verified runtime identity and tight statement/row limits. CSV follows that query.
Migration 0013 evaluates the same authenticated membership set once per statement for core read
policies; no user identity is cached on pooled connections. Login/logout/search/report activity
extends the append-only audit. Production TLS on all links and complete privacy remain open.
