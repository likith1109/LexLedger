"""Small trained synthetic-domain models. No general legal accuracy claim."""
from functools import lru_cache
import hashlib,json,re
import joblib
import numpy as np
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.pipeline import make_pipeline
from sklearn.linear_model import LogisticRegression
from sklearn.feature_extraction import DictVectorizer
from sklearn.ensemble import RandomForestRegressor
from sklearn.dummy import DummyRegressor
from sklearn.metrics import mean_absolute_error,accuracy_score
from .config import ROOT

FOLDER=ROOT/'data/models'
TOPICS={
'eviction':['landlord eviction tenant notice','owner removed renter without warning','rental possession housing lease','tenant displaced from apartment','occupant expelled by property owner','renter seeks notice before removal'],
'contract':['breach contract damages agreement','promise broken compensation bargain','failure perform commercial obligations','supplier violated signed terms','buyer seeks payment for nonperformance','enforcement of contractual duties'],
'bail':['bail custody release accused','prisoner seeks temporary freedom','detained suspect release conditions','criminal detention liberty bond','arrested person requests bail','pretrial release from prison'],
'privacy':['privacy confidential personal information','private data disclosed without consent','sensitive records leaked publicly','unauthorized sharing of identity details','protect personal data confidentiality','disclosure of secret medical records'],
'negligence':['negligence injury duty care','careless driver caused harm','accident victim compensation','failure reasonable safety precautions','reckless conduct injured pedestrian','damages for preventable injuries'],
'delay':['hearing adjournment scheduling delay','court postpones trial next date','judicial calendar congestion','case listing deferred to later session','request accelerated hearing schedule','repeated adjournments prolong proceedings']}
CLAUSES={
'confidentiality':['Information shall remain secret','Parties must not disclose confidential records','Private material cannot be shared','Disclosure requires prior consent'],
'liability':['Liability shall be unlimited','Responsibility for losses is capped','Damages payable without limitation','Party bears financial responsibility'],
'indemnity':['Supplier shall indemnify the buyer','Reimburse all third party claims','Hold the recipient harmless','Cover losses arising from litigation'],
 'termination':['Either party may terminate this agreement','Cancellation requires thirty days notice','The contract may be ended early','Default permits immediate rescission'],
 'other':['The hearing is listed next month','The court received documents','The party resides in Bengaluru','Section nine applies to this case']}

def token_features(tokens,i):
    word=tokens[i]
    return {'word':word.lower(),'capital':word[:1].isupper(),'previous':tokens[i-1].lower() if i else '<start>',
            'next':tokens[i+1].lower() if i+1<len(tokens) else '<end>'}

