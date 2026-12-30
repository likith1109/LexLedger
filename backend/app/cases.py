"""Case workflows use only the restricted runtime connection and RLS."""
from datetime import date
from decimal import Decimal
from typing import Literal
from uuid import UUID, uuid4
from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import ConfigDict, Field
from sqlalchemy import text
from .auth import Input, transaction

router = APIRouter(prefix="/api", tags=["Cases"])
Role = Literal['admin', 'advocate', 'paralegal', 'client', 'auditor']


def rows(c, sql, **params):
    return [dict(row) for row in c.execute(text(sql), params).mappings()]


def case(c, id, permission='read'):
    result = rows(c, "SELECT *,auth.case_write(case_id) AS can_write,auth.case_manage(case_id) AS can_manage FROM cases WHERE case_id=:id", id=id)
    if not result:
        raise HTTPException(404, "Case not found or access denied")
    if permission != 'read' and not result[0]['can_' + permission]:
        raise HTTPException(403, "Your role or membership does not allow this change")
    return result[0]


def update(c, table, key, id, body, case_id=None):
    values = body.model_dump(exclude_unset=True)
    if not values:
        raise HTTPException(422, "Provide a change")
    # Identifiers come exclusively from static table arguments and typed model field names.
    sql = f"UPDATE {table} SET " + ','.join(f'{name}=:{name}' for name in values) + f' WHERE {key}=:row_id'
    if case_id is not None:
        sql += ' AND case_id=:case_id'
    result = c.execute(text(sql), {**values, 'row_id': id, 'case_id': case_id})
    if result.rowcount != 1:
        raise HTTPException(404, "Record not found or access denied")
    return {"ok": True}


class Provision(Input):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=False)
    email: str = Field(min_length=3, max_length=254)
    display_name: str = Field(min_length=1, max_length=120)
    role: Role
    password: str = Field(min_length=12, max_length=72)
    bar_council_no: str | None = None


class CaseCreate(Input):
    court_id: UUID
    case_no: str = Field(min_length=1, max_length=100)
    case_type: str = Field(min_length=1, max_length=100)
    filed_on: date


class CaseUpdate(Input):
    court_id: UUID | None = None
    case_no: str | None = Field(default=None, min_length=1, max_length=100)
    case_type: str | None = Field(default=None, min_length=1, max_length=100)
    filed_on: date | None = None
    status: Literal['filed', 'active', 'stayed', 'closed'] | None = None
    closed_on: date | None = None


class Contact(Input):
    kind: Literal['email', 'phone', 'address']
    label: str = Field(default='primary', min_length=1, max_length=50)
    value: str = Field(min_length=1, max_length=1000)


class PartyCreate(Input):
    name: str = Field(min_length=1, max_length=200)
    party_type: Literal['person', 'organization'] = 'person'
    role: str = Field(min_length=1, max_length=80)
    valid_from: date
    valid_to: date | None = None
    contacts: list[Contact] = Field(default_factory=list, max_length=10)


class PartyEdit(Input):
    name: str = Field(min_length=1, max_length=200)
    contacts: list[Contact] = Field(default_factory=list, max_length=10)


class Tenure(Input):
    role: str = Field(min_length=1, max_length=80)
    valid_from: date
    valid_to: date | None = None


class Assignment(Tenure):
    advocate_id: UUID


class Statute(Input):
    act_name: str = Field(min_length=1, max_length=200)
    section: str = Field(min_length=1, max_length=100)


class HearingCreate(Input):
    hearing_date: date
    judge: str = Field(min_length=1, max_length=200)
    outcome: str | None = Field(default=None, max_length=2000)
    next_date: date | None = None


class HearingEdit(Input):
    judge: str | None = Field(default=None, min_length=1, max_length=200)
    outcome: str | None = Field(default=None, max_length=2000)
    next_date: date | None = None


class Reschedule(Input):
    hearing_date: date
    next_date: date | None = None
    reason: str = Field(min_length=1, max_length=2000)


class TaskCreate(Input):
    title: str = Field(min_length=1, max_length=200)
    due_date: date
    assigned_to: UUID | None = None


class TaskEdit(Input):
    title: str | None = Field(default=None, min_length=1, max_length=200)
    due_date: date | None = None
    assigned_to: UUID | None = None
    status: Literal['todo', 'in_progress', 'done', 'cancelled'] | None = None


class Invoice(Input):
    invoice_no: str = Field(min_length=1, max_length=100)
    amount: Decimal = Field(gt=0, max_digits=12, decimal_places=2)
    issued_on: date
    due_on: date


