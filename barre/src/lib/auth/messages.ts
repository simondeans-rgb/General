/**
 * What a person reads when Supabase Auth says no (hosted sign-in).
 *
 * Supabase answers with a code (error.code) and an English sentence written
 * for developers. People get one of these instead: plain, kind, and always
 * saying what to do next. Pure, so it is unit tested (tests/auth-client.test.ts).
 */
export type AuthErrorLike = {
  code?: string | null; status?: number | null; message?: string | null; name?: string | null;
  /** weak_password: why (length, characters, pwned). */
  reasons?: string[] | null;
};

/** Where the error happened, for the few codes whose advice differs. */
export type AuthStep = 'password' | 'link' | 'code' | 'reset' | 'new-password' | 'confirm';

/** Swayvo asks for at least this many characters (Supabase's own minimum may be lower). */
export const MIN_PASSWORD = 10;

/** "after 37 seconds" in Supabase's rate-limit sentence, if it says. */
export function waitSeconds(message?: string | null): number | null {
  const m = /after (\d+) seconds?/i.exec(message ?? '');
  return m ? Number(m[1]) : null;
}

export function authMessage(err: AuthErrorLike | null | undefined, step: AuthStep = 'password'): string | null {
  if (!err) return null;
  const code = err.code ?? '';
  const status = err.status ?? 0;
  const wait = waitSeconds(err.message);

  if (code === 'over_email_send_rate_limit' || (status === 429 && wait != null)) {
    return wait != null
      ? `We’ve only just sent you an email. Check your inbox and spam folder; you can ask for another in ${wait} seconds.`
      : 'A lot of emails have gone to this address in the last hour. Check your inbox and spam folder, or try again later.';
  }
  if (code === 'over_request_rate_limit' || status === 429) {
    return 'Too many tries in a short time. To keep your account safe, wait a few minutes and try again.';
  }
  switch (code) {
    case 'invalid_credentials':
      return 'That email and password do not match. Check them, or choose “Forgot your password?”.';
    case 'email_not_confirmed':
      return 'This email address has not been confirmed yet. Choose “Email me a sign-in link” instead.';
    case 'weak_password': {
      const r = err.reasons ?? [];
      if (r.includes('pwned')) return 'That password has appeared in a data breach on another website. Choose a different one.';
      if (r.includes('characters')) return 'Choose a password with a mix of letters, numbers and symbols.';
      return `Choose a longer password: at least ${MIN_PASSWORD} characters.`;
    }
    case 'same_password':
      return 'That is the password you have now. Choose a new one.';
    case 'otp_expired':
      return step === 'code'
        ? 'That code is not right, or it has expired. Check the latest email from us, or ask for a new one.'
        : 'This link has expired or has already been used. Ask for a new one below.';
    case 'reauthentication_not_valid':
    case 'reauth_nonce_missing':
      return 'That code is not right, or it has expired. Check the latest email from us, or ask for a new code.';
    case 'user_banned':
      return 'This sign-in has been switched off. Ask your dance school if you think that is wrong.';
    case 'signup_disabled':
    case 'otp_disabled':
    case 'user_not_found':
      return 'There is no Swayvo sign-in for this email yet. If your school has invited you, open the link in their invitation.';
    case 'email_address_not_authorized':
      return 'Swayvo cannot send email to this address yet. Ask your school to send you your invitation link directly.';
    case 'email_address_invalid':
    case 'validation_failed':
      return step === 'new-password' ? `Choose a password of at least ${MIN_PASSWORD} characters.` : 'That email address does not look right. Check it and try again.';
    case 'session_not_found':
    case 'session_expired':
    case 'refresh_token_not_found':
    case 'refresh_token_already_used':
      return 'Your sign-in has ended. Sign in again to carry on.';
    case 'flow_state_not_found':
    case 'flow_state_expired':
    case 'bad_code_verifier':
      return 'Open the link on the same phone or computer, in the same browser, that you asked for it from — or ask for a new one.';
    case 'reauthentication_needed':
      return 'For your safety, we need to check it is you. We’ve emailed you a code.';
  }
  if (err.name === 'AuthRetryableFetchError' || status === 0 && /fetch|network|load failed/i.test(err.message ?? '')) {
    return 'Swayvo could not be reached. Check your connection and try again.';
  }
  if (status >= 500) return 'Sign-in is having trouble just now. Try again in a minute.';
  return 'That did not work. Try again, and if it keeps happening, ask your dance school for help.';
}

/** A password Swayvo accepts before asking Supabase (which checks again). */
export function passwordProblem(pw: string): string | null {
  if (pw.length < MIN_PASSWORD) return `Use at least ${MIN_PASSWORD} characters. A short phrase is easy to remember and hard to guess.`;
  if (pw.length > 72) return 'Use 72 characters or fewer.';
  if (/^\s|\s$/.test(pw)) return 'Leave out spaces at the start and end.';
  return null;
}
