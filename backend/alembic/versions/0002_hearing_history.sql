-- Leave all existing hearing values, documents, events and generic facts intact.
ALTER TABLE hearings ADD CONSTRAINT hearings_identity_case UNIQUE (hearing_id,case_id);
ALTER TABLE pending_facts
 ADD COLUMN target_hearing_id uuid,
 ADD COLUMN proposed_hearing_date date,
 ADD COLUMN hearing_effective_at timestamptz,
 ADD COLUMN hearing_base_revision_id uuid,
 ADD COLUMN review_reason text,
 ADD CONSTRAINT fact_hearing_case FOREIGN KEY (target_hearing_id,case_id)
   REFERENCES hearings(hearing_id,case_id),
 ADD CONSTRAINT fact_hearing_shape CHECK (
   (target_hearing_id IS NULL AND proposed_hearing_date IS NULL AND hearing_effective_at IS NULL
     AND hearing_base_revision_id IS NULL)
   OR (target_hearing_id IS NOT NULL AND fact_type='hearing'
     AND proposed_hearing_date IS NOT NULL AND isfinite(proposed_hearing_date) AND hearing_effective_at IS NOT NULL
     AND isfinite(hearing_effective_at) AND hearing_base_revision_id IS NOT NULL
     AND proposed_value->>'hearing_date' IS NOT DISTINCT FROM to_char(proposed_hearing_date,'YYYY-MM-DD')
     AND ((status='pending' AND review_reason IS NULL)
       OR (status<>'pending' AND length(trim(review_reason))>0 AND review_reason IS NOT NULL)))
 );
CREATE INDEX pending_facts_hearing ON pending_facts(target_hearing_id) WHERE target_hearing_id IS NOT NULL;

CREATE TABLE hearing_date_revisions (
 revision_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 hearing_id uuid NOT NULL REFERENCES hearings(hearing_id),
 hearing_date date NOT NULL,
 effective_at timestamptz NOT NULL,
 recorded_at timestamptz NOT NULL,
 origin text NOT NULL CHECK (origin IN ('baseline','approved')),
 supersedes_revision_id uuid,
 pending_fact_id uuid UNIQUE REFERENCES pending_facts(fact_id),
 doc_id uuid,
 version integer,
 sha256 text,
 source_page integer CHECK (source_page>0),
 source_entry_id uuid,
 reviewed_by uuid REFERENCES advocates(advocate_id),
 reviewed_at timestamptz,
 review_reason text NOT NULL CHECK (length(trim(review_reason))>0),
 UNIQUE (revision_id,hearing_id),
 UNIQUE (hearing_id,recorded_at),
 FOREIGN KEY (supersedes_revision_id,hearing_id) REFERENCES hearing_date_revisions(revision_id,hearing_id),
 FOREIGN KEY (doc_id,version,sha256) REFERENCES document_versions(doc_id,version,sha256),
 FOREIGN KEY (source_entry_id,doc_id,version) REFERENCES custody_events(entry_id,doc_id,version),
 CHECK (isfinite(recorded_at) AND isfinite(hearing_date)),
 CHECK (
  (origin='baseline' AND supersedes_revision_id IS NULL AND effective_at='-infinity'::timestamptz
   AND pending_fact_id IS NULL AND doc_id IS NULL AND version IS NULL AND sha256 IS NULL
   AND source_page IS NULL AND source_entry_id IS NULL AND reviewed_by IS NULL AND reviewed_at IS NULL)
  OR (origin='approved' AND supersedes_revision_id IS NOT NULL AND isfinite(effective_at)
   AND pending_fact_id IS NOT NULL AND doc_id IS NOT NULL AND version IS NOT NULL AND sha256 IS NOT NULL
   AND source_page IS NOT NULL AND source_entry_id IS NOT NULL AND reviewed_by IS NOT NULL
   AND reviewed_at IS NOT NULL AND isfinite(reviewed_at)
   AND effective_at<=reviewed_at AND reviewed_at<=recorded_at))
);
CREATE UNIQUE INDEX hearing_one_baseline ON hearing_date_revisions(hearing_id) WHERE origin='baseline';
CREATE UNIQUE INDEX hearing_one_successor ON hearing_date_revisions(supersedes_revision_id)
 WHERE supersedes_revision_id IS NOT NULL;
