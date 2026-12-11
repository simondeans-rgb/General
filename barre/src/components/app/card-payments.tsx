'use client';

import * as React from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { CreditCard, ExternalLink } from 'lucide-react';
import { SettingsSection as Card, SettingsHead as CardHeader } from './progress-settings';
import { useRow } from '@/lib/query';
import { useSession } from '@/lib/auth/session';
import { Button, Skeleton, StatusLine } from '@/components/ui';
import * as B from '@/lib/repos/billing';
import { cardsPossible, connectStripe, refreshStripe } from '@/lib/payments/card-client';

const STUDIO = `select id from studio where deleted_at is null limit 1`;

/**
 * Card payments through the school's own Stripe account (B6). The school is
 * the seller: money goes to its account, Stripe's fee comes out of it, and
 * Swayvo never sees card details. Only the owner connects the account.
 */
export function CardPaymentsSettings() {
  const studio = useRow<{ id: string }>(['my-studio-id'], STUDIO);
  const sid = studio.data?.id ?? '';
  const state = useRow<B.StripeState>(['stripe-state', sid], B.STRIPE_STATE, [sid], { enabled: !!sid && cardsPossible() });
  const owner = useSession().session?.role === 'owner';
  const qc = useQueryClient();
  const [busy, setBusy] = React.useState<'start' | 'dashboard' | null>(null);
  const [error, setError] = React.useState<string | null>(null);

  // Back from Stripe's sign-up: ask Stripe where things stand now.
  React.useEffect(() => {
    if (!sid || !owner) return;
    const u = new URL(window.location.href);
    if (!u.searchParams.has('stripe')) return;
    u.searchParams.delete('stripe');
    window.history.replaceState(window.history.state, '', u.pathname + u.search + u.hash);
    refreshStripe(sid).catch(() => {}).finally(() => qc.invalidateQueries({ queryKey: ['stripe-state'] }));
  }, [sid, owner, qc]);

  const go = (action: 'start' | 'dashboard') => {
    setBusy(action); setError(null);
    connectStripe(sid, action)
      .then(() => { if (action === 'dashboard') setBusy(null); })
      .catch(e => { setBusy(null); setError((e as Error).message.replace(/^[A-Z_]+:\s*/, '')); });
  };

  const s = state.data;
  return (
    <Card>
      <CardHeader title="Card payments" subtitle="Families pay invoices by card or Apple Pay, straight into your account" />
      {!cardsPossible() ? (
        <p className="pt-3 text-[0.875rem] text-ink-2">Card payments work in the live app, not in this demo.</p>
      ) : (studio.isLoading || state.isLoading) ? (
        <div className="pt-3"><Skeleton className="h-14" /></div>
      ) : (
        <div className="space-y-3 pt-3">
          {!s && (
            <p className="text-[0.875rem] text-ink-2">
              Not set up. You open a Stripe account in your school’s name (about 10 minutes: business details and the bank account
              for payouts). Stripe takes its card fee from each payment; Swayvo takes nothing.
            </p>
          )}
          {s && !s.charges_enabled && (
            <StatusLine tone="ink" title="Finish setting up with Stripe"
              detail={s.requirements_due.length
                ? `Stripe still needs ${s.requirements_due.length} ${s.requirements_due.length === 1 ? 'detail' : 'details'} before families can pay by card.`
                : 'Stripe is checking your details. This usually takes a few minutes.'} />
          )}
          {s?.charges_enabled && (
            <StatusLine tone="positive" title="Families can pay by card"
              detail={s.payouts_enabled ? 'Payments go to your bank account on Stripe’s payout schedule.'
                : 'Payments are taken, but Stripe needs more details before paying them out to your bank.'} />
          )}
          {owner ? (
            <div className="flex flex-wrap gap-2">
              {(!s || !s.charges_enabled || !s.payouts_enabled || s.requirements_due.length > 0) && (
                <Button variant="primary" loading={busy === 'start'} onClick={() => go('start')}>
                  <CreditCard className="size-4" aria-hidden /> {s ? 'Finish setting up' : 'Take card payments'}
                </Button>
              )}
              {s?.details_submitted && (
                <Button loading={busy === 'dashboard'} onClick={() => go('dashboard')}>
                  <ExternalLink className="size-4" aria-hidden /> Open Stripe dashboard
                </Button>
              )}
            </div>
          ) : (
            <p className="text-[0.8125rem] text-ink-3">Only the studio owner can connect card payments.</p>
          )}
          {error && <p role="alert" className="text-[0.8125rem] text-critical">{error}</p>}
        </div>
      )}
    </Card>
  );
}
