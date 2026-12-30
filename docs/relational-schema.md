# Relational schema catalog

Generated from PostgreSQL at Alembic head `0013_read_policy_plans`. SQL migrations remain authority.

## public.users

Primary key: user_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| user_id | UUID | no | PK |
| email | TEXT | no |  |
| password_hash | TEXT | no |  |
| display_name | TEXT | no |  |
| role | TEXT | no |  |
| recorded_at | TIMESTAMP | no |  |

Index users_email_ci UNIQUE: [None]

CHECK: `length(TRIM(BOTH FROM display_name)) > 0`

CHECK: `email ~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'::text`

CHECK: `password_hash ~ '^\$2[aby]\$[0-9]{2}\$.{53}$'::text`

CHECK: `role = ANY (ARRAY['advocate'::text, 'paralegal'::text, 'client'::text, 'admin'::text, 'auditor'::text])`

## public.alembic_version

Primary key: version_num

| Column | SQL type | Null? | Key |
|---|---|---|---|
| version_num | VARCHAR(32) | no | PK |

## public.courts

Primary key: court_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| court_id | UUID | no | PK |
| name | TEXT | no |  |
| level | TEXT | no |  |
| city | TEXT | no |  |

Alternate UNIQUE: name, level, city

Index courts_name_level_city_key UNIQUE: ['name', 'level', 'city']

## public.advocates

Primary key: advocate_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| advocate_id | UUID | no | PK |
| user_id | UUID | no |  FK |
| bar_council_no | TEXT | no |  |

Alternate UNIQUE: bar_council_no

Alternate UNIQUE: user_id

Index advocates_bar_council_no_key UNIQUE: ['bar_council_no']

Index advocates_user_id_key UNIQUE: ['user_id']

CHECK: `length(TRIM(BOTH FROM bar_council_no)) > 0`

FK (user_id) → public.users (user_id)

## public.job_outbox

Primary key: job_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| job_id | UUID | no | PK |
| doc_id | UUID | no |  FK |
| version | INTEGER | no |  FK |
| sha256 | TEXT | no |  FK |
| job_type | TEXT | no |  |
| status | TEXT | no |  |
| attempts | INTEGER | no |  |
| available_at | TIMESTAMP | no |  |
| locked_at | TIMESTAMP | yes |  |
| last_error | TEXT | yes |  |
| recorded_at | TIMESTAMP | no |  |
| lease_token | UUID | yes |  |
| lease_expires_at | TIMESTAMP | yes |  |
| language | TEXT | no |  |
| completed_at | TIMESTAMP | yes |  |

Alternate UNIQUE: doc_id, version, job_type

Index job_outbox_doc_id_version_job_type_key UNIQUE: ['doc_id', 'version', 'job_type']

Index job_outbox_poll: ['status', 'available_at']

CHECK: `attempts >= 0`

CHECK: `job_type = ANY (ARRAY['ocr_analysis'::text, 'reconcile'::text])`

CHECK: `language = ANY (ARRAY['eng'::text, 'hin'::text, 'kan'::text, 'eng+hin+kan'::text])`

CHECK: `status = ANY (ARRAY['queued'::text, 'processing'::text, 'succeeded'::text, 'failed'::text])`

FK (doc_id, version, sha256) → public.document_versions (doc_id, version, sha256)

## public.documents

Primary key: doc_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| doc_id | UUID | no | PK |
| case_id | UUID | no |  FK |
| title | TEXT | no |  |
| doc_type | TEXT | no |  |
| privilege_level | TEXT | no |  |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: case_id, doc_id

Index documents_case: ['case_id']

Index documents_case_id_doc_id_key UNIQUE: ['case_id', 'doc_id']

CHECK: `privilege_level = ANY (ARRAY['standard'::text, 'confidential'::text, 'privileged'::text])`

FK (case_id) → public.cases (case_id)

## public.document_versions

Primary key: doc_id, version