def train():
    FOLDER.mkdir(parents=True,exist_ok=True)
    texts=[];labels=[]
    for label,phrases in TOPICS.items():
        for phrase in phrases:
            for prefix in ('','Synthetic dispute concerns ','The issue involves '):texts.append(prefix+phrase);labels.append(label)
    semantic=make_pipeline(TfidfVectorizer(ngram_range=(1,2),sublinear_tf=True),LogisticRegression(C=12,max_iter=1000,random_state=252))
    semantic.fit(texts,labels)
    cx=[];cy=[]
    for label,phrases in CLAUSES.items():
        for phrase in phrases:
            for prefix in ('','This order states: ','The document provides: '):cx.append(prefix+phrase);cy.append(label)
    clause=make_pipeline(TfidfVectorizer(ngram_range=(1,2)),LogisticRegression(C=10,max_iter=1000,random_state=252)).fit(cx,cy)
    features=[];tags=[]
    for name in ('Aruna','Bhavana','Chitra','Devika','Eshan','Farhan','Girish','Harini'):
        for text,tag in [(f'Judge {name} heard the matter','JUDGE'),(f'Party {name} submitted evidence','PARTY'),(f'Advocate {name} appeared today','ADVOCATE'),(f'{name} Court issued the order','COURT')]:
            tokens=re.findall(r'\w+',text)
            for i,word in enumerate(tokens):features.append(token_features(tokens,i));tags.append(tag if word==name else 'O')
    ner=make_pipeline(DictVectorizer(),LogisticRegression(C=5,max_iter=1000,random_state=252)).fit(features,tags)
    rng=np.random.default_rng(252)
    x=np.column_stack([rng.integers(0,3,600),rng.integers(0,3,600),rng.integers(0,7,600),rng.integers(0,120,600)])
    # Every feature exists at the observation snapshot. Future outcomes never enter x.
    y=np.column_stack([14+8*x[:,0]+5*x[:,1]+6*x[:,2]+rng.normal(0,3,600),
        100+30*x[:,0]+20*x[:,1]+24*x[:,2]-.35*x[:,3]+rng.normal(0,10,600)])
    train_x,test_x=x[:480],x[480:];train_y,test_y=y[:480],y[480:]
    reg=RandomForestRegressor(n_estimators=100,min_samples_leaf=3,random_state=252,n_jobs=1).fit(train_x,train_y)
    baseline=DummyRegressor(strategy='median').fit(train_x,train_y)
    metrics={name:{'model_mae_days':round(mean_absolute_error(test_y[:,i],reg.predict(test_x)[:,i]),3),'baseline_median_mae_days':round(mean_absolute_error(test_y[:,i],baseline.predict(test_x)[:,i]),3)} for i,name in enumerate(['hearing_interval','remaining_case_duration'])}
    probes=[('owner evicted the renter without warning','eviction'),('prisoner requests release on bond','bail'),('secret personal records disclosed','privacy'),('careless driver injured a victim','negligence')]
    metrics['topic_probe_accuracy']=accuracy_score([p[1] for p in probes],semantic.predict([p[0] for p in probes]))
    entities=['Judge Kavya heard this case','Party Latha submitted documents','Advocate Manoj appeared','Navya Court issued notice']
    expected=['JUDGE','PARTY','ADVOCATE','COURT'];pred=[]
    for sentence in entities:
        tokens=re.findall(r'\w+',sentence);i=next(i for i,t in enumerate(tokens) if t in ('Kavya','Latha','Manoj','Navya'));pred.append(ner.predict([token_features(tokens,i)])[0])
    metrics['entity_unseen_name_accuracy']=accuracy_score(expected,pred)
    artifact={'semantic':semantic,'clause':clause,'ner':ner,'regressor':reg}
    path=FOLDER/'synthetic-v1.joblib';joblib.dump(artifact,path)
    manifest={'version':'synthetic-v1','sha256':hashlib.sha256(path.read_bytes()).hexdigest(),'metrics':metrics,
        'training':'Explicitly labeled synthetic topic/clause/entity templates; prediction seed 252, disjoint 480 train / 120 held-out cases',
        'features':['court_level_code','case_type_code','adjournments_to_date','age_days'],
        'limitations':['Synthetic-domain classifiers only; not pretrained legal-language models','Small template probes are not real-world evaluation','Prediction outcomes follow a synthetic generator, not empirical court histories','Scores are uncalibrated and advisory']}
    (FOLDER/'manifest.json').write_text(json.dumps(manifest,indent=2));models.cache_clear();return manifest

@lru_cache
def models():
    path=FOLDER/'synthetic-v1.joblib';manifest=json.loads((FOLDER/'manifest.json').read_text())
    if hashlib.sha256(path.read_bytes()).hexdigest()!=manifest['sha256']:raise ValueError('Model artifact digest mismatch')
    # Operator-generated local artifact only; never accept a pickle from HTTP/Mongo/document uploads.
    return joblib.load(path),manifest

def embedding(text):
    model,_=models();pipe=model['semantic'];v=pipe[0].transform([text])
    if v.nnz==0:return np.zeros(len(TOPICS))
    p=pipe[1].predict_proba(v)[0]
    # Center against a uniform prior; similarity is learned synthetic topic affinity.
    p=np.maximum(p-1/len(TOPICS),0);norm=np.linalg.norm(p)
    return p/norm if norm else p

def analyze(text):
    model,manifest=models();result=[]
    for line in text.splitlines():
        if not line.strip():continue
        probs=model['clause'].predict_proba([line])[0];index=int(np.argmax(probs));label=model['clause'].classes_[index]
        tokens=re.findall(r'\w+',line);entities=[]
        if tokens:
            tags=model['ner'].predict([token_features(tokens,i) for i in range(len(tokens))])
            entities=[{'text':t,'label':str(tag),'token':i} for i,(t,tag) in enumerate(zip(tokens,tags)) if tag!='O']
        result.append({'excerpt':line,'clause_label':str(label),'score':round(float(probs[index]),4),'entities':entities,
            'risk_flag':'Human review of financial responsibility suggested' if label in ('liability','indemnity') else None})
    return {'method':'Trained TF-IDF logistic clause classifier and context-feature token classifier','model_sha256':manifest['sha256'],'lines':result,'limitations':manifest['limitations']}

if __name__=='__main__':print(json.dumps(train(),indent=2))