CREATE INDEX hearing_revision_as_of ON hearing_date_revisions(hearing_id,effective_at DESC,recorded_at DESC);
ALTER TABLE pending_facts ADD CONSTRAINT fact_hearing_base
 FOREIGN KEY (hearing_base_revision_id,target_hearing_id) REFERENCES hearing_date_revisions(revision_id,hearing_id);

CREATE FUNCTION prepare_hearing_revision() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE h hearings; previous hearing_date_revisions; f pending_facts;
BEGIN
 SELECT * INTO h FROM hearings WHERE hearing_id=NEW.hearing_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown hearing' USING ERRCODE='23503'; END IF;
 SELECT * INTO previous FROM hearing_date_revisions WHERE hearing_id=NEW.hearing_id ORDER BY recorded_at DESC LIMIT 1;
 NEW.recorded_at := greatest(clock_timestamp(),previous.recorded_at+interval '1 microsecond');
 IF NEW.origin='baseline' THEN
  IF previous.revision_id IS NOT NULL OR NEW.hearing_date IS DISTINCT FROM h.hearing_date THEN
   RAISE EXCEPTION 'baseline must match the hearing and be first' USING ERRCODE='23514';
  END IF;
 ELSE
  SELECT * INTO f FROM pending_facts WHERE fact_id=NEW.pending_fact_id;
  IF NOT FOUND OR f.status<>'approved' OR f.target_hearing_id IS DISTINCT FROM NEW.hearing_id
   OR f.case_id IS DISTINCT FROM h.case_id OR f.hearing_base_revision_id IS DISTINCT FROM previous.revision_id
   OR (NEW.hearing_date,NEW.effective_at,NEW.doc_id,NEW.version,NEW.sha256,NEW.source_page,
       NEW.source_entry_id,NEW.reviewed_by,NEW.reviewed_at,NEW.review_reason)
      IS DISTINCT FROM
      (f.proposed_hearing_date,f.hearing_effective_at,f.doc_id,f.version,f.sha256,f.source_page,
       f.source_entry_id,f.reviewed_by,f.reviewed_at,f.review_reason)
   OR NEW.effective_at<previous.effective_at THEN
   RAISE EXCEPTION 'revision needs matching approved evidence and current base, with nondecreasing effective time' USING ERRCODE='23514';
  END IF;
  NEW.supersedes_revision_id := previous.revision_id;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER hearing_revision_prepare BEFORE INSERT ON hearing_date_revisions
 FOR EACH ROW EXECUTE FUNCTION prepare_hearing_revision();
CREATE TRIGGER hearing_revision_immutable BEFORE UPDATE OR DELETE ON hearing_date_revisions
 FOR EACH ROW EXECUTE FUNCTION reject_mutation();
CREATE TRIGGER hearing_revision_no_truncate BEFORE TRUNCATE ON hearing_date_revisions
 FOR EACH STATEMENT EXECUTE FUNCTION reject_mutation();

-- Backfill without claiming a source/reviewer or knowledge before this migration.
INSERT INTO hearing_date_revisions(hearing_id,hearing_date,effective_at,origin,review_reason)
 SELECT hearing_id,hearing_date,'-infinity','baseline','Imported existing hearing; original evidence not recorded'
 FROM hearings;

CREATE FUNCTION hearing_date_as_of(target uuid, effective_time timestamptz, known_time timestamptz)
 RETURNS SETOF hearing_date_revisions LANGUAGE sql STABLE AS $$
 SELECT r.* FROM hearing_date_revisions r
 WHERE r.hearing_id=target AND r.effective_at<=effective_time AND r.recorded_at<=known_time
 ORDER BY r.effective_at DESC,r.recorded_at DESC LIMIT 1
$$;
CREATE VIEW official_hearing_dates AS
 SELECT r.* FROM hearings h
 CROSS JOIN LATERAL hearing_date_as_of(h.hearing_id,statement_timestamp(),statement_timestamp()) r;

CREATE FUNCTION hearing_initial_revision() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 INSERT INTO hearing_date_revisions(hearing_id,hearing_date,effective_at,origin,review_reason)
 VALUES (NEW.hearing_id,NEW.hearing_date,'-infinity','baseline','Initial hearing value; no approved correction yet');
 RETURN NEW;
