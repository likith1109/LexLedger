-- Execute as lexledger_runtime via psql (not the migration owner).
-- Supply session_token securely with a valid cookie obtained by login; never commit it.
BEGIN READ ONLY;
SELECT set_config('lexledger.token', :'session_token', true);
SET LOCAL statement_timeout = '1500ms';
SELECT current_user, auth.app_role();
SELECT case_no, status, filed_on FROM report_cases ORDER BY case_no LIMIT 20;
SELECT case_no, hearing_date, delay_days FROM report_hearings ORDER BY hearing_date LIMIT 20;
SELECT case_no, invoice_no, balance, payment_status FROM report_billing ORDER BY case_no LIMIT 20;
SELECT d.title,v.version,v.sha256,e.entry_id,e.entry_hash
FROM documents d JOIN document_versions v USING(doc_id)
JOIN custody_events e USING(doc_id,version)
WHERE e.action='uploaded' ORDER BY d.title,v.version LIMIT 20;
-- Stable hearing ID; both time cutoffs are essential. Parameters come from the demo JSON.
SELECT auth.history_at(:'hearing_id'::uuid, :'effective_time'::timestamptz, :'known_time'::timestamptz);
ROLLBACK;
-- Other normalized queries:
-- Party contact values remain encrypted; use the application's role-specific masked view.
-- Never UPDATE hearings.hearing_date directly: use auth.reschedule or source-backed auth.review_fact.
