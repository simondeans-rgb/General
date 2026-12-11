/**
 * The browser's side of card payments (hosted mode only): ask the server for
 * a Stripe page and go there. The server decides who may and what is owed
 * (lib/server/payments-route.ts); the browser sends only which invoice or
 * school, and its sign-in.
 */
import { HOSTED } from '@/lib/db/mode';
import { hostedAccessToken } from '@/lib/db/client';

const SERVER_ERROR = 'Something went wrong on the server. Try again in a moment.';

/** Card payments can work here at all: the hosted app (the static demo has no server). */
export const cardsPossible = () => HOSTED;

async function post<T>(path: string, body: Record<string, unknown>): Promise<T> {
  const token = await hostedAccessToken();
  if (!token) throw new Error('SIGNED_OUT: Sign in again first.');
  const res = await fetch(`${process.env.NEXT_PUBLIC_BASE_PATH ?? ''}/api/${path}/`, {
    method: 'POST', cache: 'no-store',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` },
    body: JSON.stringify(body),
  });
  let out: T & { error?: string };
  try { out = await res.json(); } catch { throw new Error(SERVER_ERROR); }
  if (!res.ok) throw new Error(out.error ?? SERVER_ERROR);
  return out;
}

/** Stripe's payment page for what is still owed on this invoice. */
export async function payInvoiceByCard(invoice: string): Promise<void> {
  const { url } = await post<{ url: string }>('pay', { invoice });
  window.location.assign(url);
}

export type ConnectStatus = { charges: boolean; payouts: boolean; details: boolean; due: string[] };
/** The owner: Stripe's sign-up for the school (or the next step of it). */
export async function connectStripe(studio: string): Promise<void> {
  const { url } = await post<{ url: string }>('stripe/connect', { studio, action: 'start' });
  window.location.assign(url);
}
/** The school's own Stripe dashboard, signed in with the login it made at sign-up.
 *  Opened straight from the tap so phones do not block it. */
export const STRIPE_DASHBOARD = 'https://dashboard.stripe.com/';
export const refreshStripe = (studio: string) => post<ConnectStatus>('stripe/connect', { studio, action: 'refresh' });

/** The owner: Stripe Checkout to pay for a Swayvo plan by card, or Stripe's billing portal. */
export async function subscribeToPlan(studio: string, plan: string): Promise<void> {
  const { url } = await post<{ url: string }>('billing', { studio, action: 'subscribe', plan });
  window.location.assign(url);
}
export async function openBillingPortal(studio: string): Promise<void> {
  const { url } = await post<{ url: string }>('billing', { studio, action: 'portal' });
  window.location.assign(url);
}
