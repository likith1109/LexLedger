> Current Phase 5 verification and open items: [phase5-verification.md](phase5-verification.md). Earlier checkpoint results below are historical.

> Phase 4 now delivers the real OCR/review API/UI using this history mechanism. See
> [Phase 4 guide](phase4-ocr-review.md). Earlier schema-only deferrals below are historical.

# Evidence-backed hearing-date corrections: schema checkpoint

Phase 3 [Document Vault](phase3-vault.md) preserves these exact version/SHA/custody IDs and
provides real GridFS source bytes. The original correction scenario still passes; OCR and
advocate approval UI/API remain Phase 4. No hearing revision is auto-created by uploading v2.

Phase 2 extends this checkpoint with manual revisions, authenticated identity and RLS; see
[Phase 2 access](phase2-access.md). The original evidence-based scenario remains tested, while
its approval API/OCR/review UI stay deferred. The following records the schema checkpoint.

Forward migration: `0002_hearing_history`, after unchanged `0001_foundation`.
No approval API, OCR worker, review UI or real case data is introduced here.

## Relations and invariants

`hearings.hearing_id` remains the stable identity. Its case and ID cannot be updated; corrections
do not create another hearing. `hearings.hearing_date` remains the current official projection
for existing queries and its generated delay_days still uses next_date − hearing_date.
Direct date overwrites are rejected unless they match the latest recorded revision.

`pending_facts` is reused. Five nullable columns specialize a fact as a hearing-date correction:

| Column | Meaning |
|---|---|
| target_hearing_id | Existing hearing; composite FK with case_id prevents cross-case targeting. |
| proposed_hearing_date | Proposed replacement date, required finite when targeted. |
| hearing_effective_at | Legal/business effective instant of the correction, not the hearing's scheduled date. |
| hearing_base_revision_id | Server-captured current revision when proposed; composite FK to the same hearing. |
| review_reason | Required nonblank rationale on approval/rejection; NULL while pending. |

Existing generic facts keep these columns NULL. The old seed's `next_date` fact stays generic:
it is not silently turned into a correction of `hearing_date`. A targeted proposal also supplies
`proposed_value.hearing_date` as the same ISO date; a CHECK prevents JSON/typed-date drift.
It reuses the existing version, SHA, page, custody event, confidence, model and advocate-review
columns. Typed proposals' contents and provenance cannot be edited after insertion; rejected
or approved reviews cannot be edited/deleted. Generic fact behavior remains unchanged.

`hearing_date_revisions` stores an append-only baseline and approved snapshots:

- revision_id is the PK. (hearing_id,recorded_at) is another candidate key. Both determine all
  revision attributes. supersedes_revision_id references the same hearing; one successor per
  revision and one baseline per hearing prevent branching. recorded_at is server generated and
  strictly increases for a hearing. Hearing-row locks serialize appends at READ COMMITTED.
- An approved row requires a unique pending_fact_id, exact doc_id/version/sha256, positive source_page,
  matching source_entry_id, reviewed_by advocate, reviewed_at and nonblank review_reason.
  Composite FKs link the hash to the exact version and event to that same document/version.
  An insert trigger also requires equality with the approved fact's entire source/review snapshot.
  Reviewer user identity is available through advocates.user_id → users.user_id.
- The baseline has no evidence/reviewer fields. Existing hearings are imported with their original
  date and a clear import rationale. No order, review or past recording time is fabricated.
  New hearings receive a baseline automatically. Baseline effective_at is -infinity to denote
  an unspecified original effective start; recorded_at is the actual import/insertion time.
  A known-time query before import returns no row, not invented historical knowledge.
- UPDATE/DELETE/TRUNCATE are blocked by the existing reject_mutation() function. A database owner
  can still disable triggers or change DDL; this is not an externally anchored audit system.

The history deliberately snapshots immutable source/review data. pending_fact_id → source/review
attributes, (doc_id,version) → sha256 and source_entry_id → document/version are transitive FDs
inside this relation, so **it is not BCNF**. Checked FKs and snapshot equality avoid independent
editable copies. These fields stay available without depending on a mutable extraction payload.
The targeted JSON/typed date duplication is similarly explicit and CHECK-constrained.

## Database-only review mechanics

Inserting a targeted pending fact does not touch the official date or create an approved revision.
Updating its status pending→approved with a valid advocate and reason invokes database triggers:
the server stamps reviewed_at, validates the current base, appends the exact evidence snapshot,
then updates hearings.hearing_date in the same transaction. No HTTP endpoint exists for this.
An error, including a conflicting next_date, rolls back status, revision and projection together.
pending→rejected records the review but creates no revision. The existing transition graph still
applies. A stale proposal cannot silently supersede a newer approval; reject it and submit a new
fact against the new base. A reviewed_by FK proves a profile exists, not authenticated caller identity.
Authentication, RLS, reviewer eligibility/access policy and the approval API are deferred.

For schema checks, approval DML is:

```sql
UPDATE pending_facts
SET status = 'approved', reviewed_by = :advocate_id,
    review_reason = :reason
WHERE fact_id = :fact_id;
```

reviewed_at and revision recorded_at are database-stamped. Caller-supplied recording timestamps
are not accepted as system history for targeted facts/revisions. These are recording instants,
not PostgreSQL commit timestamps; rows become visible according to ordinary transaction isolation.

## Effective time and recorded time

Use two cutoffs to avoid hindsight in an as-of query:

