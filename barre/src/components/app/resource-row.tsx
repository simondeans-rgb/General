'use client';

import * as React from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { ExternalLink, Download, Trash2, Users } from 'lucide-react';
import { Button, ErrorState, errorText } from '@/components/ui';
import { runAs } from '@/lib/db/client';
import { useSession } from '@/lib/auth/session';
import * as H from '@/lib/repos/hub';
import { storage, formatBytes } from '@/lib/storage';
import { cn } from '@/lib/cn';
import { EditChildren, HiddenFromFamilies } from '@/components/app/media-children';

const KIND_LABEL = { video: 'Video', audio: 'Track', document: 'Document', link: 'Link' } as const;

export const mmss = (s: number | null) => {
  if (!s) return null;
  const m = Math.floor(s / 60), r = s % 60;
  return m >= 60 ? `${Math.floor(m / 60)}h ${m % 60}m` : `${m}:${String(r).padStart(2, '0')}`;
};

type Extra = { added_by?: string | null };

/**
 * One piece of material, wherever it is listed.
 *
 * A link opens in a tab. An uploaded file is fetched through the storage
 * adapter — which reads it back under the viewer's own row level security, so
 * a blob URL is only ever minted for someone allowed to have it — and then
 * played or downloaded in place. The URL is revoked when the row unmounts.
 *
 * Media that shows children (0057) is view-only for families and students:
 * no download link, no picture-in-picture, no right-click save. That is a
 * courtesy, not a control: nothing in a browser stops a screen recording,
 * which is why the consent rule itself is enforced in the database.
 */
