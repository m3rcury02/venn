// After Credits is Venn's sister app: one public chat room per film, for
// people who watched it alone. Venn links to it, because SPEC §10 keeps
// comments out of Venn, and shares ratings with it once a user connects the
// two. See docs/DECISIONS.md, "Talk about it" and "One rating, two apps".
//
// The variable is for running both apps locally. This is also the only
// address a connection code is ever sent to, so it's never read from a request.
export const AFTER_CREDITS_ORIGIN =
  process.env.AFTER_CREDITS_ORIGIN || "https://aftercreditschat.pages.dev";

// The link carries TMDB's film number and nothing else. Titles would clash
// (two films called "Leo" came out in 2023), and anything about the user
// would tie their Venn account to an app where people talk under a nickname.
//
// Null for shows, which After Credits doesn't cover, and for a film with no
// TMDB number.
export function afterCreditsUrl(externalId: string | null): string | null {
  const number = /^movie-([1-9]\d*)$/.exec(externalId ?? "")?.[1];
  return number ? `${AFTER_CREDITS_ORIGIN}/film/${number}` : null;
}