| Column | SQL type | Null? | Key |
|---|---|---|---|
| doc_id | UUID | no | PK FK |
| version | INTEGER | no | PK |
| sha256 | TEXT | no |  |
| storage_key | TEXT | no |  |
| byte_size | BIGINT | no |  |
| mime_type | TEXT | no |  |
| uploaded_by | UUID | no |  FK |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: doc_id, version, sha256

Alternate UNIQUE: storage_key

Index document_versions_doc_id_version_sha256_key UNIQUE: ['doc_id', 'version', 'sha256']

Index document_versions_storage_key_key UNIQUE: ['storage_key']

CHECK: `byte_size > 0`

CHECK: `sha256 ~ '^[0-9a-f]{64}$'::text`

CHECK: `length(TRIM(BOTH FROM storage_key)) > 0`

CHECK: `version > 0`

FK (doc_id) → public.documents (doc_id)

FK (uploaded_by) → public.users (user_id)

## public.custody_events

Primary key: entry_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| entry_id | UUID | no | PK |
| doc_id | UUID | no |  FK |
| version | INTEGER | no |  FK |
| sequence_no | BIGINT | no |  |
| action | TEXT | no |  |
| actor_id | UUID | no |  FK |
| ts | TIMESTAMP | no |  |
| details | JSONB | no |  |
| prev_hash | TEXT | no |  |
| entry_hash | TEXT | no |  |

Alternate UNIQUE: doc_id, sequence_no

Alternate UNIQUE: entry_id, doc_id, version

Index custody_events_doc_id_sequence_no_key UNIQUE: ['doc_id', 'sequence_no']

Index custody_events_entry_id_doc_id_version_key UNIQUE: ['entry_id', 'doc_id', 'version']

CHECK: `action = ANY (ARRAY['uploaded'::text, 'viewed'::text, 'downloaded'::text, 'verified'::text, 'annotated'::text])`

CHECK: `jsonb_typeof(details) = 'object'::text`

CHECK: `entry_hash ~ '^[0-9a-f]{64}$'::text`

CHECK: `prev_hash ~ '^[0-9a-f]{64}$'::text`

FK (actor_id) → public.users (user_id)

FK (doc_id, version) → public.document_versions (doc_id, version)

## public.hearing_date_revisions

Primary key: revision_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| revision_id | UUID | no | PK |
| hearing_id | UUID | no |  FK |
| hearing_date | DATE | no |  |
| effective_at | TIMESTAMP | no |  |
| recorded_at | TIMESTAMP | no |  |
| origin | TEXT | no |  |
| supersedes_revision_id | UUID | yes |  FK |
| pending_fact_id | UUID | yes |  FK |
| doc_id | UUID | yes |  FK |
| version | INTEGER | yes |  FK |
| sha256 | TEXT | yes |  FK |
| source_page | INTEGER | yes |  |
| source_entry_id | UUID | yes |  FK |
| reviewed_by | UUID | yes |  FK |
| reviewed_at | TIMESTAMP | yes |  |
| review_reason | TEXT | no |  |
| changed_by | UUID | yes |  FK |

Alternate UNIQUE: hearing_id, recorded_at

Alternate UNIQUE: pending_fact_id

Alternate UNIQUE: revision_id, hearing_id

Index hearing_date_revisions_hearing_id_recorded_at_key UNIQUE: ['hearing_id', 'recorded_at']

Index hearing_date_revisions_pending_fact_id_key UNIQUE: ['pending_fact_id']

Index hearing_date_revisions_revision_id_hearing_id_key UNIQUE: ['revision_id', 'hearing_id']

Index hearing_one_baseline UNIQUE: ['hearing_id']

Index hearing_one_successor UNIQUE: ['supersedes_revision_id']

Index hearing_revision_as_of: ['hearing_id', 'effective_at', 'recorded_at']

CHECK: `isfinite(recorded_at) AND isfinite(hearing_date)`

CHECK: `length(TRIM(BOTH FROM review_reason)) > 0`

