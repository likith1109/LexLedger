import { test, expect, Page } from '@playwright/test';
import { readFileSync,writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { spawn, ChildProcess } from 'node:child_process';
const root=resolve('..');
const password=readFileSync(resolve(root,'.env'),'utf8').match(/^DEMO_PASSWORD=(.+)$/m)![1].trim();
const headers={'X-LexLedger-Request':'1'};
let worker:ChildProcess;let cid:string;let hid:string;let caseNo:string;let docId:string;let factId:string;let source:any;
test.describe.configure({mode:'serial'});
test.setTimeout(120000);
async function signIn(page:Page,role:string){await page.goto('/');await page.getByLabel('Email',{exact:true}).fill(role+'@lexledger.example.invalid');await page.getByLabel('Password',{exact:true}).fill(password);await page.getByRole('button',{name:'Sign in',exact:true}).click();await expect(page.getByRole('heading',{name:'Cases',exact:true})).toBeVisible();}
test.beforeAll(async({request})=>{
 await request.post('/api/auth/login',{headers,data:{email:'advocate@lexledger.example.invalid',password}});
 const lookups=await(await request.get('/api/lookups')).json();
 caseNo='PH4-BROWSER-SCANNED-'+Date.now();
 const created=await request.post('/api/cases',{headers,data:{court_id:lookups.courts[0].court_id,case_no:caseNo,case_type:'civil',filed_on:'2026-01-01'}});
 expect(created.status()).toBe(201);cid=(await created.json()).case_id;
 const advocate=lookups.people.find((p:any)=>p.role==='advocate');
 expect((await request.post('/api/cases/'+cid+'/advocates',{headers,data:{advocate_id:advocate.advocate_id,role:'lead',valid_from:'2026-01-01'}})).status()).toBe(201);
 hid=(await(await request.post('/api/cases/'+cid+'/hearings',{headers,data:{hearing_date:'2027-03-05',judge:'Fictitious scanned-order judge',next_date:'2027-04-01'}})).json()).hearing_id;
 for(const role of ['client','paralegal']){
  const person=lookups.people.find((p:any)=>p.role===role);
  await request.post('/api/cases/'+cid+'/members',{headers,data:{user_id:person.user_id,access_level:'read'}});
 }
 worker=spawn(resolve(root,'.venv/bin/python'),['-m','app.ocr_worker','--case-id',cid],{cwd:root,env:{...process.env,PYTHONPATH:resolve(root,'backend')},stdio:'ignore'});
});
test.afterAll(()=>{worker?.kill('SIGTERM');});
async function causeDate(page:Page,date:string){
 await page.getByRole('link',{name:'Deadlines & reports',exact:true}).click();
 const panel=page.locator('.panel').filter({has:page.getByRole('heading',{name:'Cause list',exact:true})});
 await expect(panel.locator('article').filter({hasText:caseNo})).toContainText(date);
}
test('real background OCR v1/v2, pending conflict, assigned advocate approval, source history and replay',async({page})=>{
 await signIn(page,'advocate');await page.getByRole('link',{name:new RegExp(caseNo)}).click();
 await page.locator('#documents > details > summary').click();
 const upload=page.getByRole('form',{name:'Upload document',exact:true});
 await upload.getByLabel('Document title',{exact:true}).fill('Image-only scanned order acceptance');
 await upload.getByLabel('Document privilege',{exact:true}).selectOption('privileged');
 await upload.getByLabel('Upload file',{exact:true}).setInputFiles(resolve(root,'data/scanned-fixtures/order-v1-eng-scanned.pdf'));
 await upload.getByRole('button',{name:'Upload document',exact:true}).click();
 await expect(page.getByRole('heading',{name:'Image-only scanned order acceptance',exact:true})).toBeVisible();
 docId=page.url().split('/').at(-1)!;const path='/cases/'+cid+'/documents/'+docId;
 await expect(page.locator('.job-states')).toContainText('completed',{timeout:60000});
 let fact=page.locator('article.fact').filter({hasText:'Hearing-date proposal'});
 await expect(fact).toContainText('12 March 2027');
 await expect(fact.locator('.date-comparison')).toContainText('2027-03-05');
 await expect(fact.locator('.date-comparison')).toContainText('2027-03-12');
 await fact.getByLabel('Review reason',{exact:true}).fill('Verified image-only Order v1, source page 1');
 await fact.getByRole('button',{name:'Approve',exact:true}).click();
 await expect(fact.locator('.badge')).toHaveText('approved');
 const first=(await(await page.request.get('/api/cases/'+cid+'/hearings/'+hid+'/history')).json()).at(-1);
 await causeDate(page,'2027-03-12');await page.goto(path);
 await page.locator('summary').filter({hasText:'Upload new version'}).click();
 const version=page.getByRole('form',{name:'Upload new version',exact:true});
 await version.getByLabel('Upload file',{exact:true}).setInputFiles(resolve(root,'data/scanned-fixtures/order-v2-eng-scanned.pdf'));
 await version.getByRole('button',{name:'Upload new version',exact:true}).click();
 await expect(page.getByRole('heading',{name:/Version 2 ·/})).toBeVisible();
 await expect(page.locator('#analysis').getByLabel('Analysis version',{exact:true})).toHaveValue('2');
 await expect(page.locator('.job-states')).toContainText('Version 2: completed',{timeout:60000});
 fact=page.locator('article.fact').filter({hasText:'Hearing-date proposal'});
 await expect(fact.locator('.date-comparison')).toContainText('2027-03-12');
 await expect(fact.locator('.date-comparison')).toContainText('2027-03-19');
 await expect(fact).toContainText('Date conflict');
 await expect(fact.getByRole('link',{name:'Open official date source',exact:true})).toHaveAttribute('href',new RegExp('/versions/1/content#page=1$'));
 await page.screenshot({path:resolve(root,'data/phase4-conflict.png'),fullPage:true});
 await page.locator('summary').filter({hasText:'Version text diff'}).click();
 await page.getByRole('button',{name:'Compare OCR text',exact:true}).click();
 await expect(page.locator('#analysis')).toContainText('Hearing-date text changed between versions.');
 await causeDate(page,'2027-03-12');await page.goto('/cases/'+cid);
 await expect(page.locator('#timeline')).toContainText('Date conflict');
 await page.goto(path);await expect(page.locator('.job-states')).toContainText('Version 2: completed');
 fact=page.locator('article.fact').filter({hasText:'Hearing-date proposal'});
 await fact.getByLabel('Review reason',{exact:true}).fill('Verified superseding scanned Order v2 page 1');
 await fact.getByRole('button',{name:'Approve',exact:true}).click();await expect(fact.locator('.badge')).toHaveText('approved');
 const analysis=await(await page.request.get('/api/documents/'+docId+'/analysis?version=2')).json();
 factId=analysis.facts.find((f:any)=>f.fact_type==='hearing').fact_id;const ids=analysis.facts.map((f:any)=>f.fact_id).sort();
 const history=await(await page.request.get('/api/cases/'+cid+'/hearings/'+hid+'/history')).json();const second=history.at(-1);
 expect(history).toHaveLength(3);
 for(const [known,number,date] of [[first.recorded_at,1,'2027-03-12'],[second.recorded_at,2,'2027-03-19']] as const){
  const response=await page.request.get('/api/hearings/'+hid+'/as-of',{params:{effective_time:second.effective_at,known_time:known}});
  expect(response.status()).toBe(200);const r=await response.json();expect(r.hearing_date).toBe(date);expect(r.version).toBe(number);expect(r.source_page).toBe(1);expect(r.doc_id).toBe(docId);expect(r.source_entry_id).toBeTruthy();
 }
 await causeDate(page,'2027-03-19');await page.goto(path);
 await expect(page.locator('.job-states')).toContainText('Version 2: completed');
 const replayResponse=page.waitForResponse(r=>r.url().endsWith('/versions/2/ocr')&&r.request().method()==='POST');
 await page.getByRole('button',{name:'Queue / replay OCR',exact:true}).click();
 expect((await replayResponse).status()).toBe(200);
 await expect.poll(async()=>{
  const state=await(await page.request.get('/api/documents/'+docId+'/analysis?version=2')).json();
  return state.jobs.find((j:any)=>j.version===2)?.state;
 },{timeout:60000}).toBe('completed');
 await expect(page.locator('.job-states')).toContainText('Version 2: completed',{timeout:10000});
 const after=await(await page.request.get('/api/documents/'+docId+'/analysis?version=2')).json();
 expect(after.facts.map((f:any)=>f.fact_id).sort()).toEqual(ids);
 const histories=await(await page.request.get('/api/cases/'+cid+'/hearings/'+hid+'/history')).json();expect(histories).toHaveLength(3);
 source={case_id:cid,case_no:caseNo,hearing_id:hid,doc_id:docId,first,second,verified_language:'eng',real_image_only_ocr:true};
 writeFileSync(resolve(root,'data/phase4-browser-demo.json'),JSON.stringify(source,null,2));
 await page.screenshot({path:resolve(root,'data/phase4-review.png'),fullPage:true});
});
test('restricted case member cannot fetch privileged excerpt or approve the source',async({page})=>{
 await signIn(page,'client');
 const analysis=await page.request.get('/api/documents/'+docId+'/analysis?version=2');expect(analysis.status()).toBe(404);
 const review=await page.request.post('/api/facts/'+factId+'/review',{headers,data:{decision:'approved',reason:'Forbidden replay',target_hearing_id:hid,expected_revision_id:source.second.revision_id}});expect(review.status()).toBe(404);
 await page.goto('/cases/'+cid+'/documents/'+docId);await expect(page.getByRole('heading',{name:'Document unavailable',exact:true})).toBeVisible();
 await page.goto('/cases/'+cid);await expect(page.locator('#timeline')).not.toContainText('Next hearing date:');
});
