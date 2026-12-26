-- Reviewing an import never worked. Choosing a match for a leftover title and
-- dismissing one both failed with
--
--   column "status" is of type library_import_status but expression is of
--   type text
--
-- because `case ... end` with two string literals is text, and an UPDATE won't
-- cast that to an enum. plpgsql only finds out when the line runs, and nothing
-- ran it: the phase 8 tests stop at an import with no leftovers. CI now runs
-- `supabase db lint`, which reads every function without running it and would
-- have caught this.
--
-- Two more, found while testing the fix:
--
-- * "Watched, no rating" erased a rating. Letterboxd's watched.csv lists films
--   without saying how they were, and that null replaced whatever the user had
--   already said in Venn. An imported rating still wins. No rating is not one.
--
-- * Reviewing the last two titles at the same moment (two tabs, two devices)
--   could leave the import on "Needs review" with nothing left to review: each
--   counted the other's title before it was saved. Both functions now lock the
--   import as well as the row, so the second waits and counts afterwards.
--
-- finish_import only gets the same cast. PL/pgSQL assignment did convert it,
-- so nothing was broken there, but the lint warns about it.
--
-- `create or replace` keeps the existing grants.

create or replace function public.apply_import_match(p_row_id uuid, p_movie_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_import_id uuid;
  v_import_status public.library_import_status;
  v_row_status public.library_import_row_status;
  v_watched boolean;
  v_rating public.movie_rating;
  v_list_id uuid;
  v_unmatched jsonb;
  v_unmatched_count int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;

  select r.import_id, i.status, r.status, r.watched, r.rating
  into v_import_id, v_import_status, v_row_status, v_watched, v_rating
  from public.import_rows r
  join public.imports i on i.id = r.import_id
  where r.id = p_row_id and i.user_id = v_uid
  for update of i, r;

  if not found then
    raise exception 'import row not found' using errcode = '42501';
  end if;

  if v_row_status = 'matched' then
    return;
  end if;

  if v_row_status = 'dismissed' then
    raise exception 'import row dismissed' using errcode = '22023';
  end if;

  select l.id into v_list_id
  from public.lists l
  where l.owner_user_id = v_uid and l.is_default
  limit 1;

  if v_list_id is null then
    raise exception 'default list not found' using errcode = '23503';
  end if;

  insert into public.list_items (list_id, movie_id, added_by)
  values (v_list_id, p_movie_id, v_uid)
  on conflict (list_id, movie_id) do nothing;

  if v_watched then
    insert into public.user_movie_status as s (
      user_id, movie_id, watched, rating, hype, watched_at, updated_at
    )
    values (v_uid, p_movie_id, true, v_rating, null, null, now())
    on conflict (user_id, movie_id) do update
      set watched = true,
          rating = coalesce(excluded.rating, s.rating),
          hype = null,
          watched_at = null,
          updated_at = excluded.updated_at;
  else
    insert into public.user_movie_status as s (
      user_id, movie_id, watched, rating, hype, watched_at, updated_at
    )
    values (v_uid, p_movie_id, false, null, null, null, now())
    on conflict (user_id, movie_id) do update
      set watched = false,
          rating = null,
          hype = null,
          watched_at = null,
          updated_at = excluded.updated_at
      where not s.watched;
  end if;

  update public.import_rows
  set status = 'matched',
      resolved_movie_id = p_movie_id,
      candidate_movie_ids = '{}',
      error = null
  where id = p_row_id;

  update public.imports i
  set processed = (
        select count(*)::int
        from public.import_rows r
        where r.import_id = v_import_id and r.status <> 'pending'
      ),
      matched = (
        select count(*)::int
        from public.import_rows r
        where r.import_id = v_import_id and r.status = 'matched'
      ),
      updated_at = now()
  where i.id = v_import_id;

  -- User-driven review happens after the automatic batch has already rebuilt
  -- once. Keep taste current after each explicit correction, matching normal
  -- manual rating behavior.
  if v_import_status = 'needs_review' then
    perform public._rebuild_tag_weights(v_uid);

    select
      coalesce(
        jsonb_agg(
          jsonb_build_object(
            'id', r.id,
            'rowNumber', r.row_number,
            'imdbId', r.imdb_id,
            'title', r.title,
            'year', r.year,
            'error', r.error
          )
          order by r.row_number
        ) filter (where r.status = 'unmatched'),
        '[]'::jsonb
      ),
      count(*) filter (where r.status = 'unmatched')::int
    into v_unmatched, v_unmatched_count
    from public.import_rows r
    where r.import_id = v_import_id;

    update public.imports
    set status = (case when v_unmatched_count = 0 then 'completed' else 'needs_review' end)
                 ::public.library_import_status,
        unmatched_rows = v_unmatched,
        completed_at = case when v_unmatched_count = 0 then now() else completed_at end,
        updated_at = now()
    where id = v_import_id;
  end if;
end;
$$;

create or replace function public.dismiss_import_row(p_row_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_import_id uuid;
  v_unmatched jsonb;
  v_unmatched_count int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;

  select r.import_id into v_import_id
  from public.import_rows r
  join public.imports i on i.id = r.import_id
  where r.id = p_row_id
    and i.user_id = v_uid
    and i.status = 'needs_review'
    and r.status = 'unmatched'
  for update of i, r;

  if not found then
    raise exception 'import row not found' using errcode = '42501';
  end if;

  update public.import_rows
  set status = 'dismissed'
  where id = p_row_id;

  select
    coalesce(
      jsonb_agg(
        jsonb_build_object(
          'id', r.id,
          'rowNumber', r.row_number,
          'imdbId', r.imdb_id,
          'title', r.title,
          'year', r.year,
          'error', r.error
        )
        order by r.row_number
      ) filter (where r.status = 'unmatched'),
      '[]'::jsonb
    ),
    count(*) filter (where r.status = 'unmatched')::int
  into v_unmatched, v_unmatched_count
  from public.import_rows r
  where r.import_id = v_import_id;

  update public.imports
  set status = (case when v_unmatched_count = 0 then 'completed' else 'needs_review' end)
               ::public.library_import_status,
      processed = (
        select count(*)::int
        from public.import_rows r
        where r.import_id = v_import_id and r.status <> 'pending'
      ),
      matched = (
        select count(*)::int
        from public.import_rows r
        where r.import_id = v_import_id and r.status = 'matched'
      ),
      unmatched_rows = v_unmatched,
      completed_at = case when v_unmatched_count = 0 then now() else completed_at end,
      updated_at = now()
  where id = v_import_id;
end;
$$;

create or replace function public.finish_import(p_import_id uuid)
returns public.library_import_status
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_status public.library_import_status;
  v_unmatched jsonb;
  v_unmatched_count int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '42501';
  end if;

  select i.status into v_status
  from public.imports i
  where i.id = p_import_id and i.user_id = v_uid
  for update;

  if not found then
    raise exception 'import not found' using errcode = '42501';
  end if;

  if v_status <> 'processing' then
    return v_status;
  end if;

  if exists (
    select 1 from public.import_rows r
    where r.import_id = p_import_id and r.status = 'pending'
  ) then
    return v_status;
  end if;

  select
    coalesce(
      jsonb_agg(
        jsonb_build_object(
          'id', r.id,
          'rowNumber', r.row_number,
          'imdbId', r.imdb_id,
          'title', r.title,
          'year', r.year,
          'error', r.error
        )
        order by r.row_number
      ) filter (where r.status = 'unmatched'),
      '[]'::jsonb
    ),
    count(*) filter (where r.status = 'unmatched')::int
  into v_unmatched, v_unmatched_count
  from public.import_rows r
  where r.import_id = p_import_id;

  perform public._rebuild_tag_weights(v_uid);

  v_status := (case
    when v_unmatched_count = 0 then 'completed'
    else 'needs_review'
  end)::public.library_import_status;

  update public.imports i
  set status = v_status,
      processed = i.total,
      matched = (
        select count(*)::int
        from public.import_rows r
        where r.import_id = p_import_id and r.status = 'matched'
      ),
      unmatched_rows = v_unmatched,
      completed_at = now(),
      updated_at = now()
  where i.id = p_import_id;

  return v_status;
end;
$$;
