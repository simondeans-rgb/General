'use client';

import * as React from 'react';
import Link from 'next/link';
import { Plus } from 'lucide-react';
import { RecordSheet } from '@/components/app/record-sheet';
import { useRows } from '@/lib/query';
import { useWrite } from '@/lib/write';
import { cardPaymentsEnabled } from '@/lib/payments/invoice-status';
import { newIdempotencyKey } from '@/lib/payments/idempotency';
import { Button, ErrorState, Field, Input, Select, Skeleton, Word, SectionHead } from '@/components/ui';
import * as B from '@/lib/repos/billing';
import { money, relativeDay, isoDate, toMinor } from '@/lib/format';

/** The word that says what happened. Colour backs it up; it never carries it alone. */
const WORD: Record<B.PaymentExceptionKind, { word: string; tone: 'critical' | 'caution' | 'ink' }> = {
  failed_card:   { word: 'Declined',      tone: 'critical' },
  disputed:      { word: 'Disputed',      tone: 'critical' },
  charged_back:  { word: 'Charged back',  tone: 'critical' },
  refund_failed: { word: 'Refund failed', tone: 'critical' },
  unmatched:     { word: 'Not matched',   tone: 'caution' },
  held_credit:   { word: 'Overpaid',      tone: 'ink' },
};

const isCard = (e: B.PaymentException) => e.source === 'card' || e.source === 'direct_debit';

/** Exceptions that are real work in this build: card ones only once cards are connected. */
export function liveExceptions(rows: B.PaymentException[] | undefined) {
  return (rows ?? []).filter(e => cardPaymentsEnabled() || !isCard(e));
}

/**
 * Payment exceptions (SW-018): money that did not go where it should — a
 * declined card, a dispute or chargeback, a refund that failed, money that
 * matched no family, real money left over as credit. Each row says what
 * happened, for whom, how much, and offers what resolves it.
 */
export function PaymentExceptions({ onOpenInvoice }: { onOpenInvoice: (id: string) => void }) {
  const rows = useRows<B.PaymentException>(['payment-exceptions'], B.PAYMENT_EXCEPTIONS);
  const [sheet, setSheet] = React.useState<null | 'record' | { match: B.PaymentException } | { resolve: B.PaymentException }>(null);
  const list = rows.data ?? [];

  return (
    <section aria-labelledby="exc-h">
      <SectionHead id="exc-h" title="Payment exceptions"
        meta={rows.data ? (list.length ? `${list.length} to sort out` : 'None') : undefined}
        action={<Button size="sm" variant="ghost" onClick={() => setSheet('record')}>
          <Plus className="size-4" aria-hidden /> Money we can’t place</Button>} />
      {rows.isLoading && <div className="space-y-3 pt-3">{[0, 1].map(i => <Skeleton key={i} className="h-14" />)}</div>}
      {rows.error != null && <div className="pt-3"><ErrorState error={rows.error} onRetry={() => rows.refetch()} /></div>}
      {rows.data && list.length === 0 && (
        <p className="py-3 text-[0.875rem] text-ink-3">Nothing to sort out: no declined cards, disputes, failed refunds or money waiting to be matched.</p>
      )}
      <ul className="divide-y divide-line">
        {list.map(e => (
          <li key={e.key} className="grid grid-cols-[minmax(0,1fr)_auto] gap-x-4 gap-y-2 py-3 sm:grid-cols-[7.5rem_minmax(0,1fr)_auto] sm:items-center">
            <span className="hidden sm:block"><Word tone={WORD[e.kind].tone}>{WORD[e.kind].word}</Word></span>
            <span className="min-w-0">
              <span className="sm:hidden"><Word tone={WORD[e.kind].tone}>{WORD[e.kind].word}</Word></span>
              <span className="block font-semibold leading-snug">
                {e.headline}{isCard(e) && !cardPaymentsEnabled() && <span className="font-normal text-ink-3"> (demo)</span>}
              </span>
              <span className="block text-[0.8125rem] text-ink-2">
                {e.family_name ?? 'No family yet'}{e.happened_at ? ` · ${relativeDay(e.happened_at)}` : ''}
              </span>
              {e.detail && <span className="block text-[0.8125rem] text-ink-3">{e.detail}</span>}
            </span>
            <span className="stat-number row-start-1 text-right text-[1.25rem] leading-none tnum sm:row-start-auto sm:col-start-3 sm:hidden">{money(e.amount_minor)}</span>
            <div className="col-span-2 flex flex-wrap items-center gap-2 sm:col-span-1 sm:col-start-3 sm:justify-end">
              <span className="stat-number mr-2 hidden text-[1.25rem] leading-none tnum sm:inline">{money(e.amount_minor)}</span>
              <Actions e={e} onOpenInvoice={onOpenInvoice} onMatch={() => setSheet({ match: e })} onResolve={() => setSheet({ resolve: e })} />
            </div>
          </li>
        ))}
      </ul>
      {sheet === 'record' && <RecordUnplacedSheet onClose={() => setSheet(null)} />}
      {sheet && typeof sheet === 'object' && 'match' in sheet && <MatchSheet e={sheet.match} onClose={() => setSheet(null)} />}
      {sheet && typeof sheet === 'object' && 'resolve' in sheet && <ResolveSheet e={sheet.resolve} onClose={() => setSheet(null)} />}
    </section>
  );
}