class InvoiceEdit(Input):
    status: Literal['issued', 'void']


class Payment(Input):
    amount: Decimal = Field(gt=0, max_digits=12, decimal_places=2)
    paid_on: date
    reference: str = Field(min_length=1, max_length=100)


class Membership(Input):
    user_id: UUID
    access_level: Literal['read', 'write', 'manage']


@router.get('/lookups')
def lookups(c=Depends(transaction)):
    return {'courts': rows(c, 'SELECT * FROM courts ORDER BY name'),
            'people': rows(c, 'SELECT * FROM auth.directory() ORDER BY display_name')}


@router.post('/accounts', status_code=201)
def provision(body: Provision, c=Depends(transaction)):
    if body.role == 'advocate' and not body.bar_council_no:
        raise HTTPException(422, 'Advocate provisioning requires a bar council number')
    id = c.scalar(text('SELECT auth.provision(:email,:display_name,:role,:password,:bar_council_no)'), body.model_dump())
    return {'user_id': id}


@router.get('/cases')
def list_cases(c=Depends(transaction)):
    return rows(c, 'SELECT c.*,ct.name AS court_name,auth.case_manage(case_id) AS can_manage FROM cases c JOIN courts ct USING(court_id) ORDER BY filed_on DESC,case_no')


@router.post('/cases', status_code=201)
def create_case(body: CaseCreate, c=Depends(transaction)):
    id = c.scalar(text('SELECT auth.create_case(:court_id,:case_no,:case_type,:filed_on)'), body.model_dump())
    return case(c, id)


@router.patch('/cases/{id}')
def edit_case(id: UUID, body: CaseUpdate, c=Depends(transaction)):
    case(c, id, 'manage')
    update(c, 'cases', 'case_id', id, body)
    return case(c, id)


@router.get('/cases/{id}')
def detail(id: UUID, c=Depends(transaction)):
    result = case(c, id)
    # Restricted views never receive the PII key or plaintext, even if they can read the case.
    pii = "auth.app_role() IN ('admin','advocate','paralegal')"
    key = "current_setting('lexledger.pii_key',true)"
    result['parties'] = rows(c, f"SELECT cp.*,p.party_type,CASE WHEN {pii} THEN pgp_sym_decrypt(p.name_ciphertext,{key}) ELSE '[redacted]' END AS name FROM case_party cp JOIN parties p USING(party_id) WHERE cp.case_id=:id ORDER BY cp.valid_from", id=id)
    for party in result['parties']:
        party['contacts'] = rows(c, f"SELECT contact_id,kind,label,CASE WHEN {pii} THEN pgp_sym_decrypt(value_ciphertext,{key}) ELSE '[redacted]' END AS value FROM party_contacts WHERE party_id=:p", p=party['party_id'])
    queries = {
        'advocates': 'SELECT a.*,d.display_name FROM case_advocate a JOIN auth.directory() d USING(advocate_id) WHERE case_id=:id ORDER BY valid_from',
        'statutes': 'SELECT s.* FROM case_statute cs JOIN statutes s USING(statute_id) WHERE cs.case_id=:id',
        'hearings': 'SELECT * FROM hearings WHERE case_id=:id ORDER BY hearing_date',
        'tasks': 'SELECT * FROM tasks WHERE case_id=:id ORDER BY due_date',
        'invoices': 'SELECT * FROM invoice_balances WHERE case_id=:id ORDER BY issued_on',
        'payments': 'SELECT p.* FROM payments p JOIN invoices i USING(invoice_id) WHERE i.case_id=:id ORDER BY paid_on',
        'members': 'SELECT a.*,d.display_name,d.role FROM case_access a JOIN auth.directory() d USING(user_id) WHERE case_id=:id',
        'documents': 'SELECT doc_id,title,doc_type,privilege_level FROM documents WHERE case_id=:id',
        'alerts': 'SELECT * FROM deadline_alerts WHERE case_id=:id ORDER BY due_date',
    }
    for key_name, query in queries.items():
        result[key_name] = rows(c, query, id=id)
    return result


@router.post('/cases/{id}/members')
def member(id: UUID, body: Membership, request: Request, c=Depends(transaction)):
    case(c, id, 'manage')
    c.execute(text("INSERT INTO case_access(case_id,user_id,access_level,granted_by) VALUES(:id,:user_id,:access_level,:actor) ON CONFLICT(case_id,user_id) DO UPDATE SET access_level=EXCLUDED.access_level,granted_by=EXCLUDED.granted_by"),
              {'id': id, **body.model_dump(), 'actor': request.state.user['user_id']})
    return {'ok': True}


