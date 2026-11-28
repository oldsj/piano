import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { errorMessage, type Me, type Note } from '../api/client';

// The router is mocked: these tests cover what the pages show, not navigation.
vi.mock('@tanstack/react-router', () => ({ useNavigate: () => vi.fn() }));
const { NotesPage } = await import('./notes');
const { LoginPage } = await import('./login');

const note: Note = {
  id: '0198c0de-0000-7000-8000-000000000001',
  owner: 'ada',
  title: 'Groceries',
  body: 'eggs',
  createdAt: '2026-01-02T03:04:05Z',
  updatedAt: '2026-01-02T03:04:05Z',
};

/** Answers /api/me and /api/notes as the server would for this caller. */
function serve(me: Me) {
  const fetchMock = vi.fn((req: Request) => {
    const body = new URL(req.url).pathname === '/api/me' ? me : { items: [note] };
    return Promise.resolve(new Response(JSON.stringify(body), { status: 200, headers: { 'Content-Type': 'application/json' } }));
  });
  vi.stubGlobal('fetch', fetchMock);
  return fetchMock;
}

function renderPage(page: React.ReactNode) {
  const qc = new QueryClient({ defaultOptions: { queries: { retry: false }, mutations: { retry: false } } });
  render(<QueryClientProvider client={qc}>{page}</QueryClientProvider>);
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('NotesPage', () => {
  it('lets a caller who may write add, edit and delete, and says who wrote a note', async () => {
    serve({ signedIn: true, name: 'ada', kind: 'proxy', write: true });
    renderPage(<NotesPage />);
    expect(await screen.findByRole('heading', { name: 'Groceries' })).toBeInTheDocument();
    expect(screen.getByText('Written by ada')).toBeInTheDocument();
    expect(await screen.findByRole('form', { name: 'New note' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Edit' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Delete' })).toBeInTheDocument();
    // A sign-in proxy signs people out, not this app.
    expect(screen.queryByRole('button', { name: 'Sign out' })).not.toBeInTheDocument();
  });

  it('shows a caller who may only read the notes and no way to change them', async () => {
    serve({ signedIn: true, name: 'anonymous', kind: 'none', write: false });
    renderPage(<NotesPage />);
    expect(await screen.findByRole('heading', { name: 'Groceries' })).toBeInTheDocument();
    expect(screen.getByText('You can read these notes, not change them.')).toBeInTheDocument();
    expect(screen.queryByRole('form', { name: 'New note' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Edit' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Delete' })).not.toBeInTheDocument();
  });

  it('offers sign-out to a browser session', async () => {
    serve({ signedIn: true, name: 'ada@example.com', kind: 'session', write: true });
    renderPage(<NotesPage />);
    expect(await screen.findByRole('button', { name: 'Sign out' })).toBeInTheDocument();
  });
});

describe('LoginPage', () => {
  it('offers the sign-in page when the server has one', async () => {
    serve({ signedIn: false, write: false, loginPath: '/auth/login' });
    renderPage(<LoginPage />);
    expect(await screen.findByRole('button', { name: 'Sign in' })).toBeInTheDocument();
  });

  it('says where to sign in when the server has no sign-in page', async () => {
    serve({ signedIn: false, write: false });
    renderPage(<LoginPage />);
    expect(await screen.findByText(/You are not signed in/)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Sign in' })).not.toBeInTheDocument();
  });
});

describe('errorMessage', () => {
  it('falls back to a generic message', () => {
    expect(errorMessage(undefined)).toMatch(/something went wrong/i);
    expect(errorMessage({ error: { code: 'x', message: 'Nope.' } })).toBe('Nope.');
  });
});