CHECK: `source_page > 0`

CHECK: `origin = 'baseline'::text AND supersedes_revision_id IS NULL AND effective_at = '-infinity'::timestamp with time zone AND pending_fact_id IS NULL AND doc_id IS NULL AND version IS NULL AND sha256 IS NULL AND source_page IS NULL AND source_entry_id IS NULL AND reviewed_by IS NULL AND reviewed_at IS NULL AND changed_by IS NULL OR origin = 'approved'::text AND supersedes_revision_id IS NOT NULL AND isfinite(effective_at) AND pending_fact_id IS NOT NULL AND doc_id IS NOT NULL AND version IS NOT NULL AND sha256 IS NOT NULL AND source_page IS NOT NULL AND source_entry_id IS NOT NULL AND reviewed_by IS NOT NULL AND changed_by IS NULL AND reviewed_at IS NOT NULL AND isfinite(reviewed_at) AND effective_at <= reviewed_at AND reviewed_at <= recorded_at OR origin = 'manual'::text AND supersedes_revision_id IS NOT NULL AND isfinite(effective_at) AND pending_fact_id IS NULL AND doc_id IS NULL AND version IS NULL AND sha256 IS NULL AND source_page IS NULL AND source_entry_id IS NULL AND reviewed_by IS NULL AND changed_by IS NOT NULL AND reviewed_at IS NOT NULL AND effective_at <= reviewed_at AND reviewed_at <= recorded_at`

FK (changed_by) → public.users (user_id)

FK (doc_id, version, sha256) → public.document_versions (doc_id, version, sha256)

FK (hearing_id) → public.hearings (hearing_id)

FK (pending_fact_id) → public.pending_facts (fact_id)

FK (reviewed_by) → public.advocates (advocate_id)

FK (source_entry_id, doc_id, version) → public.custody_events (entry_id, doc_id, version)

FK (supersedes_revision_id, hearing_id) → public.hearing_date_revisions (revision_id, hearing_id)

## public.task_alerts

Primary key: task_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| task_id | UUID | no | PK FK |
| case_id | UUID | no |  FK |
| title | TEXT | no |  |
| due_date | DATE | no |  |
| status | TEXT | no |  |

FK (case_id) → public.cases (case_id)

FK (task_id) → public.tasks (task_id)

## public.statutes

Primary key: statute_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| statute_id | UUID | no | PK |
| act_name | TEXT | no |  |
| section | TEXT | no |  |

Alternate UNIQUE: act_name, section

Index statutes_act_name_section_key UNIQUE: ['act_name', 'section']

## public.case_statute

Primary key: case_id, statute_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| case_id | UUID | no | PK FK |
| statute_id | UUID | no | PK FK |

Index case_statute_statute: ['statute_id']

FK (case_id) → public.cases (case_id)

FK (statute_id) → public.statutes (statute_id)

## public.payments

Primary key: payment_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| payment_id | UUID | no | PK |
| invoice_id | UUID | no |  FK |
| amount | NUMERIC(12, 2) | no |  |
| paid_on | DATE | no |  |
| reference | TEXT | no |  |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: reference

Index payments_invoice: ['invoice_id']

Index payments_reference_key UNIQUE: ['reference']

CHECK: `amount > 0::numeric`

FK (invoice_id) → public.invoices (invoice_id)

## public.cases

Primary key: case_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| case_id | UUID | no | PK |
| court_id | UUID | no |  FK |
| case_no | TEXT | no |  |
| case_type | TEXT | no |  |
| status | TEXT | no |  |
| filed_on | DATE | no |  |
| closed_on | DATE | yes |  |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: court_id, case_no

Index cases_case_no: ['case_no']

Index cases_court_id_case_no_key UNIQUE: ['court_id', 'case_no']

CHECK: `length(TRIM(BOTH FROM case_no)) > 0`

CHECK: `status = 'closed'::text) = (closed_on IS NOT NULL`

CHECK: `closed_on IS NULL OR closed_on >= filed_on`

