"""Small held-out wording probes, separate from training and from OCR quality."""
import json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'backend'))
from app.ml_models import models,embedding
from app.config import ROOT
from sklearn.metrics import classification_report
model,manifest=models()
texts=['The contract can be terminated on notice','Do not disclose private information','The supplier must indemnify us for losses','Unlimited financial liability applies','The court heard the matter today']
expected=['termination','confidentiality','indemnity','liability','other'];predicted=list(model['clause'].predict(texts))
fixtures=json.loads((ROOT/'fixtures/phase5/precedents.json').read_text())
queries=[('eviction','property owner forced the occupant out before giving any notice'),('contract','broken promise to perform an agreement'),('bail','prisoner requests freedom before trial'),('privacy','secret personal records leaked'),('negligence','careless driver injured a pedestrian'),('delay','trial postponed repeatedly by congested calendar')]
ranks=[]
for expected_topic,query in queries:
 ranked=sorted(fixtures,key=lambda p:-float(embedding(query)@embedding(p['title']+' '+p['text'])))
 ranks.append({'query':query,'expected':expected_topic,'top':ranked[0]['key'],'correct':ranked[0]['key']==expected_topic})
result={'clause_probes':[{'text':t,'expected':e,'predicted':str(p)} for t,e,p in zip(texts,expected,predicted)],
        'clause_metrics':classification_report(expected,predicted,output_dict=True,zero_division=0),
        'semantic_probes':ranks,'semantic_top1_accuracy':sum(r['correct'] for r in ranks)/len(ranks),
        'prediction_metrics':manifest['metrics'],'limitations':'Tiny held-out synthetic wording probes; not real-document or out-of-domain accuracy. Prediction test cases are disjoint from training, generated from the same known family.'}
(ROOT/'data/model-evaluation.json').write_text(json.dumps(result,indent=2));print(json.dumps(result,indent=2))
