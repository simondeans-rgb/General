'use client';

import * as React from 'react';
import Link from 'next/link';
import { Plus } from 'lucide-react';
import { Button } from '@/components/ui';
import { cn } from '@/lib/cn';

type Icon = React.ComponentType<{ className?: string; 'aria-hidden'?: boolean }>;

/**
 * A screen's one main action, for Shell's `primary` slot: the blue button, in the
 * same place on every screen (the far right of the title row). On a phone it is
 * its icon, sized for a thumb, with its words for screen readers; from tablet
 * width up the words show too.
 */
export function PrimaryAction({ label, onClick, href, icon: I = Plus, className }: {
  label: string; onClick?: () => void; href?: string; icon?: Icon; className?: string;
}) {
  const inner = <><I className="size-4" aria-hidden /><span className="hidden sm:inline">{label}</span></>;
  const cls = cn('min-w-11 [@media(pointer:coarse)]:h-11', className);
  if (href) {
    return (
      <Link href={href} aria-label={label}
        className={cn('inline-flex h-9 items-center justify-center gap-2 rounded-[var(--radius-md)] bg-accent px-3 text-[0.8125rem] font-semibold text-on-accent hover:bg-accent-hover', cls)}>
        {inner}
      </Link>
    );
  }
  return <Button size="sm" variant="primary" aria-label={label} onClick={onClick} className={cls}>{inner}</Button>;
}
