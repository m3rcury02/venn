-- Connecting After Credits: one film rating, shared by two apps.
--
-- After Credits (aftercreditschat.pages.dev) is Venn's sister app, a public
-- chat room per film. Both ask "hated it, liked it or loved it?", so someone
-- who uses both was answering twice. Once a user connects them, Venn holds the
-- one rating and After Credits reads and writes it here.
--
-- What the connection may do is exactly the functions below that take a token
-- hash or run as service_role: read one film's rating, set one film's rating,
-- end itself. It can't list what someone has rated, and it never sees an
-- email, a name, a list or a group. After Credits is open to anonymous
-- strangers and Venn isn't, so a mistake over there must not reach further
-- than this.
--
-- The handshake is OAuth's authorization-code flow with PKCE, without the
-- parts that only matter when there are many clients. There is one client, its
-- address is a constant in lib/after-credits.ts, and it is the only place a
-- code is ever sent:
--
--   1. After Credits opens /connect/after-credits?state&challenge.
--   2. The user taps Allow. after_credits_start stores a hashed code that
--      lasts ten minutes, tied to that challenge.
--   3. The browser carries the code back, and After Credits' server swaps it,
--      with the secret behind the challenge, for a token
--      (after_credits_redeem). The token never reaches a browser.

create table after_credits_links (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null references profiles (id) on delete cascade,
  -- Until the code is swapped, the first three are set and token_hash isn't.
  -- Afterwards it's the other way round. Hashes are HMACs keyed on
  -- INGEST_TOKEN_PEPPER, like ingest_tokens.token_hash.
  code_hash        text unique,
  code_challenge   text,
  code_expires_at  timestamptz,
  token_hash       text unique,
  created_at       timestamptz not null default now(),
  last_used_at     timestamptz,
  constraint waiting_or_connected check (
    (token_hash is null and num_nonnulls(code_hash, code_challenge, code_expires_at) = 3)
    or (token_hash is not null and num_nonnulls(code_hash, code_challenge, code_expires_at) = 0)
  )
);

create index after_credits_links_user_id_idx on after_credits_links (user_id);

alter table after_credits_links enable row level security;
revoke all on after_credits_links from anon, authenticated, service_role;

-- Settings shows whether it's connected and offers to end it. The column list
-- keeps the hashes out of the owner's own browser, for the reason
-- 20260726185934_phase5_ingest.sql gives. Ending it deletes the row: unlike a
-- lost phone's ingest token, there's nothing to name afterwards.
grant select (id, user_id, token_hash, created_at, last_used_at)
  on after_credits_links to service_role;
grant select (id, user_id, code_expires_at, created_at, last_used_at)
  on after_credits_links to authenticated;
grant delete on after_credits_links to authenticated, service_role;

create policy after_credits_links_select_own on after_credits_links
  for select to authenticated
  using ((select auth.uid()) = user_id);

create policy after_credits_links_delete_own on after_credits_links
  for delete to authenticated
  using ((select auth.uid()) = user_id);

-- ------------------------------------------------------------ 1. Allow

