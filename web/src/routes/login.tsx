import { useQuery } from '@tanstack/react-query';

import { Button, Notice } from '@app/design';

import { errorMessage, meQuery } from '../api/client';

/**
 * Shown when nobody is signed in. Signing in happens outside this app: at the identity provider
 * (the server's /auth/login starts it), or at a sign-in proxy in front of the app.
 */
export function LoginPage() {
  const me = useQuery(meQuery);
  const loginPath = me.data?.loginPath;

  return (
    <section className="mx-auto max-w-sm">
      <h1 className="mb-6 text-2xl font-semibold">Sign in</h1>
      {me.isPending && <Notice>Loading…</Notice>}
      {me.isError && <Notice tone="error">{errorMessage(me.error)}</Notice>}
      {loginPath && (
        <Button
          variant="primary"
          fullWidth
          onClick={() => {
            // A full page load, not a route change: the server redirects to the identity provider.
            window.location.assign(loginPath);
          }}
        >
          Sign in
        </Button>
      )}
      {me.data && !me.data.signedIn && !loginPath && (
        <Notice>You are not signed in. This app is reached through a sign-in page in front of it; open it from there.</Notice>
      )}
      {me.data?.signedIn && <Notice>You are signed in. Go to your notes.</Notice>}
    </section>
  );
}
