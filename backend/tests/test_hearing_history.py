"""Real PostgreSQL acceptance/constraint checks; all scenario writes roll back."""
from datetime import date, timedelta
import hashlib
from uuid import uuid4

import pytest
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError
from app.db import engine
from app.seed import demo_id


@pytest.fixture
def db():
    with engine().connect() as connection:
        transaction = connection.begin()
        try:
            yield connection
        finally:
            transaction.rollback()


def reject(db, statement, params, code="23514"):
    with pytest.raises(DBAPIError) as error:
        with db.begin_nested():
            db.execute(text(statement), params)
    assert error.value.orig.pgcode == code


@pytest.fixture
def scenario(db):
    hearing, doc = uuid4(), uuid4()
    db.execute(text("""INSERT INTO hearings(hearing_id,case_id,hearing_date,judge,next_date)
        VALUES (:h,:c,'2026-03-12','Fictitious Correction Judge','2026-04-01')"""),
        {"h": hearing, "c": demo_id("case-1")})
    db.execute(text("""INSERT INTO documents(doc_id,case_id,title,doc_type,privilege_level)
        VALUES (:d,:c,'Fictitious correction orders','order','standard')"""),
        {"d": doc, "c": demo_id("case-1")})
    sources = {}
    for version, day in ((1, 12), (2, 19)):
        content = f"FICTITIOUS Order v{version}: hearing {day} March 2026.\n".encode()
        sha = hashlib.sha256(content).hexdigest()
        db.execute(text("""INSERT INTO document_versions
            (doc_id,version,sha256,storage_key,byte_size,mime_type,uploaded_by)
            VALUES (:d,:v,:sha,:key,:size,'text/plain',:u)"""),
            {"d": doc, "v": version, "sha": sha, "key": f"test/{doc}/v{version}",
             "size": len(content), "u": demo_id("advocate")})
        event = db.scalar(text("SELECT entry_id FROM custody_events WHERE doc_id=:d AND version=:v"), {"d": doc, "v": version})
        sources[version] = {"sha": sha, "event": event}
    return {"hearing": hearing, "doc": doc, "sources": sources}


def propose(db, scenario, version=1, effective="2026-02-01T00:00:00Z"):
    fact = uuid4()
    day = 12 if version == 1 else 19
    source = scenario["sources"][version]
    db.execute(text("""INSERT INTO pending_facts
        (fact_id,case_id,doc_id,version,sha256,fact_type,proposed_value,confidence,source_page,
         source_entry_id,model_version,target_hearing_id,proposed_hearing_date,hearing_effective_at)
        VALUES (:f,:c,:d,:v,:sha,'hearing',jsonb_build_object('hearing_date',CAST(:day AS text)),
         0.95,:page,:event,'synthetic-correction-v1',:h,:day,:effective)"""),
        {"f": fact, "c": demo_id("case-1"), "d": scenario["doc"], "v": version,
         "sha": source["sha"], "page": version, "event": source["event"],
         "h": scenario["hearing"], "day": date(2026, 3, day), "effective": effective})
    return fact


def approve(db, fact):
    db.execute(text("""UPDATE pending_facts SET status='approved',reviewed_by=:adv,
        review_reason='Checked the exact order version and page; corrected hearing date.'
        WHERE fact_id=:f"""), {"f": fact, "adv": demo_id("advocate-profile")})
    return db.execute(text("SELECT * FROM hearing_date_revisions WHERE pending_fact_id=:f"), {"f": fact}).mappings().one()


def as_of(db, hearing, effective, known):
    return db.execute(text("SELECT * FROM hearing_date_as_of(:h,:effective,:known)"),
                      {"h": hearing, "effective": effective, "known": known}).mappings().one_or_none()


