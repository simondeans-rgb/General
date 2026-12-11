'use client';

import * as React from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { CreditCard } from 'lucide-react';
import { useRow } from '@/lib/query';
import { Button, StatusLine } from '@/components/ui';
import * as A from '@/lib/repos/account';
import { openBillingPortal, subscribeToPlan } from '@/lib/payments/card-client';
import { dateShort } from '@/lib/format';

const LIVE = new Set(['trialing', 'active', 'past_due', 'unpaid']);
const GRACE_DAYS = 14;

/** Whether the school pays Swayvo by card now, for the owner (hosted mode, B7). */
export function useBilling(studioId?: string, enabled = true) {
  const billing = useRow<A.BillingRow>(['swayvo-billing', studioId], A.BILLING, [studioId], { enabled: !!studioId && enabled });
  const qc = useQueryClient();
  // Back from Stripe: its confirmation arrives within moments, so look again for a minute.
  React.useEffect(() => {
    if (!studioId || !enabled) return;
    const u = new URL(window.location.href);
    if (!u.searchParams.has('billing')) return;
    u.searchParams.delete('billing');
    window.history.replaceState(window.history.state, '', u.pathname + u.search + u.hash);
    const again = () => { qc.invalidateQueries({ queryKey: ['swayvo-billing'] }); qc.invalidateQueries({ queryKey: ['account'] }); };
    const t = setInterval(again, 4000);
    const stop = setTimeout(() => clearInterval(t), 60_000);
    return () => { clearInterval(t); clearTimeout(stop); };
  }, [studioId, enabled, qc]);
  const b = billing.data;
  return { billing: b, loading: billing.isLoading, live: !!b && LIVE.has(b.subscription_status ?? '') };
}

/** One line on the card subscription, and Manage billing for the owner. */
export function BillingStatus({ studioId, b, trialEndsOn }: { studioId: string; b: A.BillingRow; trialEndsOn: string | null }) {
  const [busy, setBusy] = React.useState(false);
  const [error, setError] = React.useState<string | null>(null);
  const until = b.past_due_since ? new Date(new Date(b.past_due_since).getTime() + GRACE_DAYS * 86400_000).toISOString() : null;
  const end = b.current_period_end;
  let line: { title: string; detail?: string; tone: 'positive' | 'ink' | 'critical' };
  switch (b.subscription_status) {
    case 'trialing':
      line = { title: 'Card added: no charge during the free trial', tone: 'positive',
        detail: trialEndsOn ? `The first monthly payment is taken on ${dateShort(trialEndsOn)}.` : undefined };
      break;
    case 'active':
      line = b.cancel_at_period_end && end
        ? { title: `Cancelled: the plan ends on ${dateShort(end)}`, tone: 'ink', detail: 'Nothing is deleted. Turn it back on in Manage billing before then to carry on.' }
        : { title: 'Paid by card', tone: 'positive', detail: end ? `Next payment on ${dateShort(end)}.` : undefined };
      break;
    case 'past_due': case 'unpaid':
      line = { title: 'The last payment did not go through', tone: 'critical',
        detail: b.suspended_for_billing
          ? 'The school is read-only until it is paid. Update the card in Manage billing; everything comes back straight away.'
          : `Update the card in Manage billing${until ? ` by ${dateShort(until)}` : ''}, or the school becomes read-only until it is paid. Nothing is deleted.` };
      break;
    default:
      line = { title: 'The card subscription has ended', tone: 'ink', detail: 'Choose a plan below to start paying by card again.' };
  }
  return (
    <div className="space-y-3">
      <StatusLine title={line.title} detail={line.detail} tone={line.tone} live={false} />
      {LIVE.has(b.subscription_status ?? '') && (
        <div>
          <Button variant={line.tone === 'critical' ? 'primary' : 'secondary'} loading={busy} onClick={() => {
            setBusy(true); setError(null);
            openBillingPortal(studioId).catch(e => { setBusy(false); setError((e as Error).message.replace(/^[A-Z_]+:\s*/, '')); });
          }}>
            <CreditCard className="size-4" aria-hidden /> Manage billing
          </Button>
          <p className="mt-1.5 text-[0.8125rem] text-ink-3">Card, invoices and receipts, change of plan, or cancel: on Stripe’s secure page.</p>
        </div>
      )}
      {error && <p role="alert" className="text-[0.8125rem] text-critical">{error}</p>}
    </div>
  );
}

/** Subscribe to this plan by card: Stripe Checkout. */
export function SubscribeButton({ studioId, plan, name, trialling }: { studioId: string; plan: string; name: string; trialling: boolean }) {
  const [busy, setBusy] = React.useState(false);
  const [error, setError] = React.useState<string | null>(null);
  return (
    <span className="flex flex-col items-end">
      <Button size="sm" variant="primary" loading={busy} onClick={() => {
        setBusy(true); setError(null);
        subscribeToPlan(studioId, plan).catch(e => { setBusy(false); setError((e as Error).message.replace(/^[A-Z_]+:\s*/, '')); });
      }}>
        {trialling ? `Add card for ${name}` : `Pay for ${name} by card`}
      </Button>
      {error && <span role="alert" className="mt-1 max-w-[16rem] text-right text-[0.8125rem] text-critical">{error}</span>}
    </span>
  );
}
