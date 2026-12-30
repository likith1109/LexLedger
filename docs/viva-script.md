# Five-minute viva: LexLedger

Prepare: start README's app/scoped worker, sign in as the assigned advocate, and open a fresh
one-hearing synthetic case. Pre-upload v1 and allow OCR to finish. Keep v2's image-only PDF,
PH5-SYNTHETIC-CORPUS and the final verification report ready. Spoken text is about 450 words;
use the remaining time for the indicated actions. Do not wait for downloads during the viva.

## 0:00–0:35 — Problem and architecture

“LexLedger manages legal cases while preserving the evidence behind document-derived facts.
PostgreSQL is the authority for permissions, versions, approvals, billing and hearing dates.
MongoDB GridFS stores exact file bytes, with page OCR and analysis in separate collections.
FastAPI and React use a restricted runtime role; migrations and the background worker have
separate database capabilities. Every demonstration record is fictitious.”

Show the ER diagram and point to cases, versions, custody and hearing revisions.

## 0:35–1:10 — Relational design and RLS

“Case-party, case-advocate and case-statute are junctions. Contacts are normalized, selected PII
is encrypted, and tenure has an exclusive end date. An account may have an optional advocate
profile. One uploader belongs to each immutable document version; later actors append custody
events. Session identity is transaction-local. PostgreSQL RLS checks membership and document
privilege, including evidence links; it does not trust a supplied user ID.”

Point to primary/alternate keys and the role-policy table.

## 1:10–2:40 — Novelty: evidence-backed correction

“This scanned order says 12 March. Tesseract produced page text and a pending proposal with the
exact version, SHA, source page and upload custody event. OCR does not change official dates.”

Approve v1 with a reason. Show cause list = 12 March. Upload v2 showing 19 March; allow the
worker to complete. Show official 12 versus proposed 19, then cause list still 12.

“Only the current assigned advocate can approve. Ambiguous matches require an explicit target.
Approval locks the fact and hearing, checks the current revision and records reviewer, reason
and history in one SQL transaction. Replays cannot apply it twice.”

Approve v2. Show cause list = 19 and both historical sources. Point to effective/recorded cutoffs.

## 2:40–3:20 — Integrity, OCR and privacy

“Version one still has its original bytes. Verify Integrity checks actual stored bytes and the
serialized append-only custody chain. The worker verifies SHA before OCR and uses leases and
idempotent results. English, Hindi and Kannada recognition were tested separately; native-language
legal extraction remains unsupported. Restricted excerpts use conservative redaction, while
original files retain their explicit document ACL.”

Click Verify Integrity; show restricted-account evidence from the browser report.

## 3:20–4:15 — Search, trained models and reports

“An unseen paraphrase retrieves this fictitious tenant-notice source. Ranking and counts use only
authorized material. The learned semantic model has six synthetic topics, not general legal
understanding. Small trained clause/entity models are advisory. Prediction uses snapshot court,
type, recorded adjournments and age. Held-out synthetic MAE was 2.55 versus 11.95 baseline days
for hearing intervals, and 10.16 versus 48.20 for remaining duration.”

Show the cited search result, prediction panel, “show hearings on 2027-03-19” and CSV link.

“Reporting compiles finite intents into bound read-only queries over approved RLS views.”

## 4:15–5:00 — Verification and honest limits

“Eighty-five integration checks and eleven Chrome checks pass. Fresh disposable stores replayed
the scanned correction and a normal worker processed two cases. Backup restoration matched all
32 SQL tables and five Mongo collections, with clean reconciliation. Local HTTPS/Secure cookies
and a 10,000-case query sample were tested. The matrix keeps production TLS on all links, complete
privacy, real legal models, operational scheduling, portability and external anchoring open.
This is a verified local checkpoint, not legal admissibility or full production compliance.”

Show requirements matrix and final verification report; stop at five minutes.

## Optional questions after the timed demonstration

- Why two stores? SQL constraints/transactions for compact authority; Mongo for variable bytes/text.
- Is filing distributed ACID? SQL filing is atomic; GridFS is staged/recovered/reconciled.
- Does RLS protect against the owner? No; the migration owner is trusted.
- Is confidence legal correctness? No; OCR and classifier scores are uncalibrated/advisory.
- Why two times? Effective truth and recorded knowledge may differ.
- What is delay_days? Calendar next_date minus hearing_date; NULL without next date. It is not prediction.
- Why finite NL intents? Bounded, parameterized, auditable queries reject arbitrary generated SQL.
