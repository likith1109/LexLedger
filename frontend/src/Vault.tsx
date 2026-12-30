import {TrainedAnalysis} from './Discovery';
import React, { FormEvent, useEffect, useState } from 'react';
import { AnalysisPanel } from './Analysis';

type Row = Record<string, any>;
async function call(path: string, method = 'GET') {
  const response = await fetch('/api' + path, { method, headers: { 'X-LexLedger-Request': '1' } });
  const body = await response.json();
  if (!response.ok) throw new Error(typeof body.detail === 'string' ? body.detail : 'Document operation failed.');
  return body;
}
async function hex(data: ArrayBuffer) { return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', data))).map(n => n.toString(16).padStart(2, '0')).join(''); }
async function upload(file: File, metadata: Row, actor: string) {
  // No bytes or session credentials in storage. Only a digest and a retry UUID survive reload.
  const fingerprint = await hex(new TextEncoder().encode(actor + JSON.stringify(metadata) + file.name + await hex(await file.arrayBuffer())).buffer);
  const key = 'lexledger-upload:' + fingerprint;
  const id = sessionStorage.getItem(key) || crypto.randomUUID();
  sessionStorage.setItem(key, id);
  const form = new FormData(); form.append('metadata', JSON.stringify(metadata)); form.append('file', file);
  const response = await fetch('/api/vault/uploads/' + id, { method: 'POST', headers: { 'X-LexLedger-Request': '1' }, body: form });
  const result = await response.json();
  if (!response.ok) throw new Error(typeof result.detail === 'string' ? result.detail : 'Upload was not confirmed. Retry with the same file and details.');
  sessionStorage.removeItem(key);
  return result;
}
function UploadForm({ actor, role, caseId, document, courts, onDone }: { actor: string; role: string; caseId?: string; document?: Row; courts?: Row[]; onDone: (data: Row) => void }) {
  const [busy, setBusy] = useState(false); const [error, setError] = useState('');
  const filing = !caseId && !document;
  async function send(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const form = event.currentTarget; const values = new FormData(form);
    const file = values.get('file') as File;
    if (!file.size || file.size > 20 * 1024 * 1024) { setError('Choose a nonempty file no larger than 20 MiB.'); return; }
    let metadata: Row;
    if (document) metadata = { doc_id: document.doc_id, expected_version: document.versions.at(-1)?.version ?? 0 };
    else {
      metadata = { title: values.get('title'), doc_type: values.get('doc_type'), privilege_level: values.get('privilege_level') };
      if (caseId) metadata.case_id = caseId;
      else metadata.new_case = { court_id: values.get('court_id'), case_no: values.get('case_no'), case_type: values.get('case_type'), filed_on: values.get('filed_on') };
    }
    setBusy(true); setError('');
    try { const result = await upload(file, metadata, actor); form.reset(); onDone(result); }
    catch (e) { setError((e as Error).message); }
    finally { setBusy(false); }
  }
  const title = document ? 'Upload new version' : filing ? 'File case with initial document' : 'Upload document';
  return <form onSubmit={send} aria-label={title}><fieldset disabled={busy}><legend>{title}</legend><div className="form-grid">
    {filing && <><label>Court<select name="court_id" aria-label="Court" required>{courts?.map(c => <option key={c.court_id} value={c.court_id}>{c.name}</option>)}</select></label><label>Case number<input name="case_no" required maxLength={100}/></label><label>Case type<input name="case_type" required defaultValue="civil"/></label><label>Filing date<input name="filed_on" type="date" required defaultValue={new Date().toISOString().slice(0,10)}/></label></>}
    {!document && <><label>Document title<input name="title" required maxLength={200}/></label><label>Document type<input name="doc_type" required defaultValue="order" maxLength={100}/></label><label>Document privilege<select name="privilege_level" aria-label="Document privilege">{(role === 'admin' || role === 'advocate' ? ['standard','confidential','privileged'] : ['standard','confidential']).map(p => <option key={p}>{p}</option>)}</select></label></>}
    <label>Upload file<input name="file" type="file" required accept=".pdf,.png,.jpg,.jpeg,.txt"/></label></div>
    <p className="muted">PDF, PNG, JPEG or UTF-8 text · Maximum 20 MiB. {document ? 'The existing document privilege applies to every version.' : 'The chosen privilege applies to this document and all its versions.'}</p>
    <button type="submit">{busy ? 'Uploading and registering…' : title}</button>{error && <p role="alert">{error}</p>}
  </fieldset></form>;
}
export function InitialFiling({ user, courts, go }: { user: Row; courts: Row[]; go: (path: string) => void }) {
  return <section className="panel"><UploadForm actor={user.user_id} role={user.role} courts={courts} onDone={r => go('/cases/' + r.case_id + '/documents/' + r.doc_id)}/></section>;
}
export function VaultSection({ record, user, go }: { record: Row; user: Row; go: (path: string) => void }) {
  return <section className="panel" id="documents"><h2>Document vault</h2><p>Every registered version retains its bytes, uploader, SHA-256 and custody history.</p>
    {record.documents.map((d: Row) => <article key={d.doc_id}><h3>{d.title} <span className="badge">{d.privilege_level}</span></h3><button className="secondary" onClick={() => go('/cases/' + record.case_id + '/documents/' + d.doc_id)}>Open vault: {d.title}</button></article>)}
    {record.can_write && <details><summary>Upload a document</summary><UploadForm caseId={record.case_id} actor={user.user_id} role={user.role} onDone={r => go('/cases/' + r.case_id + '/documents/' + r.doc_id)}/></details>}
    <p className="muted">Access to versions, bytes, custody and reports follows your case membership and the document privilege. OCR proposals and advocate review are available in the document screen.</p>
  </section>;
}
export function DocumentScreen({ id, caseId, user, go }: { id: string; caseId: string; user: Row; go: (path:string) => void }) {
  const [doc, setDoc] = useState<Row | null>(null); const [error, setError] = useState(''); const [events, setEvents] = useState<Row[] | null>(null);
  const [report, setReport] = useState<Row | null>(null); const [busy, setBusy] = useState(false);
  async function load() { try { const value = await call('/documents/' + id); if(value.case_id !== caseId)throw new Error('Document does not belong to this case.'); setDoc(value);setError(''); } catch(e){setDoc(null);setError((e as Error).message);} }
  useEffect(() => { load(); }, [id]);
  async function check() { setBusy(true);setError('');try{setReport(await call('/documents/'+id+'/verify','POST'));setEvents(null);}catch(e){setError((e as Error).message);}finally{setBusy(false);} }
  if(!doc)return <section className="panel"><h1>{error ? 'Document unavailable' : 'Opening document…'}</h1>{error&&<p role="alert">{error}</p>}<button onClick={()=>go('/cases/'+caseId)}>Back to case</button></section>;
  return <><button className="text-button" onClick={()=>go('/cases/'+caseId)}>Back to case</button><div className="page-heading"><div><p className="eyebrow">DOCUMENT VAULT</p><h1>{doc.title}</h1><p>{doc.doc_type} · {doc.versions.length} preserved versions</p></div><span className="badge">{doc.privilege_level}</span></div>{error&&<p role="alert">{error}</p>}
    <section className="panel"><h2>Version history</h2>{doc.versions.map((v: Row)=><article key={v.version}><h3>Version {v.version} · {v.filename ?? 'Legacy document'}</h3><p>{v.byte_size} bytes · {v.mime_type} · Uploaded {new Date(v.recorded_at).toLocaleString()}</p><p className="source">Version ID: {id}:{v.version}<br/>Uploader: {v.uploaded_by}<br/>SHA-256: {v.sha256}<br/>Upload custody ID: {v.upload_custody_id ?? 'See custody history'}</p>{v.stored ? <div className="inline-actions"><a className="button-link" target="_blank" rel="noopener" href={'/api/documents/'+id+'/versions/'+v.version+'/content'}>Open version {v.version}</a><a className="button-link secondary" href={'/api/documents/'+id+'/versions/'+v.version+'/content?download=true'}>Download version {v.version}</a></div> : <p role="status">Legacy bytes need the documented fixture import.</p>}</article>)}
    {doc.can_upload && <details><summary>Upload new version</summary><UploadForm key={doc.versions.length} document={doc} actor={user.user_id} role={user.role} onDone={()=>{setReport(null);setEvents(null);load();}}/></details>}</section>
    <TrainedAnalysis docId={id} version={doc.versions.at(-1)?.version??1}/><AnalysisPanel key={doc.versions.length} doc={doc}/><section className="panel" aria-label="Integrity verification"><h2>Integrity verification</h2><p>Checks the custody chain and the actual stored bytes of every version, including earlier versions.</p><button onClick={check} disabled={busy}>{busy?'Verifying…':'Verify Integrity'}</button>{report&&<div className={report.ok?'integrity-pass':'integrity-fail'} role="status"><h3>{report.ok?'Integrity verified':'Integrity verification failed'}</h3><p>Custody chain: {report.report.chain_ok?'Pass':'Fail'}</p>{report.report.versions.map((v: Row)=><p key={v.version}>Version {v.version}: {v.ok?'Bytes match SHA-256':'Bytes failed verification'} {v.error??''}</p>)}<p className="source">Report SHA-256: {report.report_sha256}</p><a className="button-link" href={'/api/integrity-reports/'+report.report_id}>Download integrity report</a><p className="muted">Technical point-in-time report. It does not certify legal admissibility or provide an external timestamp.</p></div>}</section>
    <section className="panel"><h2>Custody history</h2><button className="secondary" onClick={async()=>{try{setEvents(await call('/documents/'+id+'/custody'));setError('');}catch(e){setError((e as Error).message);}}}>Load custody history</button>{events&&<><p>{events.length} recorded actions across all versions.</p><div className="table-scroll"><table><thead><tr><th>Sequence</th><th>Version</th><th>Action</th><th>Actor</th><th>Recorded</th><th>Entry / previous hash</th></tr></thead><tbody>{events.map(e=><tr key={e.entry_id}><td>{e.sequence_no}</td><td>{e.version}</td><td>{e.action}<small>{e.details.resource}</small></td><td className="source">{e.actor_id}</td><td>{new Date(e.ts).toLocaleString()}</td><td className="source">{e.entry_id}<br/>{e.entry_hash}<br/>{e.prev_hash}</td></tr>)}</tbody></table></div></>}</section>
  </>;
}