def test_order_v1_v2_pending_approval_and_two_time_as_of(db, scenario):
    h = scenario["hearing"]
    first = approve(db, propose(db, scenario))
    pending = propose(db, scenario, 2, "2026-02-10T00:00:00Z")
    while_pending = db.scalar(text("SELECT clock_timestamp()"))
    assert db.scalar(text("SELECT hearing_date FROM hearings WHERE hearing_id=:h"), {"h": h}) == date(2026, 3, 12)
    assert db.scalar(text("SELECT version FROM official_hearing_dates WHERE hearing_id=:h"), {"h": h}) == 1
    assert db.scalar(text("SELECT count(*) FROM hearing_date_revisions WHERE hearing_id=:h"), {"h": h}) == 2

    second = approve(db, pending)
    assert second["supersedes_revision_id"] == first["revision_id"]
    assert db.scalar(text("SELECT hearing_date FROM hearings WHERE hearing_id=:h"), {"h": h}) == date(2026, 3, 19)
    assert db.scalar(text("SELECT delay_days FROM hearings WHERE hearing_id=:h"), {"h": h}) == 13
    assert db.scalar(text("SELECT hearing_date FROM official_hearing_dates WHERE hearing_id=:h"), {"h": h}) == date(2026, 3, 19)

    effective = "2026-02-15T00:00:00Z"
    before = as_of(db, h, effective, while_pending)
    after = as_of(db, h, effective, second["recorded_at"])
    earlier_effective = as_of(db, h, "2026-02-05T00:00:00Z", second["recorded_at"])
    boundary = as_of(db, h, effective, second["recorded_at"] - timedelta(microseconds=1))
    assert before["hearing_date"] == earlier_effective["hearing_date"] == boundary["hearing_date"] == date(2026, 3, 12)
    assert after["hearing_date"] == date(2026, 3, 19)
    for row, version in ((before, 1), (after, 2)):
        assert (row["doc_id"], row["version"], row["sha256"], row["source_page"], row["source_entry_id"]) == (
            scenario["doc"], version, scenario["sources"][version]["sha"], version, scenario["sources"][version]["event"])
        assert row["reviewed_by"] == demo_id("advocate-profile")
        assert row["reviewed_at"] <= row["recorded_at"]
        assert row["review_reason"]
    assert db.scalar(text("SELECT verify_custody(:d)"), {"d": scenario["doc"]})
    # Baseline truth is not evidence-backed and is never represented as an approved revision.
    baseline = as_of(db, h, "2026-01-01T00:00:00Z", second["recorded_at"])
    assert baseline["origin"] == "baseline" and baseline["source_entry_id"] is None
    assert as_of(db, h, effective, "2000-01-01T00:00:00Z") is None
    print("Acceptance verified: pending=v1/12 March; approved=v2/19 March; both as-of sources retained.")


def test_rejection_and_stale_approval_leave_official_date_unchanged(db, scenario):
    first = propose(db, scenario)
    stale = propose(db, scenario, 2, "2026-02-10T00:00:00Z")
    approve(db, first)
    reject(db, "UPDATE pending_facts SET status='approved',reviewed_by=:a,review_reason='Stale base' WHERE fact_id=:f",
           {"a": demo_id("advocate-profile"), "f": stale})
    assert db.scalar(text("SELECT status FROM pending_facts WHERE fact_id=:f"), {"f": stale}) == "pending"
    db.execute(text("UPDATE pending_facts SET status='rejected',reviewed_by=:a,review_reason='Superseded proposal; re-extract from current date' WHERE fact_id=:f"),
               {"a": demo_id("advocate-profile"), "f": stale})
    assert db.scalar(text("SELECT hearing_date FROM hearings WHERE hearing_id=:h"), {"h": scenario["hearing"]}) == date(2026, 3, 12)
    assert db.scalar(text("SELECT count(*) FROM hearing_date_revisions WHERE pending_fact_id=:f"), {"f": stale}) == 0


def test_same_effective_time_preserves_previous_known_truth(db, scenario):
    first = approve(db, propose(db, scenario))
    fact = propose(db, scenario, 2)  # A correction to the same effective interval.
    # The review timestamp is assigned by the database, not backdated by its caller.
    db.execute(text("UPDATE pending_facts SET status='approved',reviewed_by=:a,reviewed_at='2000-01-01',review_reason='Correct same effective period' WHERE fact_id=:f"),
               {"a": demo_id("advocate-profile"), "f": fact})
    second = db.execute(text("SELECT * FROM hearing_date_revisions WHERE pending_fact_id=:f"), {"f": fact}).mappings().one()
    assert second["effective_at"] == first["effective_at"]
    assert second["reviewed_at"] > first["recorded_at"]
    assert as_of(db, scenario["hearing"], "2026-02-15T00:00:00Z", first["recorded_at"])["version"] == 1
    assert as_of(db, scenario["hearing"], "2026-02-15T00:00:00Z", second["recorded_at"])["version"] == 2


def test_pending_evidence_cannot_be_inserted_as_approved_revision(db, scenario):
    fact = propose(db, scenario)
    reject(db, """INSERT INTO hearing_date_revisions
        (hearing_id,hearing_date,effective_at,origin,pending_fact_id,doc_id,version,sha256,
         source_page,source_entry_id,reviewed_by,reviewed_at,review_reason)
        SELECT target_hearing_id,proposed_hearing_date,hearing_effective_at,'approved',fact_id,
         doc_id,version,sha256,source_page,source_entry_id,:a,clock_timestamp(),'Bypass attempt'
        FROM pending_facts WHERE fact_id=:f""", {"a": demo_id("advocate-profile"), "f": fact})


