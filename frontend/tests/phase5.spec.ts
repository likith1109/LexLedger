import {test,expect,Page} from '@playwright/test';
import {readFileSync} from 'node:fs';
const password=readFileSync('../.env','utf8').match(/^DEMO_PASSWORD=(.+)$/m)![1].trim();
async function signIn(page:Page,role:string){await page.goto('/');await page.getByLabel('Email',{exact:true}).fill(role+'@lexledger.example.invalid');await page.getByLabel('Password',{exact:true}).fill(password);await page.getByRole('button',{name:'Sign in',exact:true}).click();await expect(page.getByRole('heading',{name:'Cases',exact:true})).toBeVisible();}
test('trained semantic paraphrase, cited synthetic source and read-only CSV report',async({page})=>{
 await signIn(page,'advocate');await page.getByRole('link',{name:'Search & precedents',exact:true}).click();
 await page.getByRole('button',{name:'Search',exact:true}).click();
 await expect(page.getByRole('heading',{name:'SYNTHETIC PRECEDENT: Tenant notice protection',exact:true})).toBeVisible();
 const item=page.locator('article').filter({has:page.getByRole('heading',{name:'SYNTHETIC PRECEDENT: Tenant notice protection',exact:true})});
 await expect(item).toContainText('Version 1 · page 1');await expect(item.getByRole('link',{name:'Open cited source'})).toHaveAttribute('href',/\/versions\/1\/content#page=1$/);
 await page.getByRole('link',{name:'Deadlines & reports',exact:true}).click();
 await page.getByLabel('Report request',{exact:true}).fill('show cases');await page.getByRole('button',{name:'Run approved report',exact:true}).click();
 await expect(page.getByRole('link',{name:'Download CSV',exact:true})).toBeVisible();
 const download=page.waitForEvent('download');await page.getByRole('link',{name:'Download CSV',exact:true}).click();expect((await download).suggestedFilename()).toBe('lexledger-report.csv');
 await page.getByLabel('Report request',{exact:true}).fill('show cases; delete from cases');await page.getByRole('button',{name:'Run approved report',exact:true}).click();await expect(page.getByRole('alert')).toContainText('Unsupported intent');
});
test('client search hides privileged and unrelated titles, excerpts, citations and counts',async({page})=>{
 await signIn(page,'client');await page.getByRole('link',{name:'Search & precedents',exact:true}).click();
 await page.getByLabel('Search query',{exact:true}).fill('PRIVILEGED_TOKEN_ZX91');await page.getByLabel('Search mode',{exact:true}).selectOption('keyword');await page.getByLabel('Source corpus',{exact:true}).selectOption('all');await page.getByRole('button',{name:'Search',exact:true}).click();
 await expect(page.locator('.panel')).toContainText('0 accessible results');await expect(page.locator('.panel article')).toHaveCount(0);
 await page.getByLabel('Search query',{exact:true}).fill('UNRELATED_TOKEN_QT88');await page.getByRole('button',{name:'Search',exact:true}).click();await expect(page.locator('.panel')).toContainText('0 accessible results');await expect(page.locator('.panel article')).toHaveCount(0);
});