CHECK: `status = ANY (ARRAY['filed'::text, 'active'::text, 'stayed'::text, 'closed'::text])`

FK (court_id) → public.courts (court_id)

## public.party_contacts

Primary key: contact_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| contact_id | UUID | no | PK |
| party_id | UUID | no |  FK |
| kind | TEXT | no |  |
| label | TEXT | no |  |
| value_ciphertext | BYTEA | no |  |

Alternate UNIQUE: party_id, kind, label

Index party_contacts_party_id_kind_label_key UNIQUE: ['party_id', 'kind', 'label']

CHECK: `kind = ANY (ARRAY['email'::text, 'phone'::text, 'address'::text])`

FK (party_id) → public.parties (party_id)

## public.case_party

Primary key: case_id, party_id, role, valid_from

| Column | SQL type | Null? | Key |
|---|---|---|---|
| case_id | UUID | no | PK FK |
| party_id | UUID | no | PK FK |
| role | TEXT | no | PK |
| valid_from | DATE | no | PK |
| valid_to | DATE | yes |  |
| recorded_at | TIMESTAMP | no |  |

Index case_party_case_id_party_id_role_daterange_excl: ['case_id', 'party_id', 'role', None]

Index case_party_party: ['party_id']

CHECK: `valid_to IS NULL OR valid_to > valid_from`

CHECK: `length(TRIM(BOTH FROM role)) > 0`

FK (case_id) → public.cases (case_id)

FK (party_id) → public.parties (party_id)

## public.case_advocate

Primary key: case_id, advocate_id, role, valid_from

| Column | SQL type | Null? | Key |
|---|---|---|---|
| case_id | UUID | no | PK FK |
| advocate_id | UUID | no | PK FK |
| role | TEXT | no | PK |
| valid_from | DATE | no | PK |
| valid_to | DATE | yes |  |
| recorded_at | TIMESTAMP | no |  |

Index case_advocate_advocate: ['advocate_id']

Index case_advocate_case_id_advocate_id_role_daterange_excl: ['case_id', 'advocate_id', 'role', None]

CHECK: `valid_to IS NULL OR valid_to > valid_from`

CHECK: `length(TRIM(BOTH FROM role)) > 0`

FK (advocate_id) → public.advocates (advocate_id)

FK (case_id) → public.cases (case_id)

## public.hearings

Primary key: hearing_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| hearing_id | UUID | no | PK |
| case_id | UUID | no |  FK |
| hearing_date | DATE | no |  |
| judge | TEXT | no |  |
| outcome | TEXT | yes |  |
| next_date | DATE | yes |  |
| delay_days | INTEGER | yes |  |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: hearing_id, case_id

Index hearings_case_date: ['case_id', 'hearing_date']

Index hearings_date: ['hearing_date']

Index hearings_identity_case UNIQUE: ['hearing_id', 'case_id']

CHECK: `next_date IS NULL OR next_date >= hearing_date`

FK (case_id) → public.cases (case_id)

## public.tasks

Primary key: task_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| task_id | UUID | no | PK |
| case_id | UUID | no |  FK |
| assigned_to | UUID | yes |  FK |
| title | TEXT | no |  |
| due_date | DATE | no |  |
| status | TEXT | no |  |
| recorded_at | TIMESTAMP | no |  |

Index tasks_case_due: ['case_id', 'due_date']

CHECK: `status = ANY (ARRAY['todo'::text, 'in_progress'::text, 'done'::text, 'cancelled'::text])`

FK (assigned_to) → public.users (user_id)

FK (case_id) → public.cases (case_id)

## public.invoices

Primary key: invoice_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| invoice_id | UUID | no | PK |
| case_id | UUID | no |  FK |
| invoice_no | TEXT | no |  |
| amount | NUMERIC(12, 2) | no |  |
| currency | TEXT | no |  |
| status | TEXT | no |  |
| issued_on | DATE | no |  |
| due_on | DATE | no |  |

