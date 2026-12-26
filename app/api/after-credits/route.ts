// After Credits' side of a connection. Its servers call this, never a browser.
//
//   POST   { code, verifier }                    swap a code for a token
//   GET    ?film=<TMDB number>                   the rating, or null
//   PUT    { film, rating, only_if_unrated? }    set it, and mark it watched
//   DELETE                                       end the connection
//
// Everything but POST takes the token as `Authorization: Bearer`. Like
// /api/ingest there's no session, so the token is the identity, and what it
// can do is limited to these four things. The reasoning is in
// supabase/migrations/20261226043000_after_credits_connection.sql.

import { createHash, randomBytes } from "node:crypto";
import { after, NextResponse } from "next/server";
import type { Rating } from "@/app/status/actions";
import { captureServer } from "@/lib/analytics/server";
import { hashToken } from "@/lib/ingest/tokens";
import { cacheMovie, findCachedMovie } from "@/lib/movies/cache";
import { createServiceClient } from "@/lib/supabase/service";

type Db = ReturnType<typeof createServiceClient>;

const RATINGS: readonly unknown[] = ["hate", "like", "love"] satisfies Rating[];

const answer = (body: object, status = 200) =>
  NextResponse.json(body, { status, headers: { "Cache-Control": "no-store" } });

// After Credits forgets the connection when it reads this exact word. A bare
// 401 wouldn't do: a proxy or a deployment setting can send one of those.
const notConnected = () => answer({ error: "not_connected" }, 401);

function bearerHash(request: Request): string | null {
  const token = /^Bearer (ac_[\w-]{43})$/.exec(request.headers.get("authorization") ?? "")?.[1];
  return token ? hashToken(token) : null;
}

/** The user behind a token, or the response that says why there isn't one. */
async function check(db: Db, tokenHash: string, uncached = false): Promise<string | NextResponse> {
  const { data, error } = await db
    .rpc("after_credits_check", { p_token_hash: tokenHash, p_uncached: uncached })
    .maybeSingle<{ user_id: string; allowed: boolean }>();

  if (error) {
    console.error("[venn] after credits check failed", error.message);
    return answer({ error: "unavailable" }, 503);
  }
  if (!data) return notConnected();
  return data.allowed ? data.user_id : answer({ error: "rate_limited" }, 429);
}

const toExternalId = (film: unknown) =>
  typeof film === "number" && Number.isInteger(film) && film > 0 && film < 1e9 ? `movie-${film}` : null;

async function readBody(request: Request): Promise<Record<string, unknown>> {
  const body: unknown = await request.json().catch(() => null);
  return body && typeof body === "object" ? (body as Record<string, unknown>) : {};
}

export async function POST(request: Request) {
  const { code, verifier } = await readBody(request);
  if (typeof code !== "string" || typeof verifier !== "string" || verifier.length < 43) {
    return answer({ error: "bad_request" }, 400);
  }

  const token = `ac_${randomBytes(32).toString("base64url")}`;
  const { data: redeemed, error } = await createServiceClient().rpc("after_credits_redeem", {
    p_code_hash: hashToken(code),
    p_challenge: createHash("sha256").update(verifier).digest("base64url"),
    p_token_hash: hashToken(token),
  });

  if (error) {
    console.error("[venn] after credits redeem failed", error.message);
    return answer({ error: "unavailable" }, 503);
  }
  return redeemed ? answer({ token }) : answer({ error: "bad_code" }, 400);
}

export async function GET(request: Request) {
  const tokenHash = bearerHash(request);
  if (!tokenHash) return notConnected();
  const externalId = toExternalId(Number(new URL(request.url).searchParams.get("film")));
  if (!externalId) return answer({ error: "bad_request" }, 400);

  const db = createServiceClient();
  const userId = await check(db, tokenHash);
  if (typeof userId !== "string") return userId;

  // A film Venn has never cached can't have been rated, so this never costs a
  // TMDB call.
  const movieId = await findCachedMovie(externalId);
  if (!movieId) return answer({ rating: null });

  const { data, error } = await db
    .from("user_movie_status")
    .select("rating")
    .eq("user_id", userId)
    .eq("movie_id", movieId)
    .maybeSingle();
  if (error) return answer({ error: "unavailable" }, 503);
  return answer({ rating: data?.rating ?? null });
}

export async function PUT(request: Request) {
  const tokenHash = bearerHash(request);
  if (!tokenHash) return notConnected();
  const { film, rating, only_if_unrated: onlyIfUnrated } = await readBody(request);
  const externalId = toExternalId(film);
  if (!externalId || !RATINGS.includes(rating)) return answer({ error: "bad_request" }, 400);

  const db = createServiceClient();
  const userId = await check(db, tokenHash);
  if (typeof userId !== "string") return userId;

  let movieId = await findCachedMovie(externalId);
  if (!movieId) {
    const allowed = await check(db, tokenHash, true);
    if (typeof allowed !== "string") return allowed;
    try {
      movieId = await cacheMovie(externalId);
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : String(cause);
      // Asking again won't help with a number TMDB doesn't have.
      if (message.startsWith("TMDB 404")) return answer({ error: "no_such_film" }, 422);
      console.error("[venn] after credits film fetch failed", message);
      return answer({ error: "unavailable" }, 503);
    }
  }

  const { data: stored, error } = await db.rpc("after_credits_rate", {
    p_user_id: userId,
    p_movie_id: movieId,
    p_rating: rating,
    p_only_if_unrated: onlyIfUnrated === true,
  });
  if (error) {
    console.error("[venn] after credits rating failed", error.message);
    return answer({ error: "unavailable" }, 503);
  }

  after(() => captureServer(userId, "vote_cast", { kind: "rating", source: "after_credits" }));
  return answer({ rating: stored });
}

export async function DELETE(request: Request) {
  const tokenHash = bearerHash(request);
  if (!tokenHash) return notConnected();
  const { error } = await createServiceClient()
    .from("after_credits_links")
    .delete()
    .eq("token_hash", tokenHash);
  return error ? answer({ error: "unavailable" }, 503) : answer({ ok: true });
}
