/**
 * The browser side of hosted sign-in, as pure functions: signing out after a
 * time without activity, where a shared device keeps its sign-in, reading
 * the link a sign-in email opens, and the sentences people read when
 * Supabase Auth says no (including "too many requests").
 */
import { describe, expect, it } from 'vitest';
import { ActivityClock, idleLimitMs, officeIdleMinutes, spell, TOUCH_EVERY_MS, LAST_ACTIVE_KEY } from '../src/lib/auth/idle';
import { deviceStorage, memoryKV, SHARED_FLAG, SHARED_PENDING } from '../src/lib/auth/device-storage';
import { afterConfirm, parseConfirm, safeNext } from '../src/lib/auth/confirm-url';
import { authMessage, passwordProblem, waitSeconds, MIN_PASSWORD } from '../src/lib/auth/messages';

const MIN = 60_000;

describe('inactivity limits', () => {
  it('a shared device: 30 minutes, whoever it is', () => {
    expect(idleLimitMs({ shared: true, role: 'guardian' })).toBe(30 * MIN);
    expect(idleLimitMs({ shared: true, role: 'owner' })).toBe(30 * MIN);
  });
  it('office roles: 8 hours by default, or as configured', () => {
    for (const role of ['owner', 'admin']) expect(idleLimitMs({ shared: false, role })).toBe(8 * 60 * MIN);
    expect(idleLimitMs({ shared: false, role: 'admin', platform: true })).toBe(8 * 60 * MIN);
    expect(idleLimitMs({ shared: false, role: 'owner', officeMinutes: 90 })).toBe(90 * MIN);
  });
  it('families, students and teachers on their own device: no limit here', () => {
    for (const role of ['guardian', 'student', 'teacher', null]) expect(idleLimitMs({ shared: false, role })).toBeNull();
  });
  it('the configured office time is read safely', () => {
    expect(officeIdleMinutes(undefined)).toBe(480);
    expect(officeIdleMinutes('')).toBe(480);
    expect(officeIdleMinutes('abc')).toBe(480);
    expect(officeIdleMinutes('-3')).toBe(480);
    expect(officeIdleMinutes('1')).toBe(5);
    expect(officeIdleMinutes('120')).toBe(120);
    expect(officeIdleMinutes('999999')).toBe(7 * 24 * 60);
  });
  it('spells the time for people', () => {
    expect(spell(30 * MIN)).toBe('30 minutes');
    expect(spell(8 * 60 * MIN)).toBe('8 hours');
    expect(spell(61 * MIN)).toBe('1 hour 1 minute');
  });
});

describe('the activity clock', () => {
  const t0 = Date.UTC(2026, 11, 3, 9, 0);
  it('no record yet counts as active now, and is written', () => {
    const kv = memoryKV();
    const clock = new ActivityClock(() => kv);
    expect(clock.check(t0, 30 * MIN)).toEqual({ expired: false, remainingMs: 30 * MIN });
    expect(kv.getItem(LAST_ACTIVE_KEY)).toBe(String(t0));
  });
  it('expires exactly at the limit, and activity pushes it back', () => {
    const kv = memoryKV();
    const clock = new ActivityClock(() => kv);
    clock.touch(t0, true);
    expect(clock.check(t0 + 29 * MIN, 30 * MIN).expired).toBe(false);
    expect(clock.check(t0 + 30 * MIN, 30 * MIN)).toEqual({ expired: true, remainingMs: 0 });
    clock.touch(t0 + 20 * MIN);
    expect(clock.check(t0 + 45 * MIN, 30 * MIN)).toEqual({ expired: false, remainingMs: 5 * MIN });
  });
  it('writes at most every few seconds unless forced', () => {
    const kv = memoryKV();
    const clock = new ActivityClock(() => kv);
    clock.touch(t0);
    clock.touch(t0 + TOUCH_EVERY_MS - 1);
    expect(clock.last()).toBe(t0);
    clock.touch(t0 + TOUCH_EVERY_MS);
    expect(clock.last()).toBe(t0 + TOUCH_EVERY_MS);
  });
  it('another tab’s activity counts (the same record)', () => {
    const kv = memoryKV();
    new ActivityClock(() => kv).touch(t0 + 10 * MIN, true);
    expect(new ActivityClock(() => kv).check(t0 + 35 * MIN, 30 * MIN).expired).toBe(false);
  });
  it('a browser reopened the next morning is past the office limit at once', () => {
    const kv = memoryKV();
    new ActivityClock(() => kv).touch(t0, true);
    expect(new ActivityClock(() => kv).check(t0 + 16 * 60 * MIN, 8 * 60 * MIN).expired).toBe(true);
  });
  it('no limit never expires; clearing forgets; storage that throws is survived', () => {
    const kv = memoryKV();
    const clock = new ActivityClock(() => kv);
    expect(clock.check(t0, null)).toEqual({ expired: false, remainingMs: null });
    clock.touch(t0, true); clock.clear();
    expect(clock.last()).toBeNull();
    const broken = new ActivityClock(() => { throw new Error('denied'); });
    expect(broken.last()).toBeNull();
    expect(() => broken.touch(t0, true)).not.toThrow();
  });
});

