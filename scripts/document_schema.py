"""Generate the final schema catalog and diagrams from actual migrated PostgreSQL."""
import json,sys,subprocess
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.db import engine
from app.config import ROOT
from sqlalchemy import inspect,text
out=ROOT/'docs';lines=['# Relational schema catalog','', 'Generated from PostgreSQL at Alembic head `0013_read_policy_plans`. SQL migrations remain authority.','']
dot=['digraph LexLedger {','graph [rankdir=LR, overlap=false, splines=polyline];','node [shape=record,fontname="DejaVu Sans",fontsize=10];'];mermaid=['erDiagram'];mapping={}
with engine().connect() as c:
 ins=inspect(c)
 # PostgreSQL reflection may omit the default schema from pg_get_constraintdef.
 # Use pg_constraint namespaces as authority, including cross-schema public FKs.
 targets={(r['child_schema'],r['child_table'],r['name']):r['parent_schema'] for r in c.execute(text("""
 SELECT nc.nspname AS child_schema,tc.relname AS child_table,k.conname AS name,np.nspname AS parent_schema
 FROM pg_constraint k JOIN pg_class tc ON tc.oid=k.conrelid JOIN pg_namespace nc ON nc.oid=tc.relnamespace
 JOIN pg_class tp ON tp.oid=k.confrelid JOIN pg_namespace np ON np.oid=tp.relnamespace WHERE k.contype='f'
 """)).mappings()}
 def foreign_keys(table,schema):
  return [{**fk,'referred_schema':targets[(schema,table,fk['name'])]} for fk in ins.get_foreign_keys(table,schema=schema)]
 for schema in ('public','auth','vault','ocr'):
  for table in ins.get_table_names(schema=schema):
   name=schema+'.'+table;label=schema+'_'+table;mapping[name]=label
   pk=ins.get_pk_constraint(table,schema=schema)['constrained_columns'];foreign=foreign_keys(table,schema)
   fkcols={a for f in foreign for a in f['constrained_columns']};columns=ins.get_columns(table,schema=schema)
   lines+=['## '+name,'','Primary key: '+(', '.join(pk) or '(none)'),'', '| Column | SQL type | Null? | Key |','|---|---|---|---|']
   fields=[];mermaid+=['    '+label+' {']
   for col in columns:
    key=('PK' if col['name'] in pk else '')+(' FK' if col['name'] in fkcols else '')
    lines+=['| '+col['name']+' | '+str(col['type'])+' | '+('yes' if col['nullable'] else 'no')+' | '+key+' |']
    fields.append(col['name']+' '+key)
    typ=str(col['type']).split('(')[0].replace(' ','_').replace('[]','_array')
    mermaid+=['        '+typ+' '+col['name']+(' PK' if col['name'] in pk else ' FK' if col['name'] in fkcols else '')]
   mermaid+=['    }'];dot+=['"'+label+'" [label='+json.dumps('{'+name+'|'+r'\l'.join(fields)+r'\l}')+'];']
   for unique in ins.get_unique_constraints(table,schema=schema):lines+=['','Alternate UNIQUE: '+', '.join(unique['column_names'])]
   for index in ins.get_indexes(table,schema=schema):
    lines+=['','Index '+index['name']+(' UNIQUE' if index['unique'] else '')+': '+str(index.get('column_names'))]
   for check in ins.get_check_constraints(table,schema=schema):lines+=['','CHECK: `'+check['sqltext']+'`']
   for fk in foreign:lines+=['','FK ('+', '.join(fk['constrained_columns'])+') → '+(fk['referred_schema'] or schema)+'.'+fk['referred_table']+' ('+', '.join(fk['referred_columns'])+')']
   lines+=['']
 for schema in ('public','auth','vault','ocr'):
  for table in ins.get_table_names(schema=schema):
   for fk in foreign_keys(table,schema):
    parent=(fk['referred_schema'] or schema)+'.'+fk['referred_table'];child=schema+'.'+table
    assert parent in mapping, parent
    label=', '.join(fk['constrained_columns'])
    dot+=['"'+mapping[parent]+'" -> "'+mapping[child]+'" [label='+json.dumps(label)+',fontsize=8];']
    unique_sets=[set(ins.get_pk_constraint(table,schema=schema)['constrained_columns'])]+[set(u['column_names']) for u in ins.get_unique_constraints(table,schema=schema)]
    one=set(fk['constrained_columns']) in unique_sets
    nullable={column['name']:column['nullable'] for column in ins.get_columns(table,schema=schema)}
    parent_mark='|o' if any(nullable[column] for column in fk['constrained_columns']) else '||'
    mermaid+=['    '+mapping[parent]+' '+parent_mark+'--'+('o|' if one else 'o{')+' '+mapping[child]+' : "'+label+'"']
 lines+=['## Views','']
 for schema in ('public','auth','vault','ocr'):
  for view in ins.get_view_names(schema=schema):lines+=['- '+schema+'.'+view]
 lines+=['','Diagram edges show referential parent→child direction; exact optionality and composite/alternate keys are authoritative in this catalog and SQL. One-to-one advocate profile follows UNIQUE(user_id); junction tenure uses composite keys.']
dot+=['}'];(out/'relational-schema.md').write_text('\n'.join(lines)+'\n');(out/'final-er.dot').write_text('\n'.join(dot)+'\n');(out/'final-er.mmd').write_text('\n'.join(mermaid)+'\n')
subprocess.run(['dot','-Tsvg',str(out/'final-er.dot'),'-o',str(out/'final-er.svg')],check=True)
print('Generated catalog, Graphviz SVG/DOT and Mermaid ER from all public/auth/vault/ocr tables.')
