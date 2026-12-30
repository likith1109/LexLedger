import { test, expect, Page } from '@playwright/test';
import { readFileSync, mkdirSync } from 'node:fs';
import { resolve } from 'node:path';

const password = readFileSync(resolve('..', '.env'), 'utf8').match(/^DEMO_PASSWORD=(.+)$/m)![1].trim();
async function signIn(page: Page, role: string) {
  await page.goto('/');
  await page.getByLabel('Email', { exact: true }).fill(role + '@lexledger.example.invalid');
  await page.getByLabel('Password', { exact: true }).fill(password);
  await page.getByRole('button', { name: 'Sign in', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Cases', exact: true })).toBeVisible();
}

test('advocate creates, edits, manages records, reschedules with history, and closes a case', async ({ page }) => {
  const failures: string[] = [];
  page.on('pageerror', error => failures.push(error.message));
  await signIn(page, 'advocate');
  await page.getByRole('button', { name: 'New case', exact: true }).click();
  const create = page.getByRole('form', { name: 'Create a case', exact: true });
  const caseNo = 'BROWSER-SYNTHETIC-' + Date.now();
  await create.getByLabel('Case number', { exact: true }).fill(caseNo);
  await create.getByLabel('Filing date').fill('2026-01-01');
  await create.getByRole('button', { name: 'Create case', exact: true }).click();
  await expect(page.getByRole('heading', { name: caseNo, exact: true })).toBeVisible();
  const update = page.getByRole('form', { name: 'Update case', exact: true });
  await update.getByLabel('Case status', { exact: true }).selectOption('active');
  await update.getByRole('button', { name: 'Save case', exact: true }).click();
  await expect(page.getByText('You can manage this case.', { exact: true })).toBeVisible();

  await page.locator('#parties > details > summary').click();
  const party = page.getByRole('form', { name: 'Add party', exact: true });
  await party.getByLabel('Party name', { exact: true }).fill('Fictitious Browser Party');
  await party.getByLabel('Email contact', { exact: true }).fill('browser@example.invalid');
  await party.getByRole('button', { name: 'Add party', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Fictitious Browser Party', exact: true })).toBeVisible();

  await page.locator('#statutes > details > summary').click();
  const statute = page.getByRole('form', { name: 'Tag statute', exact: true });
  await statute.getByLabel('Act name').fill('Fictitious Browser Act');
  await statute.getByLabel('Section', { exact: true }).fill('1');
  await statute.getByRole('button', { name: 'Add statute', exact: true }).click();
  await expect(page.getByText('Fictitious Browser Act · Section 1', { exact: true })).toBeVisible();

  await page.locator('#hearings > details > summary').click();
  const hearing = page.getByRole('form', { name: 'Schedule hearing', exact: true });
  await hearing.getByLabel('Hearing date', { exact: true }).fill('2027-03-12');
  await hearing.getByLabel('Judge', { exact: true }).fill('Fictitious Browser Judge');
  await hearing.getByLabel('Next hearing date', { exact: true }).fill('2027-04-01');
  await hearing.getByRole('button', { name: 'Schedule hearing', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Hearing · 2027-03-12', exact: true })).toBeVisible();
  await page.getByText('Reschedule hearing', { exact: true }).click();
  const reschedule = page.getByRole('form', { name: 'Manual reschedule', exact: true });
  await reschedule.getByLabel('New hearing date', { exact: true }).fill('2027-03-19');
  await reschedule.getByLabel('Reason', { exact: true }).fill('Fictitious browser manual reschedule verification');
  await reschedule.getByRole('button', { name: 'Record reschedule', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Hearing · 2027-03-19', exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'View date history', exact: true }).click();
  await expect(page.locator('.history-row')).toHaveCount(2);
  await expect(page.locator('.history-row').first()).toContainText('2027-03-12');
  await expect(page.locator('.history-row').last()).toContainText('manual');
  await expect(page.locator('.history-row').last()).toContainText('Fictitious browser manual reschedule verification');

  await page.locator('#billing > details > summary').click();
  const invoice = page.getByRole('form', { name: 'Create invoice', exact: true });
  await invoice.getByLabel('Invoice number').fill(caseNo + '-INV');
  await invoice.getByLabel('Amount (INR)').fill('1000');
  await invoice.getByRole('button', { name: 'Create draft invoice', exact: true }).click();
  await page.getByRole('button', { name: 'Issue invoice', exact: true }).click();
  await page.locator('#billing summary').filter({ hasText: 'Record payment' }).click();
  const payment = page.getByRole('form', { name: 'Record payment', exact: true });
  await payment.getByLabel('Amount (INR)').fill('400');
  await payment.getByLabel('Payment reference').fill(caseNo + '-PAY');
  await payment.getByRole('button', { name: 'Record payment', exact: true }).click();
  await expect(page.getByText('INR 1000 · partial · Balance INR 600', { exact: true })).toBeVisible();

  mkdirSync(resolve('..', 'data'), { recursive: true });
  await page.evaluate(() => window.scrollTo(0, 0));
  await page.screenshot({ path: resolve('..', 'data', 'phase2-advocate.png') });
  await update.getByLabel('Case status', { exact: true }).selectOption('closed');
  await update.getByLabel('Closure date (required to close)').fill('2026-12-01');
  await update.getByRole('button', { name: 'Save case', exact: true }).click();
  await expect(page.getByRole('form', { name: 'Update case', exact: true }).getByLabel('Case status', { exact: true })).toHaveValue('closed');
  expect(failures).toEqual([]);
});

test('unrelated client is denied a direct case URL and sees redacted permitted data', async ({ page, request }) => {
  await request.post('/api/auth/login', { headers: { 'X-LexLedger-Request': '1' }, data: { email: 'advocate@lexledger.example.invalid', password } });
  const cases = await (await request.get('/api/cases')).json();
  const target = cases.find((c: any) => c.case_no === 'PH2-2026-A');
  await signIn(page, 'client');
  await expect(page.getByRole('link', { name: /PH2-2026-A/ })).toHaveCount(0);
  const denied = page.waitForResponse(response => response.url().endsWith('/api/cases/' + target.case_id));
  await page.goto('/cases/' + target.case_id);
  expect((await denied).status()).toBe(404);
  await expect(page.getByRole('heading', { name: 'Case unavailable', exact: true })).toBeVisible();
  await expect(page.getByRole('alert')).toContainText('access denied');
  await page.getByRole('button', { name: 'Back to cases', exact: true }).click();
  await page.getByRole('link', { name: /PH2-2026-B/ }).click();
  await expect(page.locator('#parties')).toContainText('[redacted]');
  await expect(page.locator('#documents')).toContainText('Fictitious standard order B');
  await expect(page.locator('#documents')).not.toContainText('Fictitious privileged order B');
  await expect(page.getByRole('form', { name: 'Update case', exact: true })).toHaveCount(0);
  await page.setViewportSize({ width: 390, height: 844 });
  await expect(page.getByRole('heading', { name: 'PH2-2026-B', exact: true })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
});

for (const role of ['admin', 'paralegal', 'auditor']) {
  test(role + ' gets its permitted controls and reports', async ({ page }) => {
    await signIn(page, role);
    if (role === 'admin') {
      await page.getByRole('link', { name: 'Provision accounts', exact: true }).click();
      await expect(page.getByRole('form', { name: 'Provision account', exact: true })).toBeVisible();
    } else {
      await expect(page.getByRole('link', { name: 'Provision accounts', exact: true })).toHaveCount(0);
      await page.getByRole('link', { name: /PH2-2026-A/ }).click();
      await expect(page.getByRole('form', { name: 'Update case', exact: true })).toHaveCount(0);
      if (role === 'paralegal') await expect(page.locator('#tasks > details > summary')).toBeVisible();
      else await expect(page.locator('#parties')).toContainText('[redacted]');
    }
    await page.getByRole('link', { name: 'Deadlines & reports', exact: true }).click();
    await expect(page.getByRole('heading', { name: 'Cause list', exact: true })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Advocate workload', exact: true })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Deadline alerts', exact: true })).toBeVisible();
  });
}
