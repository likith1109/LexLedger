# Relational foundation

PostgreSQL is the system of record. Forward migrations `0001_foundation` and `0002_hearing_history` are authoritative; SQLAlchemy
Core reflects its tables to avoid a second, drifting schema definition. Alembic owns DDL;
the application never runs `create_all`. pgcrypto provides UUIDs, bcrypt, PGP symmetric
encryption and SHA-256. btree_gist supports date-range exclusion constraints.

## Keys and functional dependencies

For each row below, the listed candidate key determines **all remaining columns** of that
relation. A UUID alone does not prove normalization: natural candidate keys and assumptions
are listed explicitly. FKs express referential dependencies, not additional within-table FDs.
All columns not named in a determinant depend on the whole candidate key; no additional
non-key → non-key dependencies are assumed except the documented provenance redundancy.

| Relation | Primary key | Other candidate keys / significant FDs |
|---|---|---|
| users | user_id | lower(email) → user_id, role, display_name, hash, recorded_at. One current application role per account. |
| advocates | advocate_id | user_id and bar_council_no each determine the entire profile. No bar number on users. |
| courts | court_id | (name,level,city) → court_id. Same court name can exist in different cities/levels. |
| cases | case_id | (court_id,case_no) → case_id, type, status, filed_on, closed_on, recorded_at. Court metadata stored in courts. |
| case_access | (case_id,user_id) | Whole key → access_level, granted_by, recorded_at; one current grant, no grant history yet. |
| parties | party_id | → name_ciphertext, party_type, recorded_at; name/contact not assumed unique. |
| party_contacts | contact_id | (party_id,kind,label) → encrypted value. Multiple labels per contact kind supported. |
| case_party | (case_id,party_id,role,valid_from) | Whole key → valid_to, recorded_at. Different roles allowed to overlap. |
| case_advocate | (case_id,advocate_id,role,valid_from) | Whole key → valid_to, recorded_at. Advocate and role can recur after a gap. |
| statutes | statute_id | (act_name,section) → statute_id; a row denotes one cited section, not an entire act. |
| case_statute | (case_id,statute_id) | Pure junction; no non-key attributes. |
| hearings | hearing_id | → case_id, hearing_date, judge, outcome, next_date, recorded_at. Multiple hearings on a date allowed. |
| tasks | task_id | → case_id, assigned_to, title, due_date, status, recorded_at. Title not unique. |
| invoices | invoice_id | invoice_no → invoice_id and all invoice attributes. INR only in this phase. |
| payments | payment_id | reference → payment_id, invoice_id, amount, paid_on, recorded_at. One immutable positive receipt per unique reference. |
| documents | doc_id | → case_id,title,doc_type,privilege_level,recorded_at. Title not unique. (case_id,doc_id) unique for composite FK support, not a minimal key. |
| document_versions | (doc_id,version) | storage_key is also a candidate key; → sha256, byte_size, mime_type, uploaded_by, recorded_at. Hash is not unique: identical bytes can appear in different versions/documents. |
| custody_events | entry_id | (doc_id,sequence_no) → version,action,actor_id,ts,details,prev_hash,entry_hash. No uniqueness assumption on content hash. |
| pending_facts | fact_id | → case/document/version/hash, proposal, confidence, page, model, state, reviewer/times, source_entry_id. Provenance redundancy exception below. |
| job_outbox | job_id | (doc_id,version,job_type) → state/attempts/availability/lock/error/timestamps; source hash is a checked copy of version identity. |

## Normalization and explicit exceptions

Case-party, case-advocate and case-statute are true M:N junctions. Party contacts are separate
atomic rows (1NF), with neither repeating columns nor comma-separated values. User/profile
separation removes the bar-number dependency and permits clients, paralegals and auditors
without an advocate record. Advocate profiles record qualification independently of current
application role; an admin may also have a profile. Authorization is not implemented yet.
Court, party, advocate and statute facts are not duplicated on cases. Each assignment's tenure
depends on its entire composite key. Under the FDs above these core base relations are 3NF/BCNF.

There are deliberate, constrained derived/provenance exceptions; this is not a blanket BCNF claim:

