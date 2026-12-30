"""Integration tests require a migrated, seeded, dedicated local demo database."""
import hashlib
from uuid import uuid4
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError
from app.config import ROOT, required
from app.db import engine
from app.main import app
from app.seed import demo_id, seed


@pytest.fixture
def db():
    with engine().connect() as connection:
        transaction = connection.begin()
        try:
            yield connection
        finally:
            transaction.rollback()


def rejects(db, statement, params=None, code="23514"):
    with pytest.raises(DBAPIError) as caught:
        with db.begin_nested():
            db.execute(text(statement), params or {})
    assert caught.value.orig.pgcode == code


def test_seed_repeatability():
    with engine().connect() as db:
        before = {name: db.scalar(text(f'SELECT count(*) FROM {name}')) for name in
                  ("users", "cases", "document_versions", "custody_events", "job_outbox", "payments")}
    seed()
    with engine().connect() as db:
        after = {name: db.scalar(text(f'SELECT count(*) FROM {name}')) for name in before}
    assert before == after


def test_demo_relations_and_encryption(db):
    assert db.scalar(text("SELECT count(*) FROM users")) == 5
    assert db.scalar(text("SELECT count(*) FROM users u LEFT JOIN advocates a USING(user_id) WHERE a.advocate_id IS NULL")) == 4
    assert db.scalar(text("SELECT delay_days FROM hearings WHERE hearing_id=:id"), {"id": demo_id("hearing")}) == 21
    assert db.execute(text("SELECT payment_status,balance FROM invoice_balances WHERE invoice_id=:id"), {"id": demo_id("invoice")}).one() == ("partial", 600)
    assert db.scalar(text("SELECT pgp_sym_decrypt(name_ciphertext,:key) FROM parties WHERE party_id=:id"),
                     {"key": required("PII_KEY"), "id": demo_id("party-1")}) == "Synthetic Party 1"
    assert db.scalar(text("SELECT password_hash=crypt(:p,password_hash) FROM users WHERE user_id=:id"),
                     {"p": required("DEMO_PASSWORD"), "id": demo_id("advocate")})


def test_case_status_edges(db):
    p = {"id": demo_id("case-2")}
    rejects(db, "UPDATE cases SET status='stayed' WHERE case_id=:id", p)
    db.execute(text("UPDATE cases SET status='active' WHERE case_id=:id"), p)
    db.execute(text("UPDATE cases SET status='stayed' WHERE case_id=:id"), p)
    rejects(db, "UPDATE cases SET status='filed' WHERE case_id=:id", p)
    db.execute(text("UPDATE cases SET status='closed',closed_on='2026-04-01' WHERE case_id=:id"), p)
    rejects(db, "UPDATE cases SET status='active',closed_on=NULL WHERE case_id=:id", p)


def test_other_status_edges(db):
    task = {"id": demo_id("task")}
    db.execute(text("UPDATE tasks SET status='in_progress' WHERE task_id=:id"), task)
    db.execute(text("UPDATE tasks SET status='done' WHERE task_id=:id"), task)
    rejects(db, "UPDATE tasks SET status='todo' WHERE task_id=:id", task)
    job = {"id": demo_id("document")}
    for status in ("processing", "failed", "queued", "processing", "succeeded"):
        db.execute(text("UPDATE job_outbox SET status=:s WHERE doc_id=:id"), {**job, "s": status})
    rejects(db, "UPDATE job_outbox SET status='queued' WHERE doc_id=:id", job)
    fact = {"id": demo_id("fact"), "adv": demo_id("advocate-profile")}
    db.execute(text("UPDATE pending_facts SET status='approved',reviewed_by=:adv,reviewed_at=now() WHERE fact_id=:id"), fact)
    rejects(db, "UPDATE pending_facts SET status='rejected' WHERE fact_id=:id", fact)
    rejects(db, "UPDATE invoices SET status='draft' WHERE invoice_id=:id", {"id": demo_id("invoice")})
    rejects(db, "INSERT INTO cases(court_id,case_no,case_type,filed_on,status) VALUES (:court,'INVALID-INITIAL','civil','2026-01-01','active')", {"court": demo_id("court")})


@pytest.mark.parametrize("statement,params", [
    ("UPDATE cases SET status='unknown' WHERE case_id=:id", {"id": demo_id("case-1")}),
    ("UPDATE cases SET closed_on='2026-01-01' WHERE case_id=:id", {"id": demo_id("case-1")}),
    ("UPDATE hearings SET next_date='2026-01-01' WHERE hearing_id=:id", {"id": demo_id("hearing")}),
    ("UPDATE case_party SET valid_to='2025-01-01' WHERE party_id=:id", {"id": demo_id("party-1")}),
    ("UPDATE tasks SET status='done' WHERE task_id=:id", {"id": demo_id("task")}),
    ("UPDATE job_outbox SET status='succeeded' WHERE doc_id=:id", {"id": demo_id("document")}),
    ("UPDATE pending_facts SET status='approved' WHERE fact_id=:id", {"id": demo_id("fact")}),
    ("UPDATE pending_facts SET confidence=1.1 WHERE fact_id=:id", {"id": demo_id("fact")}),
    ("UPDATE invoices SET amount=100 WHERE invoice_id=:id", {"id": demo_id("invoice")}),
    ("UPDATE invoices SET status='void' WHERE invoice_id=:id", {"id": demo_id("invoice")}),
    ("INSERT INTO payments(invoice_id,amount,paid_on,reference) VALUES (:id,-1,'2026-02-05','INVALID-NEGATIVE')", {"id": demo_id("invoice")}),
    ("INSERT INTO payments(invoice_id,amount,paid_on,reference) VALUES (:id,601,'2026-02-05','INVALID-OVERPAY')", {"id": demo_id("invoice")}),
    ("INSERT INTO users(email,password_hash,display_name,role) VALUES ('bad@example.invalid','plaintext','Invalid','client')", {}),
])
def test_invalid_checks(db, statement, params):
    rejects(db, statement, params)


