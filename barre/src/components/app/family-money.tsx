'use client';

import * as React from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import * as B from '@/lib/repos/billing';

let asked = '';

/**
 * Invoices due within three days are mentioned in the bell once (UR-23).
 * A server deployment runs this on its schedule as well; here it runs when a
 * family opens the app, once per sign-in, and never blocks the screen.
 */
export function useDueReminders() {
  const { session } = useSession();
  const qc = useQueryClient();
  React.useEffect(() => {
    if (!session || session.role !== 'guardian' || asked === session.userId) return;
    asked = session.userId;
    runAs(session, q => q<{ n: number }>(B.NOTIFY_DUE))
      .then(r => { if (r[0]?.n) qc.invalidateQueries({ queryKey: ['db'] }); })
      .catch(() => undefined);
  }, [session, qc]);
}

/**
 * The school can see a parent has looked at an invoice (0095): Payments
 * calls this with the invoices it is showing in full. Only a parent's own
 * issued invoices count (the server decides); it never blocks the screen.
 */
const seenSent = new Set<string>();
export function useMarkSeen(ids: string[]) {
  const { session } = useSession();
  const key = ids.slice().sort().join(',');
  React.useEffect(() => {
    if (!session || session.role !== 'guardian' || !key) return;
    const fresh = key.split(',').filter(id => !seenSent.has(`${session.userId}:${id}`));
    if (!fresh.length) return;
    fresh.forEach(id => seenSent.add(`${session.userId}:${id}`));
    runAs(session, q => q(B.MARK_INVOICES_SEEN, [fresh])).catch(() => undefined);
  }, [session, key]);
}
