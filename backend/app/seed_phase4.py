"""Add one dedicated OCR/review demo case; never reset prior approvals or original fixtures."""
from datetime import date
from sqlalchemy import select
from .db import engine,metadata
from .seed import demo_id


def seed():
    tables=metadata().tables
    with engine().begin() as c:
        def put(name,**values):
            table=tables[name]
            if not c.execute(select(table).where(*(col==values[col.name] for col in table.primary_key))).first():
                c.execute(table.insert().values(**values))
        id=demo_id('phase4-demo-case')
        put('cases',case_id=id,court_id=demo_id('court'),case_no='PH4-OCR-DEMO',case_type='civil',filed_on=date(2026,1,1))
        for role in ('admin','advocate','paralegal','client','auditor'):
            put('case_access',case_id=id,user_id=demo_id(role),access_level='manage' if role in ('admin','advocate') else 'read',granted_by=demo_id('admin'))
        put('case_advocate',case_id=id,advocate_id=demo_id('advocate-profile'),role='lead',valid_from=date(2026,1,1))
        put('hearings',hearing_id=demo_id('phase4-demo-hearing'),case_id=id,hearing_date=date(2027,3,5),judge='Fictitious OCR Demo Judge',next_date=date(2027,4,1))
    print('PH4-OCR-DEMO case ID:',id)
    print('Existing records and prior review decisions preserved.')

if __name__=='__main__':seed()