Alternate UNIQUE: invoice_no

Index invoices_case: ['case_id']

Index invoices_invoice_no_key UNIQUE: ['invoice_no']

CHECK: `amount > 0::numeric`

CHECK: `due_on >= issued_on`

CHECK: `currency = 'INR'::text`

CHECK: `status = ANY (ARRAY['draft'::text, 'issued'::text, 'void'::text])`

FK (case_id) → public.cases (case_id)

## public.case_access

Primary key: case_id, user_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| case_id | UUID | no | PK FK |
| user_id | UUID | no | PK FK |
| access_level | TEXT | no |  |
| granted_by | UUID | no |  FK |
| recorded_at | TIMESTAMP | no |  |

Index case_access_user: ['user_id']

CHECK: `access_level = ANY (ARRAY['read'::text, 'write'::text, 'manage'::text])`

FK (case_id) → public.cases (case_id)

FK (granted_by) → public.users (user_id)

FK (user_id) → public.users (user_id)

## public.parties

Primary key: party_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| party_id | UUID | no | PK |
| name_ciphertext | BYTEA | no |  |
| party_type | TEXT | no |  |
| recorded_at | TIMESTAMP | no |  |
| created_by | UUID | yes |  FK |

CHECK: `party_type = ANY (ARRAY['person'::text, 'organization'::text])`

FK (created_by) → public.users (user_id)

## public.pending_facts

Primary key: fact_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| fact_id | UUID | no | PK |
| case_id | UUID | no |  FK |
| doc_id | UUID | no |  FK |
| version | INTEGER | no |  FK |
| sha256 | TEXT | no |  FK |
| fact_type | TEXT | no |  |
| proposed_value | JSONB | no |  |
| confidence | NUMERIC(5, 4) | no |  |
| source_page | INTEGER | no |  |
| source_entry_id | UUID | no |  FK |
| model_version | TEXT | no |  |
| status | TEXT | no |  |
| reviewed_by | UUID | yes |  FK |
| reviewed_at | TIMESTAMP | yes |  |
| recorded_at | TIMESTAMP | no |  |
| target_hearing_id | UUID | yes |  FK |
| proposed_hearing_date | DATE | yes |  |
| hearing_effective_at | TIMESTAMP | yes |  |
| hearing_base_revision_id | UUID | yes |  FK |
| review_reason | TEXT | yes |  |
| analysis_key | TEXT | yes |  FK |
| candidate_key | TEXT | yes |  |
| extraction_method | TEXT | yes |  |
| source_excerpt | TEXT | yes |  |
| confidence_available | BOOLEAN | no |  |

Index fact_analysis_candidate UNIQUE: ['analysis_key', 'candidate_key']

Index pending_facts_case_status: ['case_id', 'status']

Index pending_facts_hearing: ['target_hearing_id']

CHECK: `analysis_key IS NULL OR candidate_key IS NOT NULL AND length(source_excerpt) > 0 AND extraction_method IS NOT NULL AND (status = 'pending'::text OR review_reason IS NOT NULL AND length(TRIM(BOTH FROM review_reason)) > 0)`

CHECK: `target_hearing_id IS NULL AND proposed_hearing_date IS NULL AND hearing_effective_at IS NULL AND hearing_base_revision_id IS NULL OR target_hearing_id IS NOT NULL AND fact_type = 'hearing'::text AND proposed_hearing_date IS NOT NULL AND isfinite(proposed_hearing_date) AND hearing_effective_at IS NOT NULL AND isfinite(hearing_effective_at) AND hearing_base_revision_id IS NOT NULL AND NOT (proposed_value ->> 'hearing_date'::text) IS DISTINCT FROM to_char(proposed_hearing_date::timestamp with time zone, 'YYYY-MM-DD'::text) AND (status = 'pending'::text AND review_reason IS NULL OR status <> 'pending'::text AND length(TRIM(BOTH FROM review_reason)) > 0 AND review_reason IS NOT NULL)`