@router.delete('/cases/{id}/members/{user}')
def remove_member(id: UUID, user: UUID, c=Depends(transaction)):
    case(c, id, 'manage')
    c.execute(text('DELETE FROM case_access WHERE case_id=:id AND user_id=:user'), {'id': id, 'user': user})
    return {'ok': True}


def contacts(c, party, values):
    for contact in values:
        c.execute(text("INSERT INTO party_contacts(party_id,kind,label,value_ciphertext) VALUES(:p,:kind,:label,pgp_sym_encrypt(:value,current_setting('lexledger.pii_key',true))) ON CONFLICT(party_id,kind,label) DO UPDATE SET value_ciphertext=EXCLUDED.value_ciphertext"),
                  {'p': party, **contact.model_dump()})


@router.post('/cases/{id}/parties', status_code=201)
def add_party(id: UUID, body: PartyCreate, c=Depends(transaction)):
    case(c, id, 'write')
    party = uuid4()
    c.execute(text("INSERT INTO parties(party_id,name_ciphertext,party_type) VALUES(:p,pgp_sym_encrypt(:name,current_setting('lexledger.pii_key',true)),:type)"),
              {'p': party, 'name': body.name, 'type': body.party_type})
    c.execute(text('INSERT INTO case_party(case_id,party_id,role,valid_from,valid_to) VALUES(:id,:p,:role,:valid_from,:valid_to)'),
              {'id': id, 'p': party, 'role': body.role, 'valid_from': body.valid_from, 'valid_to': body.valid_to})
    contacts(c, party, body.contacts)
    return {'party_id': party}


@router.patch('/cases/{id}/parties/{party}')
def edit_party(id: UUID, party: UUID, body: PartyEdit, c=Depends(transaction)):
    case(c, id, 'write')
    if not rows(c, 'SELECT 1 FROM case_party WHERE case_id=:id AND party_id=:p', id=id, p=party):
        raise HTTPException(404, 'Party not linked to this case')
    result = c.execute(text("UPDATE parties SET name_ciphertext=pgp_sym_encrypt(:name,current_setting('lexledger.pii_key',true)) WHERE party_id=:p"), {'p': party, 'name': body.name})
    if not result.rowcount:
        raise HTTPException(403, 'Shared party requires access to all linked cases')
    contacts(c, party, body.contacts)
    return {'ok': True}


def end_tenure(c, table, column, id, entity, body):
    result = c.execute(text(f'UPDATE {table} SET valid_to=:valid_to WHERE case_id=:id AND {column}=:entity AND role=:role AND valid_from=:valid_from'),
                       {'id': id, 'entity': entity, **body.model_dump()})
    if result.rowcount != 1:
        raise HTTPException(404, 'Assignment not found')
    return {'ok': True}


@router.patch('/cases/{id}/parties/{party}/tenure')
def party_tenure(id: UUID, party: UUID, body: Tenure, c=Depends(transaction)):
    case(c, id, 'write')
    return end_tenure(c, 'case_party', 'party_id', id, party, body)


@router.post('/cases/{id}/advocates', status_code=201)
def assign(id: UUID, body: Assignment, request: Request, c=Depends(transaction)):
    case(c, id, 'manage')
    c.execute(text('INSERT INTO case_advocate(case_id,advocate_id,role,valid_from,valid_to) VALUES(:id,:advocate_id,:role,:valid_from,:valid_to)'), {'id': id, **body.model_dump()})
    user = c.scalar(text('SELECT user_id FROM advocates WHERE advocate_id=:a'), {'a': body.advocate_id})
    c.execute(text("INSERT INTO case_access(case_id,user_id,access_level,granted_by) VALUES(:id,:user,'manage',:actor) ON CONFLICT DO NOTHING"), {'id': id, 'user': user, 'actor': request.state.user['user_id']})
    return {'ok': True}


@router.patch('/cases/{id}/advocates/{advocate}/tenure')
def advocate_tenure(id: UUID, advocate: UUID, body: Tenure, c=Depends(transaction)):
    case(c, id, 'manage')
    return end_tenure(c, 'case_advocate', 'advocate_id', id, advocate, body)


@router.post('/cases/{id}/statutes', status_code=201)
def tag_statute(id: UUID, body: Statute, c=Depends(transaction)):
    case(c, id, 'write')
    c.execute(text('INSERT INTO statutes(act_name,section) VALUES(:act_name,:section) ON CONFLICT DO NOTHING'), body.model_dump())
    statute = c.scalar(text('SELECT statute_id FROM statutes WHERE act_name=:act_name AND section=:section'), body.model_dump())
    c.execute(text('INSERT INTO case_statute(case_id,statute_id) VALUES(:id,:s) ON CONFLICT DO NOTHING'), {'id': id, 's': statute})
    return {'statute_id': statute}


