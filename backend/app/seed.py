"""Deterministic, additive, fictitious-only seed. One PostgreSQL transaction."""
import hashlib
from datetime import date
from uuid import UUID, uuid5
from sqlalchemy import select, text
from .config import ROOT, required
from .db import engine, metadata

NAMESPACE = UUID("09021d65-6cf1-4dc8-a8cf-e09af7aa4b99")


def demo_id(label):
    return uuid5(NAMESPACE, label)


def seed():
    tables = metadata().tables
    added = 0
    with engine().begin() as connection:
        # Serialize simultaneous seeds; no truncation or mutation of existing rows.
        connection.execute(text("SELECT pg_advisory_xact_lock(2522026)"))

        def put(table_name, **values):
            nonlocal added
            table = tables[table_name]
            predicates = [column == values[column.name] for column in table.primary_key]
            if not connection.execute(select(table).where(*predicates)).first():
                connection.execute(table.insert().values(**values))
                added += 1

        def encrypted(value):
            return connection.scalar(text("SELECT pgp_sym_encrypt(:v,:k)"), {"v": value, "k": required("PII_KEY")})

        for role in ("admin", "advocate", "paralegal", "client", "auditor"):
            hashed = connection.scalar(text("SELECT crypt(:p,gen_salt('bf',12))"), {"p": required("DEMO_PASSWORD")})
            put("users", user_id=demo_id(role), email=f"{role}@lexledger.example.invalid",
                password_hash=hashed, display_name=f"Fictitious {role.title()}", role=role)
        put("advocates", advocate_id=demo_id("advocate-profile"), user_id=demo_id("advocate"),
            bar_council_no="SYNTHETIC-KAR-0001")
        put("courts", court_id=demo_id("court"), name="Fictitious Demo Civil Court",
            level="district", city="Bengaluru (synthetic)")
        for index in (1, 2):
            case = demo_id(f"case-{index}")
            put("cases", case_id=case, court_id=demo_id("court"), case_no=f"SYN-2026-{index:03}",
                case_type="civil", filed_on=date(2026, 1, 15))
            for role in ("admin", "advocate", "paralegal", "client", "auditor"):
                put("case_access", case_id=case, user_id=demo_id(role),
                    access_level="manage" if role in ("admin", "advocate") else "read",
                    granted_by=demo_id("admin"))
            put("case_advocate", case_id=case, advocate_id=demo_id("advocate-profile"),
                role="lead", valid_from=date(2026, 1, 15))
        for index, role in ((1, "petitioner"), (2, "respondent")):
            party = demo_id(f"party-{index}")
            put("parties", party_id=party, name_ciphertext=encrypted(f"Synthetic Party {index}"), party_type="person")
            for kind, value in (("email", f"party{index}@example.invalid"), ("phone", f"FICTITIOUS-PHONE-{index}")):
                put("party_contacts", contact_id=demo_id(f"contact-{index}-{kind}"), party_id=party,
                    kind=kind, label="primary", value_ciphertext=encrypted(value))
            put("case_party", case_id=demo_id("case-1"), party_id=party, role=role, valid_from=date(2026, 1, 15))
        put("statutes", statute_id=demo_id("statute"), act_name="Synthetic Demonstration Act (not law)", section="1")
        put("case_statute", case_id=demo_id("case-1"), statute_id=demo_id("statute"))
        put("hearings", hearing_id=demo_id("hearing"), case_id=demo_id("case-1"), hearing_date=date(2026, 2, 10),
            judge="Fictitious Judge", outcome="Adjourned (synthetic)", next_date=date(2026, 3, 3))
        put("tasks", task_id=demo_id("task"), case_id=demo_id("case-1"), assigned_to=demo_id("paralegal"),
            title="Review synthetic training order", due_date=date(2026, 3, 1))
        put("invoices", invoice_id=demo_id("invoice"), case_id=demo_id("case-1"), invoice_no="SYN-INV-001",
            amount=1000, issued_on=date(2026, 2, 1), due_on=date(2026, 3, 1))
        # Repeating the seed never regresses a status or overwrites a changed demo row.
        connection.execute(text("UPDATE invoices SET status='issued' WHERE invoice_id=:i AND status='draft'"), {"i": demo_id("invoice")})
        put("payments", payment_id=demo_id("payment"), invoice_id=demo_id("invoice"), amount=400,
            paid_on=date(2026, 2, 2), reference="SYN-PAYMENT-001")
        put("documents", doc_id=demo_id("document"), case_id=demo_id("case-1"), title="Synthetic training order",
            doc_type="order", privilege_level="confidential")
        data = (ROOT / "fixtures/demo-order.txt").read_bytes()
        sha = hashlib.sha256(data).hexdigest()
        put("document_versions", doc_id=demo_id("document"), version=1, sha256=sha,
            storage_key="fixtures/demo-order.txt", byte_size=len(data), mime_type="text/plain", uploaded_by=demo_id("advocate"))
        events = tables["custody_events"]
        source = connection.scalar(select(events.c.entry_id).where(events.c.doc_id == demo_id("document"), events.c.action == "uploaded"))
        put("pending_facts", fact_id=demo_id("fact"), case_id=demo_id("case-1"), doc_id=demo_id("document"),
            version=1, sha256=sha, fact_type="hearing", proposed_value={"next_date": "2026-03-03"},
            confidence=0.9, source_page=1, source_entry_id=source, model_version="synthetic-fixture-v1")
        if not connection.scalar(text("SELECT verify_custody(:d)"), {"d": demo_id("document")}):
            raise RuntimeError("Existing demo ledger failed verification; seed rolled back.")
    print(f"Seed complete: {added} rows added; existing rows preserved. Upload ledger and outbox created atomically.")


if __name__ == "__main__":
    seed()