CHECK: `status = 'pending'::text AND reviewed_by IS NULL AND reviewed_at IS NULL OR status <> 'pending'::text AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL`

CHECK: `confidence >= 0::numeric AND confidence <= 1::numeric`

CHECK: `fact_type = ANY (ARRAY['hearing'::text, 'party'::text, 'statute'::text])`

CHECK: `jsonb_typeof(proposed_value) = 'object'::text`

CHECK: `source_page > 0`

CHECK: `status = ANY (ARRAY['pending'::text, 'approved'::text, 'rejected'::text])`

FK (hearing_base_revision_id, target_hearing_id) → public.hearing_date_revisions (revision_id, hearing_id)

FK (target_hearing_id, case_id) → public.hearings (hearing_id, case_id)

FK (analysis_key) → public.analysis_results (analysis_key)

FK (case_id, doc_id) → public.documents (case_id, doc_id)

FK (doc_id, version, sha256) → public.document_versions (doc_id, version, sha256)

FK (reviewed_by) → public.advocates (advocate_id)

FK (source_entry_id, doc_id, version) → public.custody_events (entry_id, doc_id, version)

## public.version_blobs

Primary key: doc_id, version

| Column | SQL type | Null? | Key |
|---|---|---|---|
| doc_id | UUID | no | PK FK |
| version | INTEGER | no | PK FK |
| gridfs_id | UUID | no |  |
| filename | TEXT | no |  |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: gridfs_id

Index version_blobs_gridfs_id_key UNIQUE: ['gridfs_id']

FK (doc_id, version) → public.document_versions (doc_id, version)

## public.integrity_reports

Primary key: report_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| report_id | UUID | no | PK |
| doc_id | UUID | no |  FK |
| generated_by | UUID | no |  FK |
| recorded_at | TIMESTAMP | no |  |
| report_body | TEXT | no |  |
| sha256 | TEXT | yes |  |

CHECK: `(report_body::jsonb ->> 'doc_id'::text) = doc_id::text`

CHECK: `(report_body::jsonb ->> 'report_id'::text) = report_id::text`

CHECK: `jsonb_typeof(report_body::jsonb) = 'object'::text`

CHECK: `NOT (report_body::jsonb ->> 'doc_id'::text) IS DISTINCT FROM doc_id::text AND NOT (report_body::jsonb ->> 'report_id'::text) IS DISTINCT FROM report_id::text AND NOT (report_body::jsonb ->> 'generated_by'::text) IS DISTINCT FROM generated_by::text`

FK (doc_id) → public.documents (doc_id)

FK (generated_by) → public.users (user_id)

## public.trained_analysis_registry

Primary key: analysis_key

| Column | SQL type | Null? | Key |
|---|---|---|---|
| analysis_key | TEXT | no | PK |
| doc_id | UUID | no |  FK |
| version | INTEGER | no |  FK |
| sha256 | TEXT | no |  FK |
| model_sha256 | TEXT | no |  |
| result_sha256 | TEXT | no |  |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: doc_id, version, model_sha256

Index trained_analysis_registry_doc_id_version_model_sha256_key UNIQUE: ['doc_id', 'version', 'model_sha256']

CHECK: `model_sha256 ~ '^[0-9a-f]{64}$'::text`

CHECK: `result_sha256 ~ '^[0-9a-f]{64}$'::text`

FK (doc_id, version, sha256) → public.document_versions (doc_id, version, sha256)

## public.analysis_results

Primary key: analysis_key

| Column | SQL type | Null? | Key |
|---|---|---|---|
| analysis_key | TEXT | no | PK |
| doc_id | UUID | no |  FK |
| version | INTEGER | no |  FK |
| sha256 | TEXT | no |  FK |
| pipeline_version | TEXT | no |  |
| language | TEXT | no |  |
| result_sha256 | TEXT | no |  |
| job_id | UUID | no |  FK |
| recorded_at | TIMESTAMP | no |  |