@router.post('/cases/{id}/hearings', status_code=201)
def add_hearing(id: UUID, body: HearingCreate, c=Depends(transaction)):
    case(c, id, 'write')
    hearing = c.scalar(text('INSERT INTO hearings(case_id,hearing_date,judge,outcome,next_date) VALUES(:id,:hearing_date,:judge,:outcome,:next_date) RETURNING hearing_id'), {'id': id, **body.model_dump()})
    return {'hearing_id': hearing}


@router.patch('/cases/{id}/hearings/{hearing}')
def edit_hearing(id: UUID, hearing: UUID, body: HearingEdit, c=Depends(transaction)):
    case(c, id, 'write')
    return update(c, 'hearings', 'hearing_id', hearing, body, id)


@router.post('/cases/{id}/hearings/{hearing}/reschedule')
def reschedule(id: UUID, hearing: UUID, body: Reschedule, c=Depends(transaction)):
    case(c, id, 'manage')
    if not rows(c, 'SELECT 1 FROM hearings WHERE hearing_id=:h AND case_id=:id', h=hearing, id=id):
        raise HTTPException(404, 'Hearing not found')
    revision = c.scalar(text('SELECT auth.reschedule(:h,:hearing_date,:next_date,:reason)'), {'h': hearing, **body.model_dump()})
    return {'revision_id': revision}


@router.get('/cases/{id}/hearings/{hearing}/history')
def history(id: UUID, hearing: UUID, c=Depends(transaction)):
    case(c, id)
    if not rows(c, 'SELECT 1 FROM hearings WHERE hearing_id=:h AND case_id=:id', h=hearing, id=id):
        raise HTTPException(404, 'Hearing not found')
    return rows(c, 'SELECT r.*,e.entry_hash AS custody_hash FROM hearing_date_revisions r LEFT JOIN custody_events e ON e.entry_id=r.source_entry_id WHERE r.hearing_id=:h ORDER BY recorded_at', h=hearing)


@router.post('/cases/{id}/tasks', status_code=201)
def add_task(id: UUID, body: TaskCreate, c=Depends(transaction)):
    case(c, id, 'write')
    return {'task_id': c.scalar(text('INSERT INTO tasks(case_id,title,due_date,assigned_to) VALUES(:id,:title,:due_date,:assigned_to) RETURNING task_id'), {'id': id, **body.model_dump()})}


@router.patch('/cases/{id}/tasks/{task}')
def edit_task(id: UUID, task: UUID, body: TaskEdit, c=Depends(transaction)):
    case(c, id, 'write')
    return update(c, 'tasks', 'task_id', task, body, id)


@router.post('/cases/{id}/invoices', status_code=201)
def invoice(id: UUID, body: Invoice, c=Depends(transaction)):
    case(c, id, 'manage')
    invoice = c.scalar(text('INSERT INTO invoices(case_id,invoice_no,amount,issued_on,due_on) VALUES(:id,:invoice_no,:amount,:issued_on,:due_on) RETURNING invoice_id'), {'id': id, **body.model_dump()})
    return {'invoice_id': invoice}


@router.patch('/cases/{id}/invoices/{invoice}')
def edit_invoice(id: UUID, invoice: UUID, body: InvoiceEdit, c=Depends(transaction)):
    case(c, id, 'manage')
    return update(c, 'invoices', 'invoice_id', invoice, body, id)


@router.post('/cases/{id}/invoices/{invoice}/payments', status_code=201)
def pay(id: UUID, invoice: UUID, body: Payment, c=Depends(transaction)):
    case(c, id, 'manage')
    if not rows(c, 'SELECT 1 FROM invoices WHERE case_id=:id AND invoice_id=:i', id=id, i=invoice):
        raise HTTPException(404, 'Invoice not found')
    return {'payment_id': c.scalar(text('INSERT INTO payments(invoice_id,amount,paid_on,reference) VALUES(:i,:amount,:paid_on,:reference) RETURNING payment_id'), {'i': invoice, **body.model_dump()})}


@router.get('/dashboard')
def dashboard(c=Depends(transaction)):
    return {'alerts': rows(c, 'SELECT * FROM deadline_alerts ORDER BY due_date'),
            'cause_list': rows(c, 'SELECT * FROM cause_list ORDER BY hearing_date'),
            'workload': rows(c, 'SELECT * FROM advocate_workload ORDER BY case_no')}