def test_foreign_keys_and_unique_keys(db):
    rejects(db, "INSERT INTO cases(court_id,case_no,case_type,filed_on) VALUES (:id,'INVALID','civil','2026-01-01')", {"id": uuid4()}, "23503")
    rejects(db, "INSERT INTO cases(court_id,case_no,case_type,filed_on) VALUES (:id,'SYN-2026-001','civil','2026-01-01')", {"id": demo_id("court")}, "23505")
    rejects(db, "INSERT INTO case_advocate(case_id,advocate_id,role,valid_from) VALUES (:case,:adv,'lead','2026-02-01')",
            {"case": demo_id("case-1"), "adv": demo_id("advocate-profile")}, "23P01")
    rejects(db, "UPDATE pending_facts SET sha256=repeat('0',64) WHERE fact_id=:id", {"id": demo_id("fact")}, "23503")


@pytest.mark.parametrize("table", ["document_versions", "custody_events", "payments"])
@pytest.mark.parametrize("action", ["UPDATE", "DELETE", "TRUNCATE"])
def test_append_only(db, table, action):
    statements = {"UPDATE": {"document_versions": "byte_size=byte_size+1", "custody_events": "action='verified'", "payments": "amount=amount+1"}}
    sql = f"UPDATE {table} SET {statements['UPDATE'][table]}" if action == "UPDATE" else f"{action} {table}"
    # TRUNCATE CASCADE gets past FK planning so the immutability trigger is tested.
    if action == "TRUNCATE":
        sql += " CASCADE"
    elif action == "DELETE":
        sql = f"DELETE FROM {table}"
    rejects(db, sql)


def test_version_registration_and_chain(db):
    doc = demo_id("document")
    source = db.execute(text("SELECT * FROM document_versions WHERE doc_id=:d AND version=1"), {"d": doc}).mappings().one()
    assert hashlib.sha256((ROOT / source["storage_key"]).read_bytes()).hexdigest() == source["sha256"]
    rejects(db, "INSERT INTO document_versions(doc_id,version,sha256,storage_key,byte_size,mime_type,uploaded_by) VALUES (:d,3,repeat('a',64),'invalid-gap',1,'text/plain',:u)", {"d": doc, "u": demo_id("advocate")})
    rejects(db, "INSERT INTO document_versions(doc_id,version,sha256,storage_key,byte_size,mime_type,uploaded_by) VALUES (:d,2,'invalid','invalid-hash',1,'text/plain',:u)", {"d": doc, "u": demo_id("advocate")})
    db.execute(text("INSERT INTO document_versions(doc_id,version,sha256,storage_key,byte_size,mime_type,uploaded_by) VALUES (:d,2,repeat('a',64),'test-version-2',1,'text/plain',:u)"), {"d": doc, "u": demo_id("advocate")})
    db.execute(text("INSERT INTO custody_events(doc_id,version,action,actor_id,details) VALUES (:d,2,'viewed',:u,'{\"purpose\":\"test\"}')"), {"d": doc, "u": demo_id("auditor")})
    assert db.scalar(text("SELECT verify_custody(:d)"), {"d": doc})
    assert db.scalar(text("SELECT count(*) FROM job_outbox WHERE doc_id=:d"), {"d": doc}) == 2
    assert db.scalar(text("SELECT count(*) FROM custody_events WHERE doc_id=:d"), {"d": doc}) == 3
    # The same data with a changed action hashes differently, without disabling guards.
    assert db.scalar(text("SELECT custody_hash(jsonb_populate_record(NULL::custody_events,to_jsonb(c)||'{\"action\":\"downloaded\"}'::jsonb)) <> entry_hash FROM custody_events c WHERE doc_id=:d LIMIT 1"), {"d": doc})


def test_atomic_filing_rollback(db):
    case, doc = uuid4(), uuid4()
    savepoint = db.begin_nested()
    db.execute(text("INSERT INTO cases(case_id,court_id,case_no,case_type,filed_on) VALUES (:c,:court,'ROLLBACK-TEST','civil','2026-01-01')"), {"c": case, "court": demo_id("court")})
    db.execute(text("INSERT INTO documents(doc_id,case_id,title,doc_type,privilege_level) VALUES (:d,:c,'Test','order','standard')"), {"d": doc, "c": case})
    db.execute(text("INSERT INTO document_versions(doc_id,version,sha256,storage_key,byte_size,mime_type,uploaded_by) VALUES (:d,1,repeat('b',64),:key,1,'text/plain',:u)"), {"d": doc, "key": f"test-{doc}", "u": demo_id("advocate")})
    assert db.scalar(text("SELECT count(*) FROM custody_events WHERE doc_id=:d"), {"d": doc}) == 1
    savepoint.rollback()
    for table, column, value in (("cases", "case_id", case), ("documents", "doc_id", doc), ("document_versions", "doc_id", doc), ("custody_events", "doc_id", doc), ("job_outbox", "doc_id", doc)):
        assert db.scalar(text(f"SELECT count(*) FROM {table} WHERE {column}=:id"), {"id": value}) == 0


def test_health_endpoints():
    with TestClient(app) as client:
        assert client.get("/health/live").status_code == 200
        response = client.get("/health/ready")
        assert response.status_code == 200
        assert all(check["ok"] for check in response.json().values())