function Actions({ e, onOpenInvoice, onMatch, onResolve }: {
  e: B.PaymentException; onOpenInvoice: (id: string) => void; onMatch: () => void; onResolve: () => void;
}) {
  const resolve = <Button size="sm" variant="ghost" onClick={onResolve}>
    {e.kind === 'unmatched' ? 'Dismiss' : e.kind === 'held_credit' ? 'Keep as credit' : 'Mark resolved'}</Button>;
  switch (e.action) {
    case 'match':
      return <><Button size="sm" onClick={onMatch}>Match</Button>{resolve}</>;
    case 'open_invoice':
      return <>{e.invoice_id && <Button size="sm" onClick={() => onOpenInvoice(e.invoice_id!)}>Open {e.invoice_number}</Button>}{resolve}</>;
    case 'credit':
      return <>{e.family_id && <Link href={`/people?id=${e.family_id}`}><Button size="sm" tabIndex={-1}>Refund from family</Button></Link>}{resolve}</>;
    default:
      return resolve;
  }
}

/** A bank line or cash the office cannot place yet. Matched later. */
function RecordUnplacedSheet({ onClose }: { onClose: () => void }) {
  const [key] = React.useState(newIdempotencyKey);
  const [amount, setAmount] = React.useState('');
  const [method, setMethod] = React.useState('bank_transfer');
  const [on, setOn] = React.useState(isoDate(new Date()));
  const [reference, setReference] = React.useState('');
  const [note, setNote] = React.useState('');
  const minor = toMinor(amount);
  const save = useWrite(B.RECORD_UNMATCHED_HERE, { onDone: onClose, saved: () => `${money(minor)} kept to match later` });
  return (
    <RecordSheet title="Money we can’t place yet"
      subtitle="A bank transfer or cash that names no family or invoice you recognise. It waits under Payment exceptions until you match it."
      onClose={onClose} onSave={() => save.mutate([minor, method, on || null, reference.trim() || null, note.trim() || null, key])}
      saving={save.isPending} error={save.error} canSave={minor != null && minor > 0} saveLabel="Keep to match">
      <Field label="Amount" htmlFor="unp-a" required error={amount && minor == null ? 'Enter an amount like 45.00' : undefined}>
        <Input id="unp-a" inputMode="decimal" placeholder="0.00" value={amount} onChange={ev => setAmount(ev.target.value)} className="tnum" />
      </Field>
      <div className="grid grid-cols-2 gap-3">
        <Field label="How it came" htmlFor="unp-m">
          <Select id="unp-m" value={method} onChange={ev => setMethod(ev.target.value)}>
            <option value="bank_transfer">Bank transfer</option>
            <option value="cash">Cash</option>
          </Select>
        </Field>
        <Field label="Received" htmlFor="unp-d">
          <Input id="unp-d" type="date" max={isoDate(new Date())} value={on} onChange={ev => setOn(ev.target.value)} />
        </Field>
      </div>
      <Field label="Reference" htmlFor="unp-r" hint="As it appears on the bank statement.">
        <Input id="unp-r" value={reference} onChange={ev => setReference(ev.target.value)} maxLength={120} placeholder="J SMITH DANCE" />
      </Field>
      <Field label="Note" htmlFor="unp-n">
        <Input id="unp-n" value={note} onChange={ev => setNote(ev.target.value)} maxLength={200} />
      </Field>
    </RecordSheet>
  );
}

