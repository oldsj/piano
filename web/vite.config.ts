import tailwindcss from '@tailwindcss/vite';
import react from '@vitejs/plugin-react';
import { defineConfig } from 'vitest/config';

// In development Vite serves the app on :5173 and forwards /api, /auth and /mcp to the Go server, so the
// browser sees one origin, as in production where the Go binary serves both.
const api = `http://127.0.0.1:${process.env.API_PORT ?? '8080'}`;
// Development's stand-in for a sign-in proxy: .env.example runs the server with AUTH_MODE=proxy,
// believing this header from this machine only. DEV_USER=someone-else to be another person.
const devUser = { 'X-Dev-User': process.env.DEV_USER ?? 'dev' };

export default defineConfig({
  plugins: [react(), tailwindcss()],
  server: {
    port: 5173,
    strictPort: true,
    proxy: {
      '/api': { target: api, headers: devUser },
      '/auth': { target: api, headers: devUser },
      '/mcp': { target: api },
    },
  },
  build: {
    // No inline scripts or styles, so the strict CSP holds; no source maps shipped.
    assetsInlineLimit: 0,
    sourcemap: false,
  },
  test: {
    environment: 'jsdom',
    setupFiles: ['src/test/setup.ts'],
    include: ['src/**/*.test.{ts,tsx}', 'design/src/**/*.test.{ts,tsx}'],
  },
});