describe('where the sign-in is kept', () => {
  const KEY = 'sb-test-auth-token';
  it('normally in localStorage', () => {
    const local = memoryKV(), session = memoryKV();
    const s = deviceStorage(() => local, () => session);
    s.setItem(KEY, 'tokens');
    expect(local.getItem(KEY)).toBe('tokens');
    expect(session.getItem(KEY)).toBeNull();
    expect(s.getItem(KEY)).toBe('tokens');
  });
  it('on a shared device in sessionStorage, so closing the browser signs out', () => {
    const local = memoryKV(), session = memoryKV();
    const s = deviceStorage(() => local, () => session);
    s.setShared(true);
    s.setItem(KEY, 'tokens');
    expect(session.getItem(KEY)).toBe('tokens');
    expect(local.getItem(KEY)).toBeNull();
    // The browser closes: sessionStorage is gone, and with it the sign-in.
    const after = deviceStorage(() => local, () => memoryKV());
    expect(after.getItem(KEY)).toBeNull();
    expect(after.shared()).toBe(false);
  });
  it('choosing shared moves a sign-in already kept, and back', () => {
    const local = memoryKV(), session = memoryKV();
    const s = deviceStorage(() => local, () => session);
    s.setItem(KEY, 'tokens');
    s.setShared(true, [KEY]);
    expect(local.getItem(KEY)).toBeNull();
    expect(session.getItem(KEY)).toBe('tokens');
    s.setShared(false, [KEY]);
    expect(local.getItem(KEY)).toBe('tokens');
    expect(session.getItem(KEY)).toBeNull();
  });
  it('the PKCE code verifier always stays in localStorage (the email link opens a new tab)', () => {
    const local = memoryKV(), session = memoryKV();
    const s = deviceStorage(() => local, () => session);
    s.setShared(true);
    s.setItem(`${KEY}-code-verifier`, 'v');
    expect(local.getItem(`${KEY}-code-verifier`)).toBe('v');
  });
  it('removing clears both places', () => {
    const local = memoryKV(), session = memoryKV();
    local.setItem(KEY, 'a'); session.setItem(KEY, 'b');
    deviceStorage(() => local, () => session).removeItem(KEY);
    expect(local.getItem(KEY)).toBeNull();
    expect(session.getItem(KEY)).toBeNull();
  });
  it('“shared” travels with an emailed link to the tab it opens, briefly and once', () => {
    const now = Date.UTC(2026, 11, 3, 9, 0);
    const local = memoryKV();
    deviceStorage(() => local, () => memoryKV()).markPending(true, now);
    const newTab = memoryKV();
    const s = deviceStorage(() => local, () => newTab);
    expect(s.adoptPending(now + 5 * MIN)).toBe(true);
    expect(newTab.getItem(SHARED_FLAG)).toBe('1');
    expect(local.getItem(SHARED_PENDING)).toBeNull();
    expect(deviceStorage(() => local, () => memoryKV()).adoptPending(now + 6 * MIN)).toBe(false);
    // Too old: not taken up.
    deviceStorage(() => local, () => memoryKV()).markPending(true, now);
    expect(deviceStorage(() => local, () => memoryKV()).adoptPending(now + 3 * 60 * MIN)).toBe(false);
  });
  it('storage the browser refuses is survived', () => {
    const s = deviceStorage(() => { throw new Error('denied'); }, () => null);
    expect(s.getItem('k')).toBeNull();
    expect(() => s.setItem('k', 'v')).not.toThrow();
    expect(s.shared()).toBe(false);
  });
});