- hearings.delay_days is `GENERATED ALWAYS AS (next_date - hearing_date) STORED` in calendar days.
  It is NULL when no next date exists and zero for same-day continuation. next_date must be at
  least hearing_date. This is an adjournment interval, not predictive delay or a comparison with
  the previously scheduled date. Generated storage avoids independently editable redundant data.
- invoice_balances derives paid total, balance and payment_status by aggregation. No editable
  payment-status column can drift from payment receipts; invoice.status is lifecycle only.
- pending_facts carries case_id and version sha256 as explicit source identity. doc_id → case_id
  and (doc_id,version) → sha256 are transitive dependencies in this envelope, so it is **not BCNF**.
  Composite FKs enforce agreement with documents/versions. Source event FK also includes
  doc_id/version, preventing a fact from citing a different document's ledger event.
- job_outbox repeats version sha256 for immutable cross-store work identity. Composite FK enforces
  that copy. This is a deliberate operational denormalization, not a new editable hash authority.
- Custody previous/current hashes are derived authentication data. They are server-generated and
  immutable. details and proposed_value JSONB are bounded object envelopes for variable action
  metadata and unapproved AI proposals; normalized parties/hearings/statutes stay relational.

Full 3NF of every provenance envelope would require a further identity relation/join. The checked
copies are retained to make future worker messages self-describing. Document that exception rather
than calling the entire schema BCNF. Lowercased email is an expression-key constraint; ciphertext
has no stable uniqueness meaning because PGP encryption uses randomness.

## Temporal assumptions

valid_from is inclusive, valid_to exclusive (`[from,to)`); NULL end means indefinitely active.
An assignment beginning on the previous assignment's end is allowed. Empty/reversed intervals
and overlaps for the same case/entity/role are rejected by CHECK + GiST exclusion. Different
roles can overlap; co-counsel and multiple parties per role are allowed. No rule assumes tenure
starts on filing day or ends at case closure: retrospective representation and later archival
access may be necessary. Tenure is not itself access authorization; case_access is a separate,
current grant. No full bitemporal history or immutable correction history is claimed by recorded_at.

## Status graphs

The transition trigger validates INSERT initial states and both OLD and NEW status on UPDATE.
Unchanged status is allowed so ordinary metadata edits work. Terminal states have no outgoing
edge. Vocabulary CHECK constraints provide a second guard against unknown statuses.

| Entity | Initial state | Permitted changes |
|---|---|---|
| cases | filed | filed→active/closed; active→stayed/closed; stayed→active/closed |
| tasks | todo | todo→in_progress/cancelled; in_progress→done/cancelled |
| invoices | draft | draft→issued/void; issued→void only with no payments |
| pending_facts | pending | pending→approved/rejected; reviewed_by advocate and reviewed_at required |
| job_outbox | queued | queued→processing; processing→succeeded/failed; failed→queued |

Closed cases require closed_on ≥ filed_on, nonclosed cases require closed_on NULL. Reopening a
closed case is deliberately unsupported until its policy/history is specified. Invoice amounts
and identity are immutable once issued. Payment insert locks the invoice row, requires issued
status/date and remaining balance; positive immutable receipts avoid changing past totals.
Refunds, multicurrency billing, invoice line items and taxation are deferred.

Generic pending review state does not authorize the caller or insert business facts. Targeted
hearing-date facts now have an atomic database approval/history trigger as documented below;
the API remains deferred. A reviewer FK denotes a qualified advocate, not proof of authenticated
approval. Worker claim leases/retries and transaction isolation/concurrency tests are also deferred.

## Document and ledger contract

documents holds logical identity, case, type and privilege. document_versions owns bytes identity,
hash, storage key and exactly one non-null uploader. Versions start at 1, increment without gaps,
and cannot be updated/deleted/truncated through normal DML. Document-row locking serializes
version registration and custody insertion under the default READ COMMITTED isolation.

Inserting a version automatically writes its uploaded custody event and unique ocr_analysis
outbox job in the same SQL transaction. Filing can insert case, document and version in that
transaction; rollback removes all five records including ledger/outbox. Future services must
stage file bytes and compensate/garbage-collect if SQL commit fails. This phase only has a fixture.
Later actions each get a separate event, keeping original upload ownership intact.