export function ResourceRow({ r, canManage, classId, isOffice }: {
  r: H.Resource & Extra; canManage?: boolean; classId?: string; isOffice?: boolean;
}) {
  const { session } = useSession();
  const qc = useQueryClient();
  const length = mmss(r.duration_sec);
  const isFile = !!r.storage_path;
  const family = session?.role === 'guardian' || session?.role === 'student';
  const viewOnly = family && !!r.shows_children;
  const isImage = (r.mime_type ?? '').startsWith('image/');
  const [editing, setEditing] = React.useState(false);

  const [url, setUrl] = React.useState<string | null>(null);
  const [opening, setOpening] = React.useState(false);
  const [failed, setFailed] = React.useState<string | null>(null);

  React.useEffect(() => () => { if (url) storage.release(url); }, [url]);

  // Hosted links live a minute (storage.urlLifetime). A video still playing,
  // or seeked, after that asks again: a new link, from where it was.
  const urlAt = React.useRef(0);
  const renewing = React.useRef(false);
  const stale = () => storage.urlLifetime != null && Date.now() - urlAt.current > (storage.urlLifetime - 10) * 1000;
  const renewMedia = async (e: React.SyntheticEvent<HTMLMediaElement>) => {
    const el = e.currentTarget;
    if (!r.storage_path || storage.urlLifetime == null || renewing.current) return;
    renewing.current = true;
    const at = el.currentTime, playing = !el.paused;
    try {
      const fresh = await storage.resolve(r.storage_path, session);
      if (!fresh) { setUrl(null); setFailed('That file is no longer available.'); return; }
      urlAt.current = Date.now();
      el.src = fresh;
      el.currentTime = at;
      if (playing) await el.play().catch(() => undefined);
    } catch {
      setFailed('Could not open that file.');
    } finally {
      setTimeout(() => { renewing.current = false; }, 5000);
    }
  };
  // A document link opened after its minute is up: open a window now (so it
  // is not blocked), then point it at a new link.
  const openDocument = async (e: React.MouseEvent<HTMLAnchorElement>) => {
    if (!r.storage_path || !stale()) return;
    e.preventDefault();
    const w = window.open('about:blank', '_blank');
    try {
      const fresh = await storage.resolve(r.storage_path, session);
      if (!fresh) { w?.close(); setUrl(null); setFailed('That file is no longer available.'); return; }
      urlAt.current = Date.now();
      setUrl(fresh);
      if (w) { w.opener = null; w.location.href = fresh; }
    } catch {
      w?.close();
      setFailed('Could not open that file.');
    }
  };

  const open = async () => {
    if (!r.storage_path || url) return;
    setOpening(true); setFailed(null);
    try {
      const got = await storage.resolve(r.storage_path, session);
      if (!got) throw new Error('That file is no longer available.');
      urlAt.current = Date.now();
      setUrl(got);
    } catch (e) {
      setFailed(e instanceof Error ? errorText(e) : 'Could not open that file.');
    } finally {
      setOpening(false);
    }
  };

  const remove = useMutation({
    mutationFn: async () => runAs(session, q => q(H.DELETE_RESOURCE, [r.id])),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['db'] }),
  });

  return (
    <li className="px-4 py-3.5">
      <div className="flex items-start gap-3">
        <div className="min-w-0 flex-1">
          <p className="font-semibold">{r.title}</p>
          {r.description && <p className="mt-0.5 text-[0.875rem] leading-relaxed text-ink-2">{r.description}</p>}
          <p className="mt-0.5 text-[0.8125rem] text-ink-3">
            <span className={cn('font-semibold', r.kind === 'video' || r.kind === 'audio' ? 'text-ink-2' : 'text-ink-3')}>{KIND_LABEL[r.kind] ?? r.kind}</span>
            {[r.category, r.scope_label, length, r.size_bytes != null ? formatBytes(r.size_bytes) : null, r.added_by ? `added by ${r.added_by}` : null]
              .filter(Boolean).map((t, i) => <span key={i} className="tnum"> · {t}</span>)}
          </p>
        </div>

        <div className="flex shrink-0 items-center gap-1">
          {isFile && !url && (
            <Button size="sm" onClick={open} loading={opening}>
              {r.kind === 'video' || r.kind === 'audio' ? 'Play' : 'Open'}
            </Button>
          )}
          {!isFile && r.url && (
            <Button size="sm" onClick={() => window.open(r.url!, '_blank', 'noopener,noreferrer')}>
              <ExternalLink className="size-3.5" aria-hidden /> Open
            </Button>
          )}
          {canManage && classId && (
            <Button size="sm" variant="ghost" className="size-10 p-0" aria-label={`Children in ${r.title}`}
                    onClick={() => setEditing(true)}>
              <Users className="size-4" aria-hidden />
            </Button>
          )}
          {canManage && (
            <Button size="sm" variant="ghost" className="size-10 p-0" aria-label={`Remove ${r.title}`}
                    loading={remove.isPending} onClick={() => remove.mutate()}>
              <Trash2 className="size-4" aria-hidden />
            </Button>
          )}
        </div>
      </div>

      {!family && <HiddenFromFamilies r={r} />}
      {editing && classId && (
        <EditChildren r={r} classId={classId} isOffice={!!isOffice} onClose={() => setEditing(false)} />
      )}

      {failed && <p role="alert" className="mt-2 text-[0.7812rem] text-critical">{failed}</p>}
      {remove.isError && <div className="mt-2"><ErrorState error={remove.error} /></div>}

      {url && (
        <div className="mt-3">
          {r.kind === 'video' && (
            <video src={url} controls playsInline preload="metadata" onError={renewMedia}
                   {...(viewOnly ? { controlsList: 'nodownload', disablePictureInPicture: true,
                                     onContextMenu: (e: React.MouseEvent) => e.preventDefault() } : {})}
                   className="w-full rounded-[var(--radius-md)] bg-ink" />
          )}
          {r.kind === 'audio' && (
            <audio src={url} controls className="w-full" onError={renewMedia}
                   {...(viewOnly ? { controlsList: 'nodownload', onContextMenu: (e: React.MouseEvent) => e.preventDefault() } : {})} />
          )}
          {r.kind !== 'video' && r.kind !== 'audio' && viewOnly && isImage && (
            // eslint-disable-next-line @next/next/no-img-element
            <img src={url} alt={r.title} draggable={false} onContextMenu={e => e.preventDefault()}
                 className="w-full select-none rounded-[var(--radius-md)]" />
          )}
          {r.kind !== 'video' && r.kind !== 'audio' && viewOnly && !isImage && (
            <p className="text-[0.8125rem] text-ink-3">This shows children, so it is view-only. Ask the studio if you need a copy.</p>
          )}
          {r.kind !== 'video' && r.kind !== 'audio' && !viewOnly && (
            <a href={url} download={r.file_name ?? r.title} target="_blank" rel="noopener noreferrer" onClick={openDocument}
               className="inline-flex items-center gap-2 text-sm font-medium text-accent-ink hover:underline">
              <Download className="size-4" aria-hidden />
              {r.file_name ?? 'Download'}
            </a>
          )}
        </div>
      )}
    </li>
  );
}