-- No INSERT grant: this is the only way a row starts, so nobody can write
-- themselves a finished connection or pile up unfinished ones.
create function public.after_credits_start(p_code_hash text, p_challenge text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  if me is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;
  -- A SHA-256 in base64url is always 43 characters.
  if p_challenge is null or p_challenge !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception 'invalid challenge' using errcode = '22023';
  end if;

  delete from public.after_credits_links where user_id = me and token_hash is null;

  insert into public.after_credits_links (user_id, code_hash, code_challenge, code_expires_at)
  values (me, p_code_hash, p_challenge, now() + interval '10 minutes');
end;
$$;

-- ------------------------------------------------- 2. swap code for token

-- A code works once. Any attempt uses it up, right or wrong, so a code that
-- leaked can't be tried against guesses. The row lock makes two attempts at
-- the same moment take turns.
create function public.after_credits_redeem(
  p_code_hash text,
  p_challenge text,
  p_token_hash text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  link public.after_credits_links;
begin
  select * into link
  from public.after_credits_links
  where code_hash = p_code_hash
  for update;

  if link.id is null then
    return false;
  end if;

  if link.code_expires_at < now() or link.code_challenge is distinct from p_challenge then
    delete from public.after_credits_links where id = link.id;
    return false;
  end if;

  update public.after_credits_links
     set token_hash = p_token_hash,
         code_hash = null,
         code_challenge = null,
         code_expires_at = null,
         created_at = now()
   where id = link.id;

  -- One per After Credits account, and hardly anyone has two. This only stops
  -- a script from collecting them.
  delete from public.after_credits_links
  where id in (
    select l.id from public.after_credits_links l
    where l.user_id = link.user_id and l.token_hash is not null
    order by l.created_at desc, l.id
    offset 5
  );

  return true;
end;
$$;

-- ------------------------------------------------------ 3. every request

-- Who a token belongs to, and whether they're inside their budget. No row
-- means the connection has ended.
--
-- Counted per user in rate_limit_hits, but not through consume_rate_limit:
-- that reads auth.uid(), and there's no session here. The per-network limit is
-- no use either, because every request comes from After Credits' servers.
-- p_uncached marks a film Venn doesn't have yet, which costs two TMDB calls,
-- so it draws on the same "catalog" budget the user's own taps do.
create function public.after_credits_check(p_token_hash text, p_uncached boolean default false)
returns table (user_id uuid, allowed boolean)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid;
  v_bucket text := case when p_uncached then 'catalog' else 'after_credits' end;
  v_max int := case when p_uncached then 100 else 120 end;
  v_seconds int := case when p_uncached then 600 else 60 end;
  v_start timestamptz := to_timestamp(floor(extract(epoch from now()) / v_seconds) * v_seconds);
  v_hits int;
begin
  update public.after_credits_links l
     set last_used_at = now()
   where l.token_hash = p_token_hash
  returning l.user_id into v_user;

  if v_user is null then
    return;
  end if;

  insert into public.rate_limit_hits as r (user_id, bucket, window_start, hits)
  values (v_user, v_bucket, v_start, 1)
  on conflict (user_id, bucket, window_start) do update set hits = r.hits + 1
  returning r.hits into v_hits;

  delete from public.rate_limit_hits r
  where r.user_id = v_user and r.bucket = v_bucket and r.window_start < v_start;

  return query select v_user, v_hits <= v_max;
end;
$$;

-- ------------------------------------------------------- 4. set a rating

-- setWatched(true) and setRating in app/status/actions.ts, in one step,
-- because rating a film over there says you've watched it. Hype goes, as it
-- does there; the on_status_vote trigger has already kept it in hype_history.
--
-- p_only_if_unrated is for the moment someone connects, when After Credits
-- sends what they'd rated before. Neither app knows which of two old answers
-- is newer, so the one already in Venn stays.
--
-- A function rather than a grant: service_role can read user_movie_status and
-- deliberately can't write to it.
create function public.after_credits_rate(
  p_user_id uuid,
  p_movie_id uuid,
  p_rating public.movie_rating,
  p_only_if_unrated boolean default false
)
returns public.movie_rating
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rating public.movie_rating;
begin
  if p_rating is null then
    raise exception 'a rating is required' using errcode = '22023';
  end if;

  insert into public.user_movie_status as s
    (user_id, movie_id, watched, rating, hype, watched_at, updated_at)
  values (p_user_id, p_movie_id, true, p_rating, null, now(), now())
  on conflict (user_id, movie_id) do update
     set watched = true,
         rating = excluded.rating,
         hype = null,
         watched_at = coalesce(s.watched_at, excluded.watched_at),
         updated_at = excluded.updated_at
   where s.rating is distinct from excluded.rating
     and (s.rating is null or not p_only_if_unrated)
  returning s.rating into v_rating;

  -- Nothing changed: the rating was already this one, or was there first.
  if v_rating is null then
    select s.rating into v_rating
    from public.user_movie_status s
    where s.user_id = p_user_id and s.movie_id = p_movie_id;
    return v_rating;
  end if;

  perform public._rebuild_tag_weights(p_user_id);
  return v_rating;
end;
$$;

revoke execute on function public.after_credits_start(text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.after_credits_start(text, text) to authenticated;

revoke execute on function
  public.after_credits_redeem(text, text, text),
  public.after_credits_check(text, boolean),
  public.after_credits_rate(uuid, uuid, public.movie_rating, boolean)
  from public, anon, authenticated, service_role;
grant execute on function
  public.after_credits_redeem(text, text, text),
  public.after_credits_check(text, boolean),
  public.after_credits_rate(uuid, uuid, public.movie_rating, boolean)
  to service_role;
