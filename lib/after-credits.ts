// After Credits is Venn's sister app: one public chat room per film, for
// people who watched it alone. Venn only links to it, because SPEC §10 keeps
// comments out of Venn. See docs/DECISIONS.md, "Talk about it".
const AFTER_CREDITS_ORIGIN = "https://after-credits.2strangersindia.workers.dev";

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
