import { expect, test } from '@playwright/test';

import { userHeader } from '../playwright.config';

test('manage notes as a signed-in person; nothing without one', async ({ page, browser }) => {
  // Any CSP violation or script error fails the test. Chrome also logs every 4xx response, and
  // a 401 is expected below (the visitor nobody vouched for).
  const problems: string[] = [];
  page.on('console', (m) => {
    if (m.type() === 'error' && !m.text().includes('status of 401')) problems.push(m.text());
  });
  page.on('pageerror', (e) => problems.push(e.message));

  const title = `Groceries ${String(Date.now())}-${String(Math.random()).slice(2, 8)}`;

  const response = await page.goto('/');
  expect(response?.headers()['content-security-policy']).toContain("script-src 'self'");
  await expect(page.getByRole('heading', { name: 'Notes' })).toBeVisible();

  const newNote = page.getByRole('form', { name: 'New note' });
  await newNote.getByLabel('Title').fill(title);
  await newNote.getByLabel('Body').fill('eggs\nflour');
  await newNote.getByRole('button', { name: 'Add note' }).click();
  const item = page.getByRole('listitem').filter({ hasText: title });
  await expect(item.getByRole('heading', { name: title })).toBeVisible();
  await expect(item.getByText('Written by e2e')).toBeVisible();

  await item.getByRole('button', { name: 'Edit' }).click();
  const edit = page.getByRole('form', { name: `Edit ${title}` });
  await edit.getByLabel('Title').fill(`${title} (edited)`);
  await edit.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByRole('heading', { name: `${title} (edited)` })).toBeVisible();

  await page.reload();
  const edited = page.getByRole('listitem').filter({ hasText: `${title} (edited)` });
  await expect(edited).toBeVisible();

  await edited.getByRole('button', { name: 'Delete' }).click();
  await expect(edited).toHaveCount(0);

  // A visitor the sign-in proxy did not name: sent to the sign-in page, and the API refuses them.
  const stranger = await browser.newContext({ extraHTTPHeaders: { [userHeader]: '' } });
  const visitor = await stranger.newPage();
  await visitor.goto('/');
  await expect(visitor).toHaveURL(/\/login$/);
  await expect(visitor.getByText(/You are not signed in/)).toBeVisible();
  expect((await visitor.request.get('/api/notes')).status()).toBe(401);
  await stranger.close();

  expect(problems).toEqual([]);
});
