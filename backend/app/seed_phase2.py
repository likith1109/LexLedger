"""Add separate membership demonstrations without modifying the original fixtures."""
from datetime import date
import hashlib
from sqlalchemy import select, text
from .db import engine, metadata
from .config import required
from .seed import demo_id, seed


def seed_phase2():
    seed()
    tables = metadata().tables
    count = 0
    with engine().begin() as c:
        c.execute(text('SELECT pg_advisory_xact_lock(2522026)'))

        def put(name, **values):
            nonlocal count
            table = tables[name]
            if not c.execute(select(table).where(*(col == values[col.name] for col in table.primary_key))).first():
                c.execute(table.insert().values(**values))
                count += 1

        for letter in ('a', 'b'):
            id = demo_id('phase2-case-' + letter)
            put('cases', case_id=id, court_id=demo_id('court'), case_no='PH2-2026-' + letter.upper(),
                case_type='civil', filed_on=date(2026, 11, 1))
            membership = [('admin','manage'), ('auditor','read')]
            membership += [('advocate','manage'), ('paralegal','write')] if letter == 'a' else [('client','read')]
            for role, level in membership:
                put('case_access', case_id=id, user_id=demo_id(role), access_level=level, granted_by=demo_id('admin'))
            if letter == 'a':
                put('case_advocate', case_id=id, advocate_id=demo_id('advocate-profile'), role='lead', valid_from=date(2026, 11, 1))
            party = demo_id('phase2-party-' + letter)
            ciphertext = c.scalar(text('SELECT pgp_sym_encrypt(:v,:k)'), {'v': 'Fictitious Phase 2 Party ' + letter.upper(), 'k': required('PII_KEY')})
            put('parties', party_id=party, name_ciphertext=ciphertext, party_type='person')
            put('case_party', case_id=id, party_id=party, role='petitioner', valid_from=date(2026, 11, 1))
            contact = c.scalar(text('SELECT pgp_sym_encrypt(:v,:k)'), {'v': f'fictional-{letter}@example.invalid', 'k': required('PII_KEY')})
            put('party_contacts', contact_id=demo_id('phase2-contact-' + letter), party_id=party, kind='email', label='primary', value_ciphertext=contact)
            put('hearings', hearing_id=demo_id('phase2-hearing-' + letter), case_id=id, hearing_date=date(2027, 3, 12),
                judge='Fictitious Phase 2 Judge', next_date=date(2027, 4, 1))
            put('tasks', task_id=demo_id('phase2-task-' + letter), case_id=id, title='Review fictitious case ' + letter.upper(),
                due_date=date(2026, 11, 20), assigned_to=demo_id('paralegal' if letter == 'a' else 'client'))
            for privilege in ('standard', 'confidential', 'privileged'):
                doc = demo_id(f'phase2-doc-{letter}-{privilege}')
                put('documents', doc_id=doc, case_id=id, title=f'Fictitious {privilege} order {letter.upper()}', doc_type='order', privilege_level=privilege)
                # Reuse the real fictitious fixture bytes; distinct logical versions/storage references.
                from .config import ROOT
                data = (ROOT / 'fixtures/demo-order.txt').read_bytes()
                put('document_versions', doc_id=doc, version=1, sha256=hashlib.sha256(data).hexdigest(),
                    storage_key=f'demo/phase2/{letter}/{privilege}/demo-order.txt', byte_size=len(data),
                    mime_type='text/plain', uploaded_by=demo_id('admin'))
    print(f'Phase 2 seed: {count} additive rows. Original fixtures preserved. A: advocate/paralegal; B: client; admin/auditor: both.')


if __name__ == '__main__':
    seed_phase2()