- effective_time: which legal/business instant is being asked about?
- known_time: which recorded approvals were known to the database?

`hearing_date_as_of(hearing_id,effective_time,known_time)` filters both timestamps ≤ their cutoff,
then returns the greatest effective_at and, on a tie, greatest recorded_at. Cutoffs are inclusive:
the new value applies exactly at its effective/recorded boundary. Earlier rows remain untouched;
the next effective point implicitly ends the preceding interval. A later-recorded correction
can have the **same** effective_at, allowing retroactive replacement without rewriting history.
An earlier known_time still returns the previous row for that same effective time.

This checkpoint supports nondecreasing effective_at per hearing; approval cannot predate the
preceding effective point or activate in the future (effective_at ≤ reviewed_at ≤ recorded_at).
The scheduled hearing date itself may be in the future. Arbitrary interval splitting, future
activation and correction of unrelated hearing metadata are deferred. These restrictions keep
hearings.hearing_date and official_hearing_dates consistent without a scheduler.

```sql
SELECT r.hearing_id, r.hearing_date, r.effective_at, r.recorded_at,
       r.origin, r.doc_id, r.version, r.sha256, r.source_page,
       r.source_entry_id, e.entry_hash AS custody_hash,
       r.reviewed_by, r.reviewed_at, r.review_reason
FROM hearing_date_as_of(:hearing_id, :effective_time, :known_time) r
LEFT JOIN custody_events e ON e.entry_id = r.source_entry_id;
```

`official_hearing_dates` supplies the same query for current statement time on both axes.
The scheduled date is never used as an effective cutoff. For example, an order can change the
future hearing from 12 March to 19 March effective on 10 February.

## Acceptance evidence and commands

Executed against actual PostgreSQL 17.6 in the existing database:

```bash
.venv/bin/alembic -c backend/alembic.ini upgrade head
PYTHONPATH=backend .venv/bin/pytest backend/tests -q
```

Migration exit 0, head `0002_hearing_history`. Final suite result: **42 passed, 1 existing Starlette/AnyIO
deprecation warning, 3.15 s** (original 30 checks plus 12 correction checks). Scenario writes use
rollback-only transactions; no acceptance fixture or test versions remain in the demo database.

`test_order_v1_v2_pending_approval_and_two_time_as_of` creates fictitious order bytes, computes
their actual SHA-256s, registers v1/v2 through the existing document-version/custody/outbox triggers,
and exercises the following queries:

| Query/state | Official/as-of date | Exact source |
|---|---|---|
| v1 approved; v2 still pending | 12 March 2026 | Order v1, page 1, v1 SHA and v1 upload custody event |
| v2 approved, effective 10 February | 19 March 2026 | Order v2, page 2, v2 SHA and v2 upload custody event |
| effective 15 February; known while v2 was pending | 12 March 2026 | v1 |
| effective 15 February; known at v2 recorded_at | 19 March 2026 | v2 |
| effective 5 February; known after v2 approval | 12 March 2026 | v1 (effective 1 February) |
| effective 15 February; known one microsecond before v2 recorded_at | 12 March 2026 | v1 |
| known before baseline insertion | No row | No invented provenance |

Checks also cover rejected/stale proposals, wrong hash/event/case/page, missing/wrong reviewer,
blank rationale, JSON/date mismatch, direct official-date mutation, immutable reviewed facts and
history, future/backward effective times, next-date conflicts, atomic failure rollback and custody
chain verification, equal-effective-time retroactive correction, server-stamped review times and
rejection of direct approved-history inserts backed only by pending evidence.
Source page is a positive reference; without OCR/page manifests this does not
prove that the cited text appears on that page.

Before migrating, all 20 original data tables were fingerprinted using SHA-256 over sorted original
row JSON. After migration and tests, all counts and original-column fingerprints matched exactly
(new nullable fact columns excluded from comparison). The original hearing remains 10 February
2026, next_date 3 March, delay_days 21, with one baseline history row and no invented evidence.
The seed file, original migration, document versions, custody ledger and original pending fact
were not edited. The Alembic revision changed as intended. Readiness's expected revision was
updated so the existing health integration check continues to pass.

## Phase 4 source-backed runtime reviews

Migrations 0009–0011 bind OCR candidates to immutable analysis registry identities, exact GridFS
versions/SHA, positive source page and original upload custody event. No approved date is inferred
from OCR automatically. The assigned advocate chooses a hearing, supplies a rationale and submits
its expected current revision. Fact/hearing row locks and that revision check prevent stale or
concurrent decisions from silently replacing a newer date. The existing record_hearing_approval
trigger appends the revision and updates hearings in the same review transaction. Replayed
approvals return the original revision. Manual rescheduling remains a separate origin.

New source-backed candidates start with no target; choosing one on approval is the only allowed
retargeting exception. Their source payload/recorded time remain immutable. Existing legacy
fact constraints, review guards and original correction tests remain unchanged in behavior.
Runtime cannot directly update pending facts or history. The trusted API validates actual source
bytes and the SQL-bound Mongo digest before calling the narrow review function.

English image-only browser acceptance starts from 5 March 2027, approves Order v1/page 1 to
12 March, leaves it official while Order v2's 19 March is pending, then approves v2. Both approved
revisions retain exact versions/SHA/pages/custody/reviewer/reason/times. Two-cutoff runtime queries
return each source; restricted-source results return 404 without fallback. JSON cutoffs and a
screenshot are saved under ignored data/phase4-browser-demo.json and data/phase4-review.png.
