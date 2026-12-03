/**
 * Files in hosted mode (migration 0092; lib/server/files-route.ts,
 * storage-admin.ts; lib/storage-hosted.ts): the database decides, as the
 * signed-in person, who may upload or read a file; the server signs URLs
 * with the service role only after that; Storage is a stub here.
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { beforeAll, afterAll, beforeEach, describe, expect, it } from 'vitest';
import { asUser, closeDb, commitAs, commitService, expectRejected, rebuild, USERS, STUDIO_ID, uid, NS } from './helpers';
import { handleFiles, type FilesDeps, type FilesAction } from '../src/lib/server/files-route';
import { makeStorageAdmin, validKey, type StorageAdmin } from '../src/lib/server/storage-admin';
import { resetRateLimits, forgetAccounts } from '../src/lib/server/db-route';
import { makeVerifier } from '../src/lib/server/auth';
import { serverPool } from '../src/lib/server/pool';
import { createHostedFiles } from '../src/lib/storage-hosted';
import { HOSTED_UPLOAD_MAX_BYTES, HOSTED_UPLOAD_TYPES, MEDIA_URL_TTL_SECONDS, MEDIA_URL_TTL_MAX, uploadProblem } from '../src/lib/storage-limits';
import * as H from '../src/lib/repos/hub';
import { rsaKeys, signRs, TEST_SUPABASE_URL } from './hosted-tokens';

process.env.DATABASE_URL ??= 'postgresql://postgres@localhost:5433/barre_test';

const SENIOR_TAP = uid(NS.class, 6), GRADE3 = uid(NS.class, 4);
const AMIR = uid(NS.student, 1);
const AUTH = {
  owner: '0f0f0f0f-0000-4000-8000-0000000000a1', tap: '0f0f0f0f-0000-4000-8000-0000000000a2',
  street: '0f0f0f0f-0000-4000-8000-0000000000a3', guardianA: '0f0f0f0f-0000-4000-8000-0000000000a4',
  guardianB: '0f0f0f0f-0000-4000-8000-0000000000a5', stranger: '0f0f0f0f-0000-4000-8000-0000000000a9',
};

/** Storage, in memory: what the server would ask of Supabase. */
function fakeStorage() {
  const objects = new Map<string, { size: number; mime: string }>();
  const signed: { key: string; ttl?: number; downloadAs?: string | null }[] = [];
  const removed: string[] = [];
  const s: StorageAdmin = {
    async signUpload(key) { if (!validKey(key)) throw new Error('bad key'); return `https://store.test/upload/${key}?token=u`; },
    async signDownload(key, opt = {}) { signed.push({ key, ttl: opt.ttlSeconds, downloadAs: opt.downloadAs }); return `https://store.test/sign/${key}?token=d${opt.downloadAs ? '&download=' + opt.downloadAs : ''}`; },
    async info(key) { return objects.get(key) ?? null; },
    async remove(keys) { for (const k of keys) { objects.delete(k); removed.push(k); } return keys; },
  };
  /** The browser's PUT to the signed upload URL. */
  const put = (url: string, size: number, mime: string) => {
    const key = new URL(url).pathname.replace(/^\/upload\//, '');
    objects.set(key, { size, mime });
  };
  return { s, objects, signed, removed, put };
}

let keys: Awaited<ReturnType<typeof rsaKeys>>;
let store: ReturnType<typeof fakeStorage>;
let deps: FilesDeps;
const tok = (authId: string) => signRs(keys.privateKey, keys.kid, { sub: authId });
async function call(action: FilesAction, who: string | null, body: Record<string, unknown>, d: Partial<FilesDeps> = {}) {
  const r = await handleFiles(action, { authorization: who ? `Bearer ${await tok(who)}` : null, body: JSON.stringify(body) }, { ...deps, ...d });
  return { status: r.status, json: r.json as Record<string, any> };
}

/** Material in Senior Tap, added by its teacher, optionally showing Amir. */
async function material(kind: 'video' | 'document', showsAmir: boolean, classId = SENIOR_TAP, by: string = USERS.teacherTap) {
  const [r] = await commitAs(by, H.CREATE_RESOURCE, [classId, kind, `Test ${kind}`, null, null, null, null, true, true, showsAmir, false]);
  if (showsAmir) await commitService(`insert into resource_child (studio_id, resource_id, student_id) values ($1, $2, $3)`, [STUDIO_ID, r.id, AMIR]);
  await commitAs(by, H.ASSIGN_RESOURCE_TO_CLASS, [classId, r.id]);
  return r.id as string;
}

/** The whole upload, as the browser does it. */
async function uploadAs(who: string, resource: string, type = 'video/mp4', size = 1234, stored = size) {
  const begin = await call('upload', who, { resource, name: 'routine.mp4', type, size, studio: STUDIO_ID });
  if (begin.status !== 200) return { begin };
  store.put(begin.json.url, stored, type);
  const done = await call('complete', who, { upload: begin.json.upload, studio: STUDIO_ID });
  return { begin, done };
}

beforeAll(async () => {
  await rebuild();
  keys = await rsaKeys();
  for (const [auth, user] of [[AUTH.owner, USERS.owner], [AUTH.tap, USERS.teacherTap], [AUTH.street, USERS.teacherStreet],
                              [AUTH.guardianA, USERS.guardianA], [AUTH.guardianB, USERS.guardianB]] as const) {
    await commitService(`update user_account set auth_user_id = $1 where id = $2`, [auth, user]);
  }
}, 120_000);
afterAll(async () => { await serverPool().end(); await closeDb(); });
beforeEach(() => {
  resetRateLimits(); forgetAccounts();
  store = fakeStorage();
  deps = { pool: serverPool(), verify: makeVerifier({ supabaseUrl: TEST_SUPABASE_URL, jwks: keys.jwks }), storage: store.s };
});

describe('the limits are the same everywhere', () => {
  it('the app, the database and the bucket set-up agree on size and types', async () => {
    const [row] = await commitService(`select app.upload_max_bytes()::bigint as max, app.upload_types() as types`);
    expect(Number(row.max)).toBe(HOSTED_UPLOAD_MAX_BYTES);
    expect(row.types).toEqual([...HOSTED_UPLOAD_TYPES]);
    const sql = readFileSync(join(__dirname, '../supabase/storage.sql'), 'utf8');
    expect(sql).toContain(`false, ${HOSTED_UPLOAD_MAX_BYTES},`);
    for (const t of HOSTED_UPLOAD_TYPES) expect(sql).toContain(`'${t}'`);
    expect(sql).toMatch(/as restrictive for all to anon, authenticated/);
  });
  it('the form says no before anything is sent', () => {
    expect(uploadProblem('video/mp4', 10)).toBeNull();
    expect(uploadProblem('application/x-msdownload', 10)?.code).toBe('UNSUPPORTED');
    expect(uploadProblem('video/mp4', HOSTED_UPLOAD_MAX_BYTES + 1)?.code).toBe('TOO_LARGE');
    expect(uploadProblem('video/mp4', 0)?.code).toBe('INVALID');
  });
});

describe('uploading', () => {
  it('the teacher who added the material uploads its file; the row keeps the key, not bytes', async () => {
    const id = await material('video', false);
    const { begin, done } = await uploadAs(AUTH.tap, id, 'video/mp4', 5000, 4321);
    expect(begin.status).toBe(200);
    expect(begin.json.url).toMatch(/^https:\/\/store\.test\/upload\//);
    expect(begin.json.maxBytes).toBe(HOSTED_UPLOAD_MAX_BYTES);
    expect(done!.status).toBe(200);
    const key = String(done!.json.path).replace(/^object:/, '');
    // <school>/<material>/<random uuid>.mp4 — nothing from the file name.
    expect(key).toMatch(new RegExp(`^${STUDIO_ID}/${id}/[0-9a-f-]{36}\\.mp4$`));
    const [f] = await commitService(`select object_key, bytes, size_bytes, mime_type, uploaded_by from resource_file where resource_id = $1`, [id]);
    expect(f).toMatchObject({ object_key: key, bytes: null, size_bytes: 4321, mime_type: 'video/mp4', uploaded_by: USERS.teacherTap });
    const [r] = await commitService(`select storage_path, url from resource where id = $1`, [id]);
    expect(r).toEqual({ storage_path: `object:${key}`, url: null });
    // Finishing again changes nothing and answers the same.
    expect((await call('complete', AUTH.tap, { upload: begin.json.upload })).json.path).toBe(done!.json.path);
  });

  it('keys are unguessable: two uploads never share one', async () => {
    const id = await material('document', false);
    const a = await call('upload', AUTH.tap, { resource: id, name: 'a.pdf', type: 'application/pdf', size: 10 });
    const b = await call('upload', AUTH.tap, { resource: id, name: 'a.pdf', type: 'application/pdf', size: 10 });
    expect(a.json.url).not.toBe(b.json.url);
  });

  it('only the office or whoever added the material may; nobody signed out, forged or from outside', async () => {
    const id = await material('video', false);
    const refused = async (who: string | null, status: number) => {
      const r = await call('upload', who, { resource: id, name: 'x.mp4', type: 'video/mp4', size: 10 });
      expect(r.status, `${who}`).toBe(status);
      return r.json.error as string;
    };
    expect(await refused(AUTH.street, 422)).toMatch(/^FORBIDDEN/);       // another teacher
    expect(await refused(AUTH.guardianA, 422)).toMatch(/^FORBIDDEN/);    // a parent of a child in the class
    expect(await refused(AUTH.stranger, 422)).toMatch(/^FORBIDDEN/);     // a Supabase user no school has
    expect(await refused(null, 401)).toMatch(/^SIGNED_OUT/);
    const forged = await handleFiles('upload', { authorization: 'Bearer ' + await signRs((await rsaKeys('other')).privateKey, keys.kid, { sub: AUTH.owner }),
      body: JSON.stringify({ resource: id, name: 'x.mp4', type: 'video/mp4', size: 10 }) }, deps);
    expect(forged.status).toBe(401);
    // The office may.
    expect((await uploadAs(AUTH.owner, id)).done!.status).toBe(200);
    // Nothing was recorded for the refusals.
    expect(await commitService(`select 1 from file_upload where resource_id = $1 and requested_by <> $2`, [id, USERS.owner])).toHaveLength(0);
  });

  it('type and size are enforced by the route, by the database, and against what Storage holds', async () => {
    const id = await material('video', false);
    expect((await call('upload', AUTH.tap, { resource: id, name: 'x.exe', type: 'application/x-msdownload', size: 10 })).json.error).toMatch(/^UNSUPPORTED/);
    expect((await call('upload', AUTH.tap, { resource: id, name: 'x.mp4', type: 'video/mp4', size: HOSTED_UPLOAD_MAX_BYTES + 1 })).json.error).toMatch(/^TOO_LARGE/);
    // The database refuses the same even if the route's check were skipped.
    await asUser(USERS.teacherTap, async q => {
      expect(await expectRejected(() => q(`select * from app.file_upload_begin($1, 'x.mp4', 'video/mp4', $2)`, [id, HOSTED_UPLOAD_MAX_BYTES + 1]))).toMatch(/^TOO_LARGE/);
      expect(await expectRejected(() => q(`select * from app.file_upload_begin($1, 'x.html', 'text/html', 10)`, [id]))).toMatch(/^UNSUPPORTED/);
    });
    // Announced small, stored huge: refused at the finish.
    const big = await uploadAs(AUTH.tap, id, 'video/mp4', 100, HOSTED_UPLOAD_MAX_BYTES + 5);
    expect(big.done!.json.error).toMatch(/^TOO_LARGE/);
    // Announced as a video, stored as something else: refused.
    const begin = await call('upload', AUTH.tap, { resource: id, name: 'x.mp4', type: 'video/mp4', size: 10 });
    store.put(begin.json.url, 10, 'text/html');
    expect((await call('complete', AUTH.tap, { upload: begin.json.upload })).json.error).toMatch(/^UNSUPPORTED/);
  });

  it('an upload that never arrived is not recorded, and someone else cannot finish yours', async () => {
    const id = await material('video', false);
    const begin = await call('upload', AUTH.tap, { resource: id, name: 'x.mp4', type: 'video/mp4', size: 10 });
    expect((await call('complete', AUTH.tap, { upload: begin.json.upload })).status).toBe(409);
    store.put(begin.json.url, 10, 'video/mp4');
    expect((await call('complete', AUTH.owner, { upload: begin.json.upload })).json.error).toMatch(/^NOT_FOUND/);
    expect(await commitService(`select 1 from resource_file where resource_id = $1`, [id])).toHaveLength(0);
  });

  it('a replaced file queues the old object for deletion', async () => {
    const id = await material('video', false);
    const first = String((await uploadAs(AUTH.tap, id)).done!.json.path).slice(7);
    await uploadAs(AUTH.tap, id);
    expect(await commitService(`select 1 from media_deletion where object_key = $1 and done_at is null`, [first])).toHaveLength(1);
  });

  it('without the service role key the routes refuse rather than guess', async () => {
    expect((await call('upload', AUTH.tap, { resource: uid(NS.resource, 1), name: 'x', type: 'video/mp4', size: 1 }, { storage: null })).status).toBe(503);
  });
});

describe('downloading', () => {
  let video = '', videoPath = '', doc = '', docPath = '', grade3 = '', grade3Path = '';
  beforeAll(async () => {
    store = fakeStorage();
    deps = { pool: serverPool(), verify: makeVerifier({ supabaseUrl: TEST_SUPABASE_URL, jwks: keys.jwks }), storage: store.s };
    video = await material('video', true);
    videoPath = String((await uploadAs(AUTH.tap, video)).done!.json.path);
    doc = await material('document', false);
    const d = await uploadAs(AUTH.tap, doc, 'application/pdf', 300);
    docPath = String(d.done!.json.path);
    grade3 = await material('document', false, GRADE3, USERS.owner);
    grade3Path = String((await uploadAs(AUTH.owner, grade3, 'application/pdf', 300)).done!.json.path);
  });
  const dl = (who: string | null, path: string) => call('download', who, { path, studio: STUDIO_ID });

  it('staff get a 60-second link; media plays in place, a document downloads under its name', async () => {
    const v = await dl(AUTH.tap, videoPath);
    expect(v.status).toBe(200);
    expect(v.json.expiresIn).toBe(MEDIA_URL_TTL_SECONDS);
    expect(store.signed.at(-1)).toMatchObject({ ttl: 60, downloadAs: null });
    const d = await dl(AUTH.owner, docPath);
    expect(d.status).toBe(200);
    expect(store.signed.at(-1)!.downloadAs).toBe('routine.mp4');
  });

  it('a family sees media of a child only while every named child has consent', async () => {
    await commitAs(USERS.guardianA, `select app.set_consent($1, 'video', false)`, [AMIR]);
    expect((await dl(AUTH.guardianA, videoPath)).status).toBe(404);
    expect((await dl(AUTH.guardianB, videoPath)).status).toBe(404);
    await commitAs(USERS.guardianA, `select app.set_consent($1, 'video', true)`, [AMIR]);
    expect((await dl(AUTH.guardianA, videoPath)).status).toBe(200);
    // Withdrawn: the next link is refused at once.
    await commitAs(USERS.guardianA, `select app.set_consent($1, 'video', false)`, [AMIR]);
    expect((await dl(AUTH.guardianA, videoPath)).status).toBe(404);
  });

  it('nobody outside the class: another teacher, another family, a stranger, nobody signed out', async () => {
    expect((await dl(AUTH.street, videoPath)).status).toBe(404);
    expect((await dl(AUTH.guardianB, grade3Path)).status).toBe(404);   // no Adeyemi child in Grade 3
    expect((await dl(AUTH.guardianA, grade3Path)).status).toBe(200);   // Nia is
    expect((await dl(AUTH.stranger, docPath)).status).toBe(404);
    expect((await dl(null, docPath)).status).toBe(401);
  });

  it('only keys the database made, and nothing for retired material', async () => {
    expect((await dl(AUTH.owner, 'object:../../etc/passwd')).status).toBe(400);
    expect((await dl(AUTH.owner, `object:${STUDIO_ID}/${doc}/00000000-0000-4000-8000-000000000000.pdf`)).status).toBe(404);
    expect((await dl(AUTH.owner, 'local:abc')).status).toBe(400);
    await commitAs(USERS.teacherTap, H.DELETE_RESOURCE, [doc]);
    expect((await dl(AUTH.owner, docPath)).status).toBe(404);
  });
});

describe('the clean-up queue', () => {
  it('uploads never finished lapse into the queue, are handed out once, and stay done', async () => {
    const id = await material('video', false);
    const begin = await call('upload', AUTH.tap, { resource: id, name: 'x.mp4', type: 'video/mp4', size: 10 });
    const key = new URL(begin.json.url).pathname.replace(/^\/upload\//, '');
    await commitService(`update file_upload set expires_at = now() - interval '1 minute' where id = $1`, [begin.json.upload]);
    store.put(begin.json.url, 10, 'video/mp4');
    expect((await call('complete', AUTH.tap, { upload: begin.json.upload })).json.error).toMatch(/^EXPIRED/);
    const claim = () => commitService(`select id, object_key from app.claim_media_deletions(1000)`);
    const first = await claim();
    const mine = first.filter((r: any) => r.object_key === key);
    expect(mine).toHaveLength(1);
    expect((await claim()).filter((r: any) => r.object_key === key)).toHaveLength(0);   // leased for ten minutes
    await commitService(`select app.media_deleted($1::uuid[])`, [[mine[0].id]]);
    await commitService(`update media_deletion set attempted_at = now() - interval '1 hour' where id = $1`, [mine[0].id]);
    expect((await claim()).filter((r: any) => r.object_key === key)).toHaveLength(0);   // done stays done
  });

  it('signed-in people cannot touch the queue or the pending uploads', async () => {
    await asUser(USERS.owner, async q => {
      await expectRejected(() => q(`select * from app.claim_media_deletions(10)`));
      await expectRejected(() => q(`select app.media_deleted(array[gen_random_uuid()])`));
      await expectRejected(() => q(`select * from file_upload`));
      await expectRejected(() => q(`select app.upload_max_bytes()`));
    });
  });
});

describe('the Storage client the server uses', () => {
  const calls: { url: string; init: RequestInit }[] = [];
  const reply = (json: unknown, status = 200) => (async (url: string, init: RequestInit) => {
    calls.push({ url, init }); return new Response(JSON.stringify(json), { status });
  }) as unknown as typeof fetch;
  const KEY = `${STUDIO_ID}/${uid(NS.resource, 1)}/0b7c2c8e-0000-4000-8000-000000000001.mp4`;
  const admin = (f: typeof fetch) => makeStorageAdmin({ url: 'https://p.example.co/', serviceKey: 'service-key', bucket: 'media', fetch: f });

  it('signs reads for a minute by default and never longer than five, with the service key', async () => {
    calls.length = 0;
    const a = admin(reply({ signedURL: `/object/sign/media/${KEY}?token=abc` }));
    expect(await a.signDownload(KEY)).toBe(`https://p.example.co/storage/v1/object/sign/media/${KEY}?token=abc`);
    expect(JSON.parse(String(calls[0]!.init.body)).expiresIn).toBe(60);
    expect((calls[0]!.init.headers as Record<string, string>).authorization).toBe('Bearer service-key');
    await a.signDownload(KEY, { ttlSeconds: 86_400 });
    expect(JSON.parse(String(calls[1]!.init.body)).expiresIn).toBe(MEDIA_URL_TTL_MAX);
    expect(await a.signDownload(KEY, { downloadAs: 'Plan.pdf' })).toMatch(/&download=Plan\.pdf$/);
  });

  it('refuses a public URL, and any key the database did not make', async () => {
    expect(await admin(reply({ signedURL: `/object/public/media/${KEY}` })).signDownload(KEY)).toBeNull();
    await expect(admin(reply({})).signDownload('../secrets')).rejects.toThrow();
    await expect(admin(reply({})).signUpload('school/x.mp4')).rejects.toThrow();
  });

  it('signs uploads, reads what Storage holds, deletes in one call', async () => {
    calls.length = 0;
    expect(await admin(reply({ url: `/object/upload/sign/media/${KEY}?token=up` })).signUpload(KEY))
      .toBe(`https://p.example.co/storage/v1/object/upload/sign/media/${KEY}?token=up`);
    expect(await admin(reply({ size: 99, content_type: 'video/mp4' })).info(KEY)).toEqual({ size: 99, mime: 'video/mp4' });
    expect(await admin(reply({ metadata: { size: 7, mimetype: 'video/mp4' } })).info(KEY)).toEqual({ size: 7, mime: 'video/mp4' });
    expect(await admin(reply({ error: 'not found' }, 404)).info(KEY)).toBeNull();
    calls.length = 0;
    expect(await admin(reply([])).remove([KEY, 'bad'])).toEqual([KEY]);
    expect(calls[0]!.init.method).toBe('DELETE');
    expect(JSON.parse(String(calls[0]!.init.body))).toEqual({ prefixes: [KEY] });
  });
});

describe('the browser side', () => {
  it('uploads in three steps and never sends a file the rules refuse', async () => {
    const seen: string[] = [];
    const f = (async (url: string, init: RequestInit) => {
      seen.push(`${url} ${JSON.parse(String(init.body)).type ?? ''}`.trim());
      if (url.endsWith('/upload/')) return new Response(JSON.stringify({ upload: 'u1', url: 'https://store/put?token=t' }));
      if (url.endsWith('/complete/')) return new Response(JSON.stringify({ path: 'object:k' }));
      return new Response(JSON.stringify({ error: 'NOT_FOUND: gone' }), { status: 404 });
    }) as unknown as typeof fetch;
    const puts: string[] = [];
    const files = createHostedFiles({ base: '/b', token: async () => 'tok', fetch: f, put: async (url, _f, mime) => { puts.push(`${url} ${mime}`); } });
    const file = new File([new Uint8Array(10)], 'a.mp4', { type: 'video/mp4' });
    expect(await files.upload(file, 'video/mp4', 'r', 's')).toBe('object:k');
    expect(seen).toEqual(['/b/api/files/upload/ video/mp4', '/b/api/files/complete/']);
    expect(puts).toEqual(['https://store/put?token=t video/mp4']);
    await expect(files.upload(new File([new Uint8Array(1)], 'a.exe'), 'application/x-msdownload', 'r', 's')).rejects.toThrow(/^UNSUPPORTED/);
    expect(seen).toHaveLength(2);
    expect(await files.sign('object:k', null)).toBeNull();
    expect(await files.sign('local:k', null)).toBeNull();
  });
});
