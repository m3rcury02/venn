import { NextResponse } from "next/server";
import { allRows } from "@/lib/supabase/all-rows";
import { getClaims } from "@/lib/supabase/claims";
import { createClient } from "@/lib/supabase/server";

type ListItem = { list_id: string } & Record<string, unknown>;

const failed = () =>
  NextResponse.json({ error: "Couldn't build your export. Try again." }, { status: 503 });

export async function GET() {
  const supabase = await createClient();
  const { data: claims } = await getClaims(supabase);
  const userId = claims?.claims?.sub;

  if (typeof userId !== "string") {
    return NextResponse.json({ error: "Not signed in." }, { status: 401 });
  }

  // RLS is the security boundary here, not an ownership filter -- several of
  // these policies are deliberately widened to let a user READ other people's
  // rows (public/followers-visible lists, co-attendees on a shared night).
  // Without an explicit owner filter, "your data export" would ship other
  // users' list contents. Every query below filters to userId even where RLS
  // would already return only the caller's own rows, so this stays correct if
  // a future phase widens a policy again.
  //
  // The tables that grow with use go through allRows, because one answer from
  // PostgREST stops at 1,000 rows without saying so. List items are read on
  // their own for the same reason: the cap applies to embedded rows too.
  const results = await Promise.all([
    supabase
      .from("profiles")
      .select("id, username, display_name, avatar_url, default_list_visibility, region, created_at, onboarded_at, age_confirmed_at")
      .eq("id", userId)
      .maybeSingle(),
    supabase
      .from("lists")
      .select("id, name, visibility, is_default, created_at")
      .eq("owner_user_id", userId),
    allRows((from, to) =>
      supabase
        .from("user_movie_status")
        .select("movie_id, watched, watched_at, rating, hype, updated_at")
        .eq("user_id", userId)
        .order("movie_id")
        .range(from, to),
    ),
    allRows((from, to) =>
      supabase
        .from("follows")
        .select("followee_id, created_at")
        .eq("follower_id", userId)
        .order("followee_id")
        .range(from, to),
    ),
    allRows((from, to) =>
      supabase
        .from("follows")
        .select("follower_id, created_at")
        .eq("followee_id", userId)
        .order("follower_id")
        .range(from, to),
    ),
    supabase.from("blocks").select("blocked_id, created_at"),
    // group_members_select_peers reads every member's row for a shared group
    // (needed to render group rosters elsewhere), not just the caller's own
    // membership -- same over-fetch class as profiles/lists above.
    supabase
      .from("group_members")
      .select("group_id, role, joined_at, groups(id, name)")
      .eq("user_id", userId),
    allRows((from, to) =>
      supabase
        .from("ingest_inbox")
        .select("id, raw_text, source, status, resolved_movie_id, created_at")
        .order("id")
        .range(from, to),
    ),
    supabase.from("imports").select("id, source, total, matched, status, created_at"),
    supabase
      .from("movie_night_attendees")
      .select("movie_night_id, movie_nights(id, group_id, mode, held_at, picked_movie_id)")
      .eq("user_id", userId),
    supabase.from("notification_prefs").select("category, push, email"),
    allRows((from, to) =>
      supabase
        .from("hype_history")
        .select("movie_id, hype, recorded_at, resolved_rating")
        .eq("user_id", userId)
        .order("id")
        .range(from, to),
    ),
    supabase
      .from("after_credits_links")
      .select("created_at, last_used_at")
      .is("code_expires_at", null),
  ]).catch((error: unknown) => {
    console.error("[venn] export failed", error);
    return null;
  });
  // An export with something missing looks just like a complete one, so any
  // failed read fails the whole thing.
  if (!results || results.some((result) => "error" in result && result.error)) return failed();
  const [
    { data: profile },
    { data: lists },
    votes,
    following,
    followers,
    { data: blocks },
    { data: groupMembers },
    inbox,
    { data: imports },
    { data: movieNights },
    { data: notificationPrefs },
    hypeHistory,
    { data: afterCredits },
  ] = results;

  const listIds = (lists ?? []).map((list) => list.id);
  const items = await allRows<ListItem>((from, to) =>
    supabase
      .from("list_items")
      .select("list_id, movie_id, note, added_at, movies(title, year, media_type)")
      .in("list_id", listIds)
      .order("list_id")
      .order("movie_id")
      .range(from, to),
  ).catch(() => null);
  if (!items) return failed();
  const itemsByList = Map.groupBy(items, (item) => item.list_id);

  const payload = {
    exported_at: new Date().toISOString(),
    format_version: 1,
    profile,
    lists: (lists ?? []).map((list) => ({
      ...list,
      list_items: (itemsByList.get(list.id) ?? []).map((item) => ({ ...item, list_id: undefined })),
    })),
    votes,
    following,
    followers,
    blocks: blocks ?? [],
    groups: groupMembers ?? [],
    inbox,
    imports: imports ?? [],
    movie_nights: movieNights ?? [],
    notification_prefs: notificationPrefs ?? [],
    hype_history: hypeHistory,
    after_credits_connections: afterCredits ?? [],
  };

  return new NextResponse(JSON.stringify(payload, null, 2), {
    status: 200,
    headers: {
      "Content-Type": "application/json",
      "Content-Disposition": 'attachment; filename="venn-export.json"',
    },
  });
}