Each document has a chain across all its versions. sequence_no starts at 1; initial prev_hash is
64 zeroes. The server fills timestamp, sequence, previous hash and current hash. Hash input is
UTF-8 of PostgreSQL jsonb text containing entry_id, doc_id, version, sequence_no, action, actor_id,
UTC timestamp with microseconds, details and prev_hash. custody_hash() defines the exact encoding;
it is PostgreSQL jsonb canonical text, not a cross-language RFC 8785 claim. verify_custody(doc_id)
checks sequence continuity, previous links and recomputed event hashes; returns false on empty chain.
It does **not** check file bytes. The tests independently hash the fixture file. A later integrity
certificate must verify both bytes and event chains and cover deletion against an external anchor.

UPDATE/DELETE and TRUNCATE triggers block changes to versions, custody and payments. PUBLIC has
no table or function privileges. The local bootstrap owner can bypass guards/disable triggers;
restricted application roles, RLS, event-actor authorization and external anchoring remain deferred.
There is no claim that a DB owner cannot rewrite an entire chain or manipulate DDL.

## MongoDB / OCR contract

No AI results are fabricated in MongoDB. PyMongo checks authenticated connectivity. Future worker
result identity is (doc_id UUID as string, version integer, sha256 lowercase hex, pipeline/model
version). Use a unique compound Mongo index and upsert for idempotent results; reconcile against
SQL before accepting output. Large OCR text, extracted JSON, vectors, citation graph and user/search
audit events belong there, not as columns on cases. SQL remains authoritative for approved facts.
The outbox is a durable queue schema only; no worker or reconciliation job runs in phase 1.

PII key is supplied via ignored .env and passed as a bound query parameter to pgp_sym_encrypt.
Only party name/contact PII is encrypted in the seed. Synthetic account emails/display names and
judge labels are clear text; a complete PII policy, production key management, TLS and redaction
require a later security phase. Do not put real client records into this local bootstrap environment.

## Hearing-date correction checkpoint

See [hearing-date-corrections.md](hearing-date-corrections.md) for migration 0002's stable hearing
identity, append-only revision keys/FD exceptions, typed pending-fact extension, exact evidence
links, review rationale, baseline policy, two-time as-of SQL and actual acceptance results.
This adds effective/recorded history for **hearing dates only**, not full bitemporality for all
case data or assignment metadata. The original migration and seed remain unchanged.

## Phase 2 access and operational extension

Forward migrations 0003/0004 add auth.sessions (token_hash PK → user_id, expires_at),
auth.login_attempts (email PK → failures, window_start), and task_alerts (task_id PK →
case/title/due/status projection maintained by trigger). task_alerts deliberately duplicates
task attributes for the alert projection and is not a second editable authority. New parties
record created_by; existing parties keep NULL, with no retrospective attribution.

hearing_date_revisions additionally permits origin=manual with changed_by, server times and
reason, but no fabricated evidence fields. Existing approved/baseline invariants are retained.
[Phase 2 access](phase2-access.md) documents RLS, safe definer predicates, privilege-filtered
history, the runtime role, role capabilities, endpoint workflows and exact launch commands.
Earlier statements about missing authentication/RLS are historical foundation limitations;
Phase 2 resolves those while retaining the described normalization and evidence limitations.

## Phase 3 vault extension

Migrations 0005–0008 add private operational upload reservations, immutable version_blobs
((doc_id,version) PK; gridfs_id unique) and integrity_reports (report_id PK → document/actor/time,
canonical body, generated SHA). Registration retains documents/document_versions/custody_events/
job_outbox as the system of record. The GridFS reference is immutable and RLS-scoped; legacy
storage keys and prior upload custody hashes are not rewritten. New upload-event details seal
the SHA/size/storage reference; earlier event hashes remain valid. Reports are deliberately
denormalized snapshots, not editable relational facts. [Phase 3 guide](phase3-vault.md) details
keys, staging/cleanup, SQL atomicity, role rules and verification limits.

## Phase 4 analysis, lease and review extension

Forward migrations 0009–0011 reuse the original queue, versions, custody, pending facts and hearing
history. New keys/functional dependencies:

