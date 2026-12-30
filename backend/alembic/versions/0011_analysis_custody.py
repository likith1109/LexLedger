"""Record the automated OCR action once, explicitly on behalf of its uploader."""
from alembic import op
revision='0011_analysis_custody'
down_revision='0010_worker_scope'
branch_labels=None
depends_on=None

def upgrade():
    c=op.get_bind()
    definition=c.exec_driver_sql("SELECT pg_get_functiondef('ocr.finish(uuid,uuid,text,text,jsonb)'::regprocedure)").scalar()
    definition=definition.replace('old_hash text;', 'old_hash text; inserted integer; uploader uuid;')
    marker="VALUES(key,j.doc_id,j.version,j.sha256,p->>'pipeline_version',j.language,result_hash,id) ON CONFLICT DO NOTHING;"
    assert marker in definition
    definition=definition.replace(marker,marker+"""
 GET DIAGNOSTICS inserted=ROW_COUNT;
 IF inserted=1 THEN
  SELECT uploaded_by INTO uploader FROM public.document_versions WHERE doc_id=j.doc_id AND version=j.version;
  INSERT INTO public.custody_events(doc_id,version,action,actor_id,details)
  VALUES(j.doc_id,j.version,'annotated',uploader,jsonb_build_object('resource','ocr_analysis','principal','system_worker',
   'on_behalf_of_uploader',uploader,'analysis_key',key,'sha256',j.sha256));
 END IF;
""")
    c.exec_driver_sql(definition,execution_options={'no_parameters':True})

def downgrade():raise RuntimeError('Custody history must be retained.')
