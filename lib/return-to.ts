// Someone sent here by After Credits to connect the two apps
// (app/connect/after-credits) may be signed out, or new to Venn. Google
// sign-in, the emailed link and onboarding each end at "/", so the page they
// came for waits in a cookie. lib/supabase/proxy.ts sets it, and hands them
// back when they reach "/".
//
// Only paths under /connect/ are ever kept, so this can't be used to send
// someone anywhere else.

export const RETURN_COOKIE = "venn_return";
export const RETURN_PREFIX = "/connect/";

/** The kept path if it's safe to go to, or null. */
export function returnPath(kept: string | undefined): string | null {
  const base = "http://venn.invalid";
  if (!kept || !URL.canParse(kept, base)) return null;
  const url = new URL(kept, base);
  return url.origin === base && url.pathname.startsWith(RETURN_PREFIX)
    ? url.pathname + url.search
    : null;
}