@pytest.mark.parametrize("change,params,code", [
    ("sha256=repeat('0',64)", {}, "23503"),
    ("source_entry_id=:event", {"event_version": 2}, "23503"),
    ("case_id=:case", {"case": demo_id("case-2")}, "23503"),
    ("source_page=0", {}, "23514"),
    ("proposed_hearing_date='2026-03-20'", {}, "23514"),
    ("review_reason=' '", {}, "23514"),
])
def test_correction_identity_and_shape_constraints(db, scenario, change, params, code):
    # Mutate insert inputs through a rollback-only generic fact, then target it in INSERT.
    # Existing typed facts are immutable, so build deliberately invalid copies instead.
    fact = propose(db, scenario)
    if "event_version" in params:
        params = {"event": scenario["sources"][params["event_version"]]["event"]}
    columns = db.execute(text("SELECT column_name FROM information_schema.columns WHERE table_name='pending_facts' AND table_schema='public' ORDER BY ordinal_position")).scalars().all()
    replacements = {"fact_id": "gen_random_uuid()"}
    column, expression = change.split("=", 1)
    replacements[column] = expression
    values = ",".join(replacements.get(name, name) for name in columns)
    reject(db, f"INSERT INTO pending_facts({','.join(columns)}) SELECT {values} FROM pending_facts WHERE fact_id=:f",
           {"f": fact, **params}, code)


def test_review_guards_and_history_immutability(db, scenario):
    fact = propose(db, scenario)
    reject(db, "UPDATE hearings SET hearing_date='2026-03-19' WHERE hearing_id=:h", {"h": scenario["hearing"]})
    reject(db, "UPDATE hearings SET case_id=:c WHERE hearing_id=:h", {"h": scenario["hearing"], "c": demo_id("case-2")})
    reject(db, "UPDATE pending_facts SET status='approved',reviewed_by=:a,review_reason=' ' WHERE fact_id=:f", {"f": fact, "a": demo_id("advocate-profile")})
    reject(db, "UPDATE pending_facts SET status='approved',reviewed_by=:a,review_reason='Wrong reviewer' WHERE fact_id=:f", {"f": fact, "a": demo_id("client")}, "23503")
    reject(db, "UPDATE pending_facts SET status='approved',review_reason='No reviewer' WHERE fact_id=:f", {"f": fact})
    reject(db, "UPDATE pending_facts SET source_page=99 WHERE fact_id=:f", {"f": fact})
    row = approve(db, fact)
    reject(db, "UPDATE pending_facts SET review_reason='Changed after review' WHERE fact_id=:f", {"f": fact})
    reject(db, "DELETE FROM pending_facts WHERE fact_id=:f", {"f": fact})
    reject(db, "UPDATE hearing_date_revisions SET hearing_date='2026-03-25' WHERE revision_id=:r", {"r": row["revision_id"]})
    reject(db, "DELETE FROM hearing_date_revisions WHERE revision_id=:r", {"r": row["revision_id"]})
    reject(db, "TRUNCATE hearing_date_revisions CASCADE", {})


def test_invalid_effective_times_and_conflicting_next_date_rollback(db, scenario):
    approve(db, propose(db, scenario, effective="2026-02-10T00:00:00Z"))
    for effective in ("2026-02-09T00:00:00Z", "2099-01-01T00:00:00Z"):
        fact = propose(db, scenario, 2, effective)
        reject(db, "UPDATE pending_facts SET status='approved',reviewed_by=:a,review_reason='Invalid effective time' WHERE fact_id=:f",
               {"a": demo_id("advocate-profile"), "f": fact})
        assert db.scalar(text("SELECT status FROM pending_facts WHERE fact_id=:f"), {"f": fact}) == "pending"
    fact = propose(db, scenario, 2, "2026-02-10T00:00:00Z")
    # Existing hearing date/next date invariant must also roll back approval/history.
    db.execute(text("UPDATE hearings SET next_date='2026-03-15' WHERE hearing_id=:h"), {"h": scenario["hearing"]})
    reject(db, "UPDATE pending_facts SET status='approved',reviewed_by=:a,review_reason='Conflicting next date' WHERE fact_id=:f",
           {"a": demo_id("advocate-profile"), "f": fact})
    assert db.scalar(text("SELECT status FROM pending_facts WHERE fact_id=:f"), {"f": fact}) == "pending"
    assert db.scalar(text("SELECT count(*) FROM hearing_date_revisions WHERE pending_fact_id=:f"), {"f": fact}) == 0