END $$;
CREATE TRIGGER hearing_initial_revision AFTER INSERT ON hearings
 FOR EACH ROW EXECUTE FUNCTION hearing_initial_revision();

CREATE FUNCTION guard_official_hearing() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE official date;
BEGIN
 IF (NEW.hearing_id,NEW.case_id) IS DISTINCT FROM (OLD.hearing_id,OLD.case_id) THEN
  RAISE EXCEPTION 'hearing identity and case are stable' USING ERRCODE='23514';
 END IF;
 IF NEW.hearing_date IS DISTINCT FROM OLD.hearing_date THEN
  SELECT hearing_date INTO official FROM hearing_date_revisions
   WHERE hearing_id=OLD.hearing_id ORDER BY recorded_at DESC LIMIT 1;
  IF NEW.hearing_date IS DISTINCT FROM official THEN
   RAISE EXCEPTION 'hearing date changes require an approved evidence revision' USING ERRCODE='23514';
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER hearing_date_guard BEFORE UPDATE ON hearings FOR EACH ROW EXECUTE FUNCTION guard_official_hearing();

CREATE FUNCTION guard_hearing_fact() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF TG_OP='DELETE' THEN
  IF OLD.target_hearing_id IS NOT NULL THEN
   RAISE EXCEPTION 'hearing correction proposals are retained' USING ERRCODE='23514';
  END IF;
  RETURN OLD;
 END IF;
 IF TG_OP='UPDATE' THEN
  IF OLD.target_hearing_id IS NOT NULL THEN
   IF OLD.status<>'pending' OR
     (to_jsonb(NEW)-ARRAY['status','reviewed_by','reviewed_at','review_reason']) IS DISTINCT FROM
     (to_jsonb(OLD)-ARRAY['status','reviewed_by','reviewed_at','review_reason']) THEN
    RAISE EXCEPTION 'correction evidence/proposal and completed review are immutable' USING ERRCODE='23514';
   END IF;
  ELSIF NEW.target_hearing_id IS NOT NULL THEN
   RAISE EXCEPTION 'create a new correction proposal rather than retargeting an old fact' USING ERRCODE='23514';
  END IF;
 END IF;
 IF NEW.target_hearing_id IS NOT NULL THEN
  IF TG_OP='INSERT' THEN
   PERFORM 1 FROM hearings WHERE hearing_id=NEW.target_hearing_id FOR UPDATE;
   SELECT revision_id INTO NEW.hearing_base_revision_id FROM hearing_date_revisions
    WHERE hearing_id=NEW.target_hearing_id ORDER BY recorded_at DESC LIMIT 1;
   NEW.recorded_at := clock_timestamp();
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
   NEW.reviewed_at := clock_timestamp();
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER facts_hearing_guard BEFORE INSERT OR UPDATE OR DELETE ON pending_facts
 FOR EACH ROW EXECUTE FUNCTION guard_hearing_fact();

CREATE FUNCTION record_hearing_approval() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.target_hearing_id IS NOT NULL AND OLD.status='pending' AND NEW.status='approved' THEN
  INSERT INTO hearing_date_revisions(hearing_id,hearing_date,effective_at,origin,pending_fact_id,
    doc_id,version,sha256,source_page,source_entry_id,reviewed_by,reviewed_at,review_reason)
  VALUES (NEW.target_hearing_id,NEW.proposed_hearing_date,NEW.hearing_effective_at,'approved',NEW.fact_id,
    NEW.doc_id,NEW.version,NEW.sha256,NEW.source_page,NEW.source_entry_id,NEW.reviewed_by,NEW.reviewed_at,NEW.review_reason);
  UPDATE hearings SET hearing_date=NEW.proposed_hearing_date WHERE hearing_id=NEW.target_hearing_id;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER facts_hearing_approved AFTER UPDATE ON pending_facts FOR EACH ROW EXECUTE FUNCTION record_hearing_approval();

REVOKE ALL ON hearing_date_revisions,official_hearing_dates FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION prepare_hearing_revision(),hearing_date_as_of(uuid,timestamptz,timestamptz),
 hearing_initial_revision(),guard_official_hearing(),guard_hearing_fact(),record_hearing_approval() FROM PUBLIC;
