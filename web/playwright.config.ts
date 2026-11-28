import { defineConfig, devices } from '@playwright/test';

// Runs against the production binary (`make build`, SPA embedded, strict CSP), not the Vite dev
// server, so the test sees what users get. DATABASE_URL must point at a disposable, migrated
// database (`make e2e` does both); its owner stands in for the server's two roles here.
const port = process.env.E2E_PORT ?? '18080';
// The test is its own sign-in proxy: the server believes this header from this machine only.
export const userHeader = 'X-E2E-User';

export default defineConfig({
  testDir: 'e2e',
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  reporter: process.env.CI ? [['list'], ['html', { open: 'never' }]] : 'list',
  use: {
    baseURL: `http://localhost:${port}`,
    extraHTTPHeaders: { [userHeader]: 'e2e' },
    trace: 'retain-on-failure',
  },
  projects: [{ name: 'chromium', use: { ...devices['Desktop Chrome'] } }],
  webServer: {
    command: '../bin/app serve',
    url: `http://localhost:${port}/readyz`,
    reuseExistingServer: false,
    timeout: 30_000,
    env: {
      LISTEN_ADDR: `127.0.0.1:${port}`,
      AUTH_MODE: 'proxy',
      AUTH_PROXY_HEADER: userHeader,
      AUTH_PROXY_CIDRS: '127.0.0.1/32,::1/128',
      LOG_LEVEL: 'warn',
      READER_DATABASE_URL: process.env.DATABASE_URL ?? '',
      WRITER_DATABASE_URL: process.env.DATABASE_URL ?? '',
    },
  },
});