function MatchSheet({ e, onClose }: { e: B.PaymentException; onClose: () => void }) {
  const families = useRows<B.FamilyOption>(['family-options'], B.FAMILY_OPTIONS);
  const [family, setFamily] = React.useState('');
  const [invoice, setInvoice] = React.useState('');
  const invoices = useRows<{ id: string; number: string; owed_minor: string; due_on: string | null }>(
    ['family-open-invoices', family], B.FAMILY_OPEN_INVOICES, [family], { enabled: !!family });
  const chosen = invoices.data?.find(i => i.id === invoice);
  const rest = chosen ? Number(e.amount_minor) - Number(chosen.owed_minor) : 0;
  const name = families.data?.find(f => f.id === family)?.name;
  const save = useWrite(B.MATCH_UNMATCHED, { onDone: onClose, saved: () => `${money(e.amount_minor)} matched to ${name ?? 'the family'}` });
  return (
    <RecordSheet title={`Match ${money(e.amount_minor)}`} subtitle={e.detail ?? undefined}
      onClose={onClose} onSave={() => save.mutate([e.unmatched_id, family, invoice || null])}
      saving={save.isPending} error={save.error} canSave={!!family} saveLabel="Match">
      <Field label="Family" htmlFor="m-f" required>
        <Select id="m-f" value={family} onChange={ev => { setFamily(ev.target.value); setInvoice(''); }}>
          <option value="">Choose a family</option>
          {families.data?.map(f => <option key={f.id} value={f.id}>{f.name}{f.guardian ? ` · ${f.guardian}` : ''}</option>)}
        </Select>
      </Field>
      {family && (
        <Field label="Invoice" htmlFor="m-i"
          hint={chosen && rest > 0 ? `${money(rest)} more than it owes: the rest goes on their account, oldest invoice first.`
            : 'Or leave it: the money is applied to their oldest open invoices first.'}>
          <Select id="m-i" value={invoice} onChange={ev => setInvoice(ev.target.value)}>
            <option value="">Oldest open invoices first</option>
            {invoices.data?.map(i => <option key={i.id} value={i.id}>{i.number} · {money(i.owed_minor)} owed{i.due_on ? `, due ${relativeDay(i.due_on)}` : ''}</option>)}
          </Select>
        </Field>
      )}
    </RecordSheet>
  );
}

const RESOLVE_PROMPT: Record<B.PaymentExceptionKind, { title: string; hint: string; placeholder: string }> = {
  failed_card:   { title: 'Mark the declined card resolved', hint: 'It clears by itself once the invoice is paid.', placeholder: 'Paid by transfer instead' },
  disputed:      { title: 'Mark the dispute resolved', hint: 'Respond with the card provider first; say what you sent.', placeholder: 'Evidence sent: register and invoice' },
  charged_back:  { title: 'Mark the chargeback resolved', hint: 'The invoice stays owed until it is paid or credited.', placeholder: 'Family paid again by transfer' },
  refund_failed: { title: 'Mark the failed refund resolved', hint: 'Hand the money back another way first, then say how.', placeholder: 'Refunded by bank transfer on 2 Dec' },
  unmatched:     { title: 'Dismiss this money', hint: 'Only when it is not the school’s: say what happened to it.', placeholder: 'Not ours: returned to the sender' },
  held_credit:   { title: 'Keep it as credit', hint: 'It comes off their next invoices automatically.', placeholder: 'Kept for the spring term' },
};

function ResolveSheet({ e, onClose }: { e: B.PaymentException; onClose: () => void }) {
  const p = RESOLVE_PROMPT[e.kind];
  const [note, setNote] = React.useState('');
  const save = useWrite(B.RESOLVE_EXCEPTION_HERE, { onDone: onClose, saved: () => 'Resolved, and noted in the history' });
  return (
    <RecordSheet title={p.title} subtitle={`${e.headline} · ${money(e.amount_minor)}${e.family_name ? ` · ${e.family_name}` : ''}`}
      onClose={onClose} onSave={() => save.mutate([e.key, note.trim()])} saving={save.isPending} error={save.error}
      canSave={note.trim().length >= 3} saveLabel={e.kind === 'unmatched' ? 'Dismiss' : e.kind === 'held_credit' ? 'Keep as credit' : 'Mark resolved'}>
      <Field label="What was done" htmlFor="res-n" required hint={p.hint}>
        <Input id="res-n" value={note} onChange={ev => setNote(ev.target.value)} maxLength={300} placeholder={p.placeholder} />
      </Field>
    </RecordSheet>
  );
}

/** For Today: one line, when there is real work. */
export function exceptionsSummary(rows: B.PaymentException[]) {
  const by = (k: B.PaymentExceptionKind) => rows.filter(e => e.kind === k).length;
  const parts = [
    [by('failed_card'), 'declined'], [by('disputed') + by('charged_back'), 'disputed'],
    [by('refund_failed'), 'refund failed'], [by('unmatched'), 'not matched'], [by('held_credit'), 'overpaid'],
  ].filter(([n]) => (n as number) > 0).map(([n, w]) => `${n} ${w}`);
  const total = rows.reduce((s, e) => s + Number(e.amount_minor), 0);
  return `${money(total)} · ${parts.join(' · ')}`;
}