- analysis_results: analysis_key PK → doc/version/SHA/pipeline/language/result digest/job/time;
  alternate unique (doc_id,version,sha256,pipeline_version,language). Exact source triple FK points
  to document_versions. SHA duplicates its version dependency deliberately to bind external
  analysis identity without silently accepting different bytes. Registry rows are immutable.
- Mongo document_analysis uses that same stable key and compound uniqueness. Its page array,
  text/rules/candidates are a large immutable analysis snapshot, not independently editable
  normalized relational facts. SQL stores only its canonical digest and source registry.
- pending_facts: fact_id PK retains authority; unique (analysis_key,candidate_key) for new OCR
  facts makes worker completion idempotent. Excerpt/method/page/confidence are frozen evidence
  snapshots. confidence_available distinguishes no score from numeric zero. Reviewed facts
  retain original source and recorded time, plus reviewer/time/reason and optional typed target.
- activity_events: event_id PK → actor/principal/case/version/action/details/recorded time;
  immutable append-only events. ocr.audit_deliveries: event_id PK/FK → canonical body hash and
  delivered time. Mongo audit copies are delivery snapshots, not a second decision authority.
- job_outbox: existing job_id and source uniqueness remain. lease_token/lease_expires_at fence
  claims; language/completed_at describe processing. Authorised replay permits succeeded→queued
  only through the narrow requeue function, preserving initial-state/status validation elsewhere.

Worker job, result registry and candidate references intentionally retain immutable provenance
rather than removing every transitive source attribute. No blanket BCNF claim applies to these
snapshots/projections. No new advocate/user is invented for automation; custody annotation uses
original uploader actor FK with explicit system_worker/on_behalf_of_uploader details, while SQL
activity principal is worker and actor NULL. This separates automated processing from actual
advocate review attribution. Existing custody serialization and original hashes are preserved.

Review authority requires active exclusive-end assignment tenure AND write/manage membership;
ending tenure removes approval authority even if membership remains. Pending candidate→target
matching is manual where ambiguous. Fact/hearing locks, expected revision checks and existing
approval trigger make one atomic official change and exactly one immutable hearing revision.

## Phase 5 source discovery and approved reports

Migration 0012 adds trained_analysis_registry: analysis_key PK → exact doc/version/SHA,
model artifact digest, canonical result digest and recorded time; alternate key is
(doc_id,version,model_sha256). Its composite source FK references the immutable version/SHA.
Mongo nlp_analysis retains the large trained-output snapshot; SQL binds its digest. Registry
source attributes deliberately repeat functional dependencies to seal provenance, as analysis_results
does. Neither cache is a second editable authority for approved legal facts. The narrow registration
function authorizes source visibility; runtime has SELECT only on the registry and immutable triggers
protect update/delete/truncate. Cached/model identities never replace pending-fact review.

Report views are security-invoker projections over normalized case/hearing/task/billing data.
They add no new editable entity or transitive fact. The finite intent compiler binds dates/status
and limits as data in a READ ONLY runtime transaction with the same verified session. A separate
short authenticated write transaction records audit; it cannot turn the compiled query writable.
Migration 0013 changes only read-policy query plans: a definer function derives the authenticated
member's case set from auth.uid; scalar role and membership set subqueries evaluate per statement.
It preserves admin-global/member-only semantics, anonymous denial and per-transaction identity
clearing; it does not cache identity in a pool connection or add writable policy capability.

The learned models and six-topic semantic embedding use public synthetic training only, so hidden
case text cannot influence a shared fitted vocabulary/statistic. Each search first loads its SQL
RLS-authorized registry identities, then verifies Mongo payloads; titles/text are redacted for
restricted viewers before scoring and counting. There is no unrestricted cross-user index.
Adjournment features count past hearings whose recorded outcome is exactly adjourned, never date
corrections. Court/type/age and that known snapshot count enter a synthetic model; future outcome
or closed-on values never enter training features. All forecast/model outputs remain advisory.

The actual migrated table/column/primary/alternate/FK/check/index inventory is generated in
[relational-schema.md](relational-schema.md), with [ER SVG](final-er.svg), DOT/Mermaid source and a
schema-only SQL dump. These supplement the keys/FD/normalization rationale above. The dump has
no application row values/credentials and omits role creation/ACL bootstrap; use Alembic for a
complete secure setup, and use sql_examples.py for executable restricted-role query examples.
