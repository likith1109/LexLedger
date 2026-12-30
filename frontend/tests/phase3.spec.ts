import { test, expect, Page } from '@playwright/test';
import { readFileSync, mkdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { createHash } from 'node:crypto';
const password = readFileSync(resolve('..','.env'),'utf8').match(/^DEMO_PASSWORD=(.+)$/m)![1].trim();
const v1 = resolve('..','data','demo-pdfs','synthetic-order-v1.pdf');
const v2 = resolve('..','data','demo-pdfs','synthetic-order-v2.pdf');
const sha = (value: Buffer) => createHash('sha256').update(value).digest('hex');
async function signIn(page:Page,role:string){
  await page.goto('/');
  await page.getByLabel('Email',{exact:true}).fill(role+'@lexledger.example.invalid');
  await page.getByLabel('Password',{exact:true}).fill(password);
  await page.getByRole('button',{name:'Sign in',exact:true}).click();
  await expect(page.getByRole('heading',{name:'Cases',exact:true})).toBeVisible();
}

test('initial filing, immutable v1/v2 bytes, custody screen and technical integrity download',async({page,context})=>{
  await signIn(page,'advocate');
  await page.getByRole('button',{name:'File case with document',exact:true}).click();
  const filing=page.getByRole('form',{name:'File case with initial document',exact:true});
  await filing.getByLabel('Case number',{exact:true}).fill('VAULT-BROWSER-'+Date.now());
  await filing.getByLabel('Document title',{exact:true}).fill('Fictitious browser evidence PDF');
  await filing.getByLabel('Document privilege',{exact:true}).selectOption('confidential');
  await filing.getByLabel('Upload file',{exact:true}).setInputFiles(v1);
  await filing.getByRole('button',{name:'File case with initial document',exact:true}).click();
  await expect(page.getByRole('heading',{name:'Fictitious browser evidence PDF',exact:true})).toBeVisible();
  await expect(page.getByRole('heading',{name:/Version 1 ·/})).toBeVisible();
  const docId=page.url().split('/').at(-1)!;
  const first=(await page.request.get('/api/documents/'+docId));
  const initial=await first.json();const custodyId=initial.versions[0].upload_custody_id;
  await page.getByRole('button',{name:'Verify Integrity',exact:true}).click();
  await expect(page.getByRole('heading',{name:'Integrity verified',exact:true})).toBeVisible();
  await page.locator('summary').filter({hasText:'Upload new version'}).click();
  const version=page.getByRole('form',{name:'Upload new version',exact:true});
  await version.getByLabel('Upload file',{exact:true}).setInputFiles(v2);
  await version.getByRole('button',{name:'Upload new version',exact:true}).click();
  await expect(page.getByRole('heading',{name:/Version 2 ·/})).toBeVisible();
  for(const [number,path] of [[1,v1],[2,v2]] as const){
    const downloadEvent=page.waitForEvent('download');
    await page.getByRole('link',{name:'Download version '+number,exact:true}).click();
    const download=await downloadEvent;const actual=readFileSync((await download.path())!);
    expect(actual).toEqual(readFileSync(path));
    expect(sha(actual)).toBe(sha(readFileSync(path)));
  }
  const popupEvent=context.waitForEvent('page');
  await page.getByRole('link',{name:'Open version 1',exact:true}).click();
  const popup=await popupEvent;
  await expect(popup).toHaveURL(new RegExp('/api/documents/'+docId+'/versions/1/content'));
  await popup.close();
  await page.getByRole('button',{name:'Verify Integrity',exact:true}).click();
  await expect(page.getByText('Version 1: Bytes match SHA-256',{exact:true})).toBeVisible();
  await expect(page.getByText('Version 2: Bytes match SHA-256',{exact:true})).toBeVisible();
  const reportEvent=page.waitForEvent('download');
  await page.getByRole('link',{name:'Download integrity report',exact:true}).click();
  const reportDownload=await reportEvent;
  const report=JSON.parse(readFileSync((await reportDownload.path())!,'utf8'));
  expect(report.ok).toBe(true);expect(report.versions).toHaveLength(2);
  expect(report.versions[0].upload_custody_id).toBe(custodyId);
  expect(report.versions[0].expected_sha256).toBe(sha(readFileSync(v1)));
  await page.getByRole('button',{name:'Load custody history',exact:true}).click();
  await expect(page.locator('tbody tr').filter({hasText:'uploaded'})).toHaveCount(2);
  await expect(page.locator('tbody')).toContainText('downloaded');
  await expect(page.locator('tbody')).toContainText('verified');
  mkdirSync(resolve('..','data'),{recursive:true});
  await page.screenshot({path:resolve('..','data','phase3-vault.png'),fullPage:true});
});

test('unrelated client and member paralegal cannot use restricted byte/report URLs',async({page,request})=>{
  const headers={'X-LexLedger-Request':'1'};
  await request.post('/api/auth/login',{headers,data:{email:'advocate@lexledger.example.invalid',password}});
  const cases=await(await request.get('/api/cases')).json();
  const target=cases.find((c:any)=>c.case_no==='PH2-2026-A');
  const response=await request.post('/api/vault/uploads/'+crypto.randomUUID(),{headers,multipart:{metadata:JSON.stringify({case_id:target.case_id,title:'Fictitious restricted browser PDF',privilege_level:'privileged'}),file:{name:'private.pdf',mimeType:'application/pdf',buffer:readFileSync(v1)}}});
  expect(response.status()).toBe(201);const d=await response.json();
  const report=await(await request.post('/api/documents/'+d.doc_id+'/verify',{headers})).json();
  for(const role of ['client','paralegal']){
    if(role==='paralegal')await page.context().clearCookies();
    await signIn(page,role);
    const content=await page.request.get('/api/documents/'+d.doc_id+'/versions/1/content?download=true');
    expect(content.status()).toBe(404);
    const forbidden=await page.goto('/api/integrity-reports/'+report.report_id);
    expect(forbidden?.status()).toBe(404);
    await page.goto('/cases/'+target.case_id+'/documents/'+d.doc_id);
    await expect(page.getByRole('heading',{name:'Document unavailable',exact:true})).toBeVisible();
    await expect(page.getByRole('alert')).toContainText('access denied');
  }
});
