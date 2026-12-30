CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TABLE users (
    user_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    email text NOT NULL CHECK (email ~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'),
    password_hash text NOT NULL CHECK (password_hash ~ '^\$2[aby]\$[0-9]{2}\$.{53}$'),
    display_name text NOT NULL CHECK (length(trim(display_name)) > 0),
    role text NOT NULL CHECK (role IN ('advocate','paralegal','client','admin','auditor')),
    recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX users_email_ci ON users(lower(email));
CREATE TABLE advocates (
    advocate_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL UNIQUE REFERENCES users(user_id),
    bar_council_no text NOT NULL UNIQUE CHECK (length(trim(bar_council_no)) > 0)
);
CREATE TABLE courts (
    court_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    level text NOT NULL,
    city text NOT NULL,
    UNIQUE (name, level, city)
);
CREATE TABLE cases (
    case_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    court_id uuid NOT NULL REFERENCES courts(court_id),
    case_no text NOT NULL CHECK (length(trim(case_no)) > 0),
    case_type text NOT NULL,
    status text NOT NULL DEFAULT 'filed' CHECK (status IN ('filed','active','stayed','closed')),
    filed_on date NOT NULL,
    closed_on date,
    recorded_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (court_id, case_no),
    CHECK ((status = 'closed') = (closed_on IS NOT NULL)),
    CHECK (closed_on IS NULL OR closed_on >= filed_on)
);
CREATE INDEX cases_case_no ON cases(case_no);
CREATE TABLE case_access (
    case_id uuid NOT NULL REFERENCES cases(case_id),
    user_id uuid NOT NULL REFERENCES users(user_id),
    access_level text NOT NULL CHECK (access_level IN ('read','write','manage')),
    granted_by uuid NOT NULL REFERENCES users(user_id),
    recorded_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (case_id, user_id)
);
CREATE INDEX case_access_user ON case_access(user_id);
CREATE TABLE parties (
    party_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name_ciphertext bytea NOT NULL,
    party_type text NOT NULL CHECK (party_type IN ('person','organization')),
    recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE party_contacts (
    contact_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    party_id uuid NOT NULL REFERENCES parties(party_id),
    kind text NOT NULL CHECK (kind IN ('email','phone','address')),
    label text NOT NULL DEFAULT 'primary',
    value_ciphertext bytea NOT NULL,
    UNIQUE (party_id, kind, label)
);
CREATE TABLE case_party (
    case_id uuid NOT NULL REFERENCES cases(case_id),
    party_id uuid NOT NULL REFERENCES parties(party_id),
    role text NOT NULL CHECK (length(trim(role)) > 0),
    valid_from date NOT NULL,
    valid_to date,
    recorded_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (case_id, party_id, role, valid_from),
    CHECK (valid_to IS NULL OR valid_to > valid_from),
    EXCLUDE USING gist (case_id WITH =, party_id WITH =, role WITH =,
                       daterange(valid_from, valid_to, '[)') WITH &&)
);
CREATE INDEX case_party_party ON case_party(party_id);
CREATE TABLE case_advocate (
    case_id uuid NOT NULL REFERENCES cases(case_id),
    advocate_id uuid NOT NULL REFERENCES advocates(advocate_id),
    role text NOT NULL CHECK (length(trim(role)) > 0),
    valid_from date NOT NULL,
    valid_to date,
    recorded_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (case_id, advocate_id, role, valid_from),
    CHECK (valid_to IS NULL OR valid_to > valid_from),
    EXCLUDE USING gist (case_id WITH =, advocate_id WITH =, role WITH =,
                       daterange(valid_from, valid_to, '[)') WITH &&)
);
CREATE INDEX case_advocate_advocate ON case_advocate(advocate_id);
CREATE TABLE statutes (
    statute_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    act_name text NOT NULL,
    section text NOT NULL,
    UNIQUE (act_name, section)
);
CREATE TABLE case_statute (
    case_id uuid NOT NULL REFERENCES cases(case_id),
    statute_id uuid NOT NULL REFERENCES statutes(statute_id),
    PRIMARY KEY (case_id, statute_id)
);
CREATE INDEX case_statute_statute ON case_statute(statute_id);
CREATE TABLE hearings (
    hearing_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    case_id uuid NOT NULL REFERENCES cases(case_id),
    hearing_date date NOT NULL,
    judge text NOT NULL,
    outcome text,
    next_date date,
    delay_days integer GENERATED ALWAYS AS (next_date - hearing_date) STORED,
    recorded_at timestamptz NOT NULL DEFAULT now(),
    CHECK (next_date IS NULL OR next_date >= hearing_date)
);
CREATE INDEX hearings_case_date ON hearings(case_id, hearing_date);
CREATE INDEX hearings_date ON hearings(hearing_date);
CREATE TABLE tasks (
    task_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    case_id uuid NOT NULL REFERENCES cases(case_id),
    assigned_to uuid REFERENCES users(user_id),
    title text NOT NULL,
    due_date date NOT NULL,
    status text NOT NULL DEFAULT 'todo' CHECK (status IN ('todo','in_progress','done','cancelled')),
    recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX tasks_case_due ON tasks(case_id,due_date);
CREATE TABLE invoices (
    invoice_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    case_id uuid NOT NULL REFERENCES cases(case_id),
    invoice_no text NOT NULL UNIQUE,
    amount numeric(12,2) NOT NULL CHECK (amount > 0),
    currency text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
    status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','void')),
    issued_on date NOT NULL,
    due_on date NOT NULL,
    CHECK (due_on >= issued_on)
);
CREATE INDEX invoices_case ON invoices(case_id);
CREATE TABLE payments (
    payment_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    invoice_id uuid NOT NULL REFERENCES invoices(invoice_id),
    amount numeric(12,2) NOT NULL CHECK (amount > 0),
    paid_on date NOT NULL,
    reference text NOT NULL UNIQUE,
    recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX payments_invoice ON payments(invoice_id);
CREATE VIEW invoice_balances AS
 SELECT i.*, coalesce(p.paid,0) AS paid_amount, i.amount-coalesce(p.paid,0) AS balance,
 CASE WHEN i.status = 'void' THEN 'void' WHEN i.status = 'draft' THEN 'draft'
      WHEN coalesce(p.paid,0) = i.amount THEN 'paid'
      WHEN coalesce(p.paid,0) > 0 THEN 'partial' ELSE 'unpaid' END AS payment_status
 FROM invoices i LEFT JOIN (SELECT invoice_id,sum(amount) paid FROM payments GROUP BY invoice_id) p
 ON p.invoice_id=i.invoice_id;
CREATE TABLE documents (
    doc_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    case_id uuid NOT NULL REFERENCES cases(case_id),
    title text NOT NULL,
    doc_type text NOT NULL,
    privilege_level text NOT NULL CHECK (privilege_level IN ('standard','confidential','privileged')),
    recorded_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (case_id, doc_id)
);
CREATE INDEX documents_case ON documents(case_id);
CREATE TABLE document_versions (
    doc_id uuid NOT NULL REFERENCES documents(doc_id),
    version integer NOT NULL CHECK (version > 0),
    sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
    storage_key text NOT NULL UNIQUE CHECK (length(trim(storage_key)) > 0),
    byte_size bigint NOT NULL CHECK (byte_size > 0),
    mime_type text NOT NULL,
    uploaded_by uuid NOT NULL REFERENCES users(user_id),
    recorded_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (doc_id, version),
    UNIQUE (doc_id, version, sha256)
);
CREATE TABLE custody_events (
    entry_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sequence_no bigint NOT NULL,
    action text NOT NULL CHECK (action IN ('uploaded','viewed','downloaded','verified','annotated')),
    actor_id uuid NOT NULL REFERENCES users(user_id),
    ts timestamptz NOT NULL,
    details jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(details) = 'object'),
    prev_hash text NOT NULL CHECK (prev_hash ~ '^[0-9a-f]{64}$'),
    entry_hash text NOT NULL CHECK (entry_hash ~ '^[0-9a-f]{64}$'),
    FOREIGN KEY (doc_id,version) REFERENCES document_versions(doc_id,version),
    UNIQUE (doc_id,sequence_no),
    UNIQUE (entry_id,doc_id,version)
);
CREATE TABLE pending_facts (
    fact_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    case_id uuid NOT NULL,
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sha256 text NOT NULL,
    fact_type text NOT NULL CHECK (fact_type IN ('hearing','party','statute')),
    proposed_value jsonb NOT NULL CHECK (jsonb_typeof(proposed_value) = 'object'),
    confidence numeric(5,4) NOT NULL CHECK (confidence BETWEEN 0 AND 1),
    source_page integer NOT NULL CHECK (source_page > 0),
    source_entry_id uuid NOT NULL,
    model_version text NOT NULL,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
    reviewed_by uuid REFERENCES advocates(advocate_id),
    reviewed_at timestamptz,
    recorded_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (case_id,doc_id) REFERENCES documents(case_id,doc_id),
    FOREIGN KEY (source_entry_id,doc_id,version) REFERENCES custody_events(entry_id,doc_id,version),
    FOREIGN KEY (doc_id,version,sha256) REFERENCES document_versions(doc_id,version,sha256),
    CHECK ((status = 'pending' AND reviewed_by IS NULL AND reviewed_at IS NULL)
        OR (status <> 'pending' AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL))
);
CREATE INDEX pending_facts_case_status ON pending_facts(case_id,status);
CREATE TABLE job_outbox (
    job_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    doc_id uuid NOT NULL,
    version integer NOT NULL,
    sha256 text NOT NULL,
    job_type text NOT NULL CHECK (job_type IN ('ocr_analysis','reconcile')),
    status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued','processing','succeeded','failed')),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    available_at timestamptz NOT NULL DEFAULT now(),
    locked_at timestamptz,
    last_error text,
    recorded_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (doc_id,version,sha256) REFERENCES document_versions(doc_id,version,sha256),
    UNIQUE (doc_id,version,job_type)
);
CREATE INDEX job_outbox_poll ON job_outbox(status,available_at);

-- Explicit transition edges; a CHECK on the status vocabulary alone is insufficient.
CREATE FUNCTION enforce_transition() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE initial_status text; allowed boolean;
BEGIN
 initial_status := CASE TG_TABLE_NAME WHEN 'cases' THEN 'filed' WHEN 'tasks' THEN 'todo'
   WHEN 'invoices' THEN 'draft' WHEN 'pending_facts' THEN 'pending' WHEN 'job_outbox' THEN 'queued' END;
 IF TG_OP = 'INSERT' THEN
   IF NEW.status <> initial_status THEN RAISE EXCEPTION 'invalid initial status on %', TG_TABLE_NAME USING ERRCODE='23514'; END IF;
   RETURN NEW;
 END IF;
 IF NEW.status = OLD.status THEN RETURN NEW; END IF;
 allowed := CASE TG_TABLE_NAME
 WHEN 'cases' THEN (OLD.status,NEW.status) IN (('filed','active'),('filed','closed'),('active','stayed'),('active','closed'),('stayed','active'),('stayed','closed'))
 WHEN 'tasks' THEN (OLD.status,NEW.status) IN (('todo','in_progress'),('todo','cancelled'),('in_progress','done'),('in_progress','cancelled'))
 WHEN 'invoices' THEN (OLD.status,NEW.status) IN (('draft','issued'),('draft','void'),('issued','void'))
 WHEN 'pending_facts' THEN (OLD.status,NEW.status) IN (('pending','approved'),('pending','rejected'))
 WHEN 'job_outbox' THEN (OLD.status,NEW.status) IN (('queued','processing'),('processing','succeeded'),('processing','failed'),('failed','queued'))
 ELSE false END;
 IF NOT allowed THEN RAISE EXCEPTION 'invalid % transition: % -> %',TG_TABLE_NAME,OLD.status,NEW.status USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER cases_transition BEFORE INSERT OR UPDATE ON cases FOR EACH ROW EXECUTE FUNCTION enforce_transition();
CREATE TRIGGER tasks_transition BEFORE INSERT OR UPDATE ON tasks FOR EACH ROW EXECUTE FUNCTION enforce_transition();
CREATE TRIGGER invoices_transition BEFORE INSERT OR UPDATE ON invoices FOR EACH ROW EXECUTE FUNCTION enforce_transition();
CREATE TRIGGER facts_transition BEFORE INSERT OR UPDATE ON pending_facts FOR EACH ROW EXECUTE FUNCTION enforce_transition();
CREATE TRIGGER outbox_transition BEFORE INSERT OR UPDATE ON job_outbox FOR EACH ROW EXECUTE FUNCTION enforce_transition();

CREATE FUNCTION reject_mutation() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION '% is append-only', TG_TABLE_NAME USING ERRCODE='23514'; END $$;
CREATE TRIGGER versions_immutable BEFORE UPDATE OR DELETE ON document_versions FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER versions_no_truncate BEFORE TRUNCATE ON document_versions FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER custody_immutable BEFORE UPDATE OR DELETE ON custody_events FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER custody_no_truncate BEFORE TRUNCATE ON custody_events FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER payments_immutable BEFORE UPDATE OR DELETE ON payments FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER payments_no_truncate BEFORE TRUNCATE ON payments FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();

CREATE FUNCTION check_payment() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE inv invoices; paid numeric;
BEGIN
 SELECT * INTO inv FROM invoices WHERE invoice_id=NEW.invoice_id FOR UPDATE;
 IF NOT FOUND THEN RETURN NEW; END IF; -- FK supplies missing-invoice error.
 SELECT coalesce(sum(amount),0) INTO paid FROM payments WHERE invoice_id=NEW.invoice_id;
 IF inv.status <> 'issued' OR paid + NEW.amount > inv.amount OR NEW.paid_on < inv.issued_on THEN
   RAISE EXCEPTION 'payment requires issued invoice, valid date and remaining balance' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER payments_validate BEFORE INSERT ON payments FOR EACH ROW EXECUTE FUNCTION check_payment();
CREATE FUNCTION protect_invoice() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF OLD.status <> 'draft' AND (NEW.amount,NEW.case_id,NEW.currency,NEW.issued_on,NEW.invoice_no) IS DISTINCT FROM
                             (OLD.amount,OLD.case_id,OLD.currency,OLD.issued_on,OLD.invoice_no) THEN
   RAISE EXCEPTION 'issued invoice identity and amount are immutable' USING ERRCODE='23514';
 END IF;
 IF NEW.status='void' AND EXISTS (SELECT 1 FROM payments WHERE invoice_id=OLD.invoice_id) THEN
   RAISE EXCEPTION 'cannot void paid invoice' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER invoices_protect BEFORE UPDATE ON invoices FOR EACH ROW EXECUTE FUNCTION protect_invoice();

CREATE FUNCTION custody_hash(e custody_events) RETURNS text LANGUAGE sql IMMUTABLE STRICT AS $$
 SELECT encode(digest(convert_to(jsonb_build_object(
   'entry_id',e.entry_id,'doc_id',e.doc_id,'version',e.version,'sequence_no',e.sequence_no,
   'action',e.action,'actor_id',e.actor_id,'ts',to_char(e.ts AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US'),
   'details',e.details,'prev_hash',e.prev_hash)::text,'UTF8'),'sha256'),'hex')
$$;
CREATE FUNCTION chain_custody() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE last_sequence bigint; last_hash text;
BEGIN
 -- One serialization lock per logical document, shared by all versions/actions.
 PERFORM 1 FROM documents WHERE doc_id=NEW.doc_id FOR UPDATE;
 SELECT sequence_no,entry_hash INTO last_sequence,last_hash FROM custody_events
   WHERE doc_id=NEW.doc_id ORDER BY sequence_no DESC LIMIT 1;
 NEW.sequence_no := coalesce(last_sequence,0)+1;
 NEW.prev_hash := coalesce(last_hash,repeat('0',64));
 NEW.ts := clock_timestamp();
 NEW.entry_hash := custody_hash(NEW);
 RETURN NEW;
END $$;
CREATE TRIGGER custody_chain BEFORE INSERT ON custody_events FOR EACH ROW EXECUTE FUNCTION chain_custody();
CREATE FUNCTION register_version() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE latest integer;
BEGIN
 PERFORM 1 FROM documents WHERE doc_id=NEW.doc_id FOR UPDATE;
 SELECT coalesce(max(version),0) INTO latest FROM document_versions WHERE doc_id=NEW.doc_id;
 IF NEW.version <> latest+1 THEN RAISE EXCEPTION 'versions must be contiguous starting at 1' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER versions_sequence BEFORE INSERT ON document_versions FOR EACH ROW EXECUTE FUNCTION register_version();
CREATE FUNCTION version_side_effects() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 INSERT INTO custody_events(doc_id,version,action,actor_id) VALUES (NEW.doc_id,NEW.version,'uploaded',NEW.uploaded_by);
 INSERT INTO job_outbox(doc_id,version,sha256,job_type) VALUES (NEW.doc_id,NEW.version,NEW.sha256,'ocr_analysis');
 RETURN NEW;
END $$;
CREATE TRIGGER versions_registered AFTER INSERT ON document_versions FOR EACH ROW EXECUTE FUNCTION version_side_effects();
CREATE FUNCTION verify_custody(target uuid) RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT count(*) > 0 AND bool_and(s.expected_sequence=e.sequence_no AND s.expected_previous=e.prev_hash AND e.entry_hash=custody_hash(e))
 FROM (SELECT c.*,row_number() OVER (ORDER BY sequence_no) expected_sequence,
 coalesce(lag(entry_hash) OVER (ORDER BY sequence_no),repeat('0',64)) expected_previous
 FROM custody_events c WHERE doc_id=target) s
 JOIN custody_events e USING(entry_id)
$$;
-- Restrict PUBLIC even though no untrusted application role is introduced in phase 1.
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
