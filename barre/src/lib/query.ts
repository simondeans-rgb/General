'use client';

import { useQuery, type UseQueryOptions } from '@tanstack/react-query';
import { readAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import { HOSTED } from '@/lib/db/mode';

/**
 * Every read goes through here, which means every read is scoped to the signed
 * in user by the database. There is no code path that queries without a
 * session attached.
 */
export function useRows<T>(
  key: unknown[],
  sql: string,
  params: unknown[] = [],
  options?: Omit<UseQueryOptions<T[]>, 'queryKey' | 'queryFn'>,
) {
  const { session, loaded } = useSession();
  return useQuery<T[]>({
    // The chosen school is part of the key: switching school can never show the last one's rows.
    queryKey: ['db', session?.userId ?? 'anon', session?.studio ?? '', ...key],
    queryFn: () => readAs<T>(session, sql, params),
    staleTime: 15_000,
    ...options,
    // Hosted: who is asking is known only once the server has said (/api/me);
    // reading before that would ask as a signed-out visitor.
    enabled: (options?.enabled ?? true) && (!HOSTED || loaded),
  });
}

export function useRow<T>(key: unknown[], sql: string, params: unknown[] = [],
                          options?: Omit<UseQueryOptions<T[]>, 'queryKey' | 'queryFn'>) {
  const q = useRows<T>(key, sql, params, options);
  return { ...q, data: q.data?.[0] };
}