Alternate UNIQUE: doc_id, version, sha256, pipeline_version, language

Index analysis_results_doc_id_version_sha256_pipeline_version_lan_key UNIQUE: ['doc_id', 'version', 'sha256', 'pipeline_version', 'language']

CHECK: `result_sha256 ~ '^[0-9a-f]{64}$'::text`

FK (doc_id, version, sha256) → public.document_versions (doc_id, version, sha256)

FK (job_id) → public.job_outbox (job_id)

## public.activity_events

Primary key: event_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| event_id | UUID | no | PK |
| actor_id | UUID | yes |  FK |
| principal | TEXT | no |  |
| case_id | UUID | yes |  FK |
| doc_id | UUID | yes |  FK |
| version | INTEGER | yes |  |
| action | TEXT | no |  |
| details | JSONB | no |  |
| recorded_at | TIMESTAMP | no |  |

CHECK: `principal = ANY (ARRAY['user'::text, 'worker'::text, 'reconciler'::text])`

FK (actor_id) → public.users (user_id)

FK (case_id) → public.cases (case_id)

FK (doc_id) → public.documents (doc_id)

## auth.sessions

Primary key: token_hash

| Column | SQL type | Null? | Key |
|---|---|---|---|
| token_hash | TEXT | no | PK |
| user_id | UUID | no |  FK |
| expires_at | TIMESTAMP | no |  |

Index sessions_user: ['user_id']

FK (user_id) → public.users (user_id)

## auth.login_attempts

Primary key: email

| Column | SQL type | Null? | Key |
|---|---|---|---|
| email | TEXT | no | PK |
| failures | INTEGER | no |  |
| window_start | TIMESTAMP | no |  |

## vault.uploads

Primary key: upload_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| upload_id | UUID | no | PK |
| actor_id | UUID | no |  FK |
| fingerprint | TEXT | no |  |
| payload | JSONB | no |  |
| sha256 | TEXT | no |  |
| byte_size | BIGINT | no |  |
| mime_type | TEXT | no |  |
| filename | TEXT | no |  |
| state | TEXT | no |  |
| case_id | UUID | yes |  FK |
| doc_id | UUID | yes |  FK |
| version | INTEGER | yes |  FK |
| created_at | TIMESTAMP | no |  |
| updated_at | TIMESTAMP | no |  |

Index uploads_recovery: ['state', 'updated_at']

CHECK: `byte_size > 0 AND byte_size <= 20971520`

CHECK: `state = 'registered'::text AND case_id IS NOT NULL AND doc_id IS NOT NULL AND version IS NOT NULL OR state <> 'registered'::text AND doc_id IS NULL AND version IS NULL AND case_id IS NULL`

CHECK: `fingerprint ~ '^[0-9a-f]{64}$'::text`

CHECK: `jsonb_typeof(payload) = 'object'::text`

CHECK: `sha256 ~ '^[0-9a-f]{64}$'::text`

CHECK: `state = ANY (ARRAY['staging'::text, 'registered'::text, 'failed'::text, 'cleaned'::text])`

FK (actor_id) → public.users (user_id)

FK (case_id) → public.cases (case_id)

FK (doc_id, version) → public.document_versions (doc_id, version)

## ocr.audit_deliveries

Primary key: event_id

| Column | SQL type | Null? | Key |
|---|---|---|---|
| event_id | UUID | no | PK FK |
| body_sha256 | TEXT | no |  |
| delivered_at | TIMESTAMP | no |  |

FK (event_id) → public.activity_events (event_id)

## Views

- public.official_hearing_dates
- public.invoice_balances
- public.deadline_alerts
- public.cause_list
- public.advocate_workload
- public.report_cases
- public.report_hearings
- public.report_tasks
- public.report_billing

Diagram edges show referential parent→child direction; exact optionality and composite/alternate keys are authoritative in this catalog and SQL. One-to-one advocate profile follows UNIQUE(user_id); junction tenure uses composite keys.