describe('the link a sign-in email opens', () => {
  const at = (path: string) => `https://staging.example.com${path}`;
  it('Swayvo’s templates: the token in the fragment', () => {
    expect(parseConfirm(at('/auth/confirm/?next=%2Finvite%2F%3Ftoken%3Dabc#token_hash=pkce_0123456789abcdef&type=invite')))
      .toEqual({ kind: 'token', tokenHash: 'pkce_0123456789abcdef', type: 'invite', next: '/invite/?token=abc' });
    expect(parseConfirm(at('/auth/confirm/?next=%2Freset%2F#token_hash=0123456789abcdef&type=recovery')))
      .toMatchObject({ kind: 'token', type: 'recovery', next: '/reset/' });
  });
  it('an unknown type is treated as an email sign-in', () => {
    expect(parseConfirm(at('/auth/confirm/#token_hash=0123456789abcdef&type=sudo'))).toMatchObject({ type: 'email', next: '/signin/' });
  });
  it('the Site URL fallback (no next) still works', () => {
    expect(parseConfirm(at('/#token_hash=0123456789abcdef&type=magiclink'))).toMatchObject({ kind: 'token', next: '/signin/' });
  });
  it('Supabase’s default templates: a PKCE code, or tokens for an invitation', () => {
    expect(parseConfirm(at('/auth/confirm/?next=%2Ffamily%2F&code=abc'))).toEqual({ kind: 'code', next: '/family/' });
    expect(parseConfirm(at('/auth/confirm/#access_token=a&refresh_token=r&expires_in=3600&type=invite')))
      .toMatchObject({ kind: 'session', accessToken: 'a', refreshToken: 'r', type: 'invite' });
  });
  it('an expired link says so, wherever Supabase put the error', () => {
    expect(parseConfirm(at('/auth/confirm/?next=%2Finvite%2F%3Ftoken%3Dx&error=access_denied&error_code=otp_expired&error_description=Email+link+is+invalid+or+has+expired')))
      .toEqual({ kind: 'error', code: 'otp_expired', description: 'Email link is invalid or has expired', next: '/invite/?token=x' });
    expect(parseConfirm(at('/auth/confirm/#error=access_denied&error_code=otp_expired'))).toMatchObject({ kind: 'error', code: 'otp_expired' });
  });
  it('next never leaves the app', () => {
    for (const bad of ['https://evil.example', '//evil.example/x', '/\\evil.example', 'javascript:alert(1)', '/ok\nx'])
      expect(safeNext(bad)).toBe('/signin/');
    expect(safeNext('/family/?a=1')).toBe('/family/?a=1');
    expect(parseConfirm(at('/auth/confirm/?next=https%3A%2F%2Fevil.example#token_hash=0123456789abcdef&type=email')).next).toBe('/signin/');
  });
  it('a password reset always goes on to choosing the new password', () => {
    expect(afterConfirm({ type: 'recovery', next: '/family/' })).toBe('/reset/');
    expect(afterConfirm({ type: 'invite', next: '/invite/?token=x' })).toBe('/invite/?token=x');
  });
});

describe('what people read when Supabase says no', () => {
  it('too many requests: kind, and says when to try again', () => {
    expect(authMessage({ status: 429, code: 'over_request_rate_limit' })).toMatch(/wait a few minutes/);
    expect(authMessage({ status: 429, code: 'over_email_send_rate_limit', message: 'For security purposes, you can only request this after 37 seconds.' }))
      .toMatch(/in 37 seconds/);
    expect(authMessage({ status: 429, code: 'over_email_send_rate_limit', message: 'Email rate limit exceeded' })).toMatch(/last hour/);
    expect(authMessage({ status: 429 })).toMatch(/Too many tries/);
    expect(waitSeconds('after 1 second')).toBe(1);
  });
  it('wrong password, unconfirmed email, expired link or code', () => {
    expect(authMessage({ code: 'invalid_credentials', status: 400 })).toMatch(/do not match.*Forgot your password/);
    expect(authMessage({ code: 'email_not_confirmed' })).toMatch(/sign-in link/);
    expect(authMessage({ code: 'otp_expired' }, 'confirm')).toMatch(/expired or has already been used/);
    expect(authMessage({ code: 'otp_expired' }, 'code')).toMatch(/code is not right/);
  });
  it('a weak password says why', () => {
    expect(authMessage({ code: 'weak_password', reasons: ['length'] })).toMatch(new RegExp(`at least ${MIN_PASSWORD}`));
    expect(authMessage({ code: 'weak_password', reasons: ['pwned'] })).toMatch(/data breach/);
    expect(authMessage({ code: 'weak_password', reasons: ['characters'] })).toMatch(/letters, numbers and symbols/);
    expect(authMessage({ code: 'same_password' })).toMatch(/password you have now/);
  });
  it('no connection, a server problem, and anything else', () => {
    expect(authMessage({ name: 'AuthRetryableFetchError', status: 0, message: 'Failed to fetch' })).toMatch(/could not be reached/);
    expect(authMessage({ status: 503 })).toMatch(/trouble just now/);
    expect(authMessage({ status: 400, message: 'Some developer sentence' })).not.toMatch(/developer/);
    expect(authMessage(null)).toBeNull();
  });
  it('a password is checked before it is sent', () => {
    expect(passwordProblem('short')).toMatch(/at least 10/);
    expect(passwordProblem(' padded password ')).toMatch(/spaces/);
    expect(passwordProblem('x'.repeat(73))).toMatch(/72/);
    expect(passwordProblem('a long enough phrase')).toBeNull();
  });
});
