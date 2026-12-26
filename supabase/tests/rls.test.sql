-- RLS tests for the phase 0 tables, phase 3's groups and the policies it
-- widened, and phase 4's tag weights and recommender.
--
-- The positive controls are load-bearing. Every negative assertion here is of
-- the form "A cannot see B's row" -- and if request.jwt.claims were missing or
-- malformed, auth.uid() would be NULL for every role and all of them would pass
-- for the wrong reason: A sees nothing, therefore A sees nothing of B's. The
-- controls are what fail loudly when impersonation is not wired, which is what
-- makes the negatives mean anything.
--
-- Note that "authenticated can read movies" is NOT a control: that policy is
-- `using (true)`, so it passes with a NULL uid too.
--
-- Four actors. A and B are phase 0's pair and share nothing; phase 3 adds C and
-- D, who share a group. A is therefore the non-member for every group negative,
-- and it stays true that A sees exactly one profile and one default list.

begin;

create extension if not exists pgtap with schema extensions;

select plan(343);

-- ------------------------------------------------------------- fixtures
-- Run as postgres (bypasses RLS). Inserting into auth.users fires
-- handle_new_user, so each user arrives with a profile and a default list
-- already created -- the tests assert against those rather than making their own.

insert into auth.users (id, email, raw_app_meta_data, raw_user_meta_data) values
  ('11111111-1111-1111-1111-111111111111', 'a@test.dev', '{}'::jsonb, '{}'::jsonb),
  ('22222222-2222-2222-2222-222222222222', 'b@test.dev', '{}'::jsonb, '{}'::jsonb),
  ('cccccccc-cccc-cccc-cccc-cccccccccccc', 'c@test.dev',
   '{"provider":"google","providers":["google"]}'::jsonb,
   '{"full_name":"Caroline Example","name":"Caroline Example"}'::jsonb),
  ('dddddddd-dddd-dddd-dddd-dddddddddddd', 'd@test.dev', '{}'::jsonb, '{}'::jsonb),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'e@test.dev', '{}'::jsonb, '{}'::jsonb),
  ('ffffffff-ffff-ffff-ffff-ffffffffffff', 'f@test.dev', '{}'::jsonb, '{}'::jsonb),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'g@test.dev', '{}'::jsonb, '{}'::jsonb);

-- Phase 10 social fixtures: E follows F, F blocks G
insert into follows (follower_id, followee_id) values
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'ffffffff-ffff-ffff-ffff-ffffffffffff');

insert into blocks (blocker_id, blocked_id) values
  ('ffffffff-ffff-ffff-ffff-ffffffffffff', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');

update lists set visibility = 'followers'
where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default;

select is(
  (select display_name from profiles
   where id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  'Caroline'::text,
  'the first part of Google full_name seeds the profile display name'
);

select is(
  (select display_name from profiles
   where id = '11111111-1111-1111-1111-111111111111'),
  null::text,
  'a non-Google signup does not receive a guessed display name'
);

-- Three movies: list_items' primary key is (list_id, movie_id), so the group
-- assertions below need distinct films to test the policy rather than the key.
insert into movies (id, title, year) values
  ('33333333-3333-3333-3333-333333333333', 'Test Movie', 2020),
  ('55555555-5555-5555-5555-555555555555', 'Second Movie', 2021),
  ('66666666-6666-6666-6666-666666666666', 'Third Movie', 2022);

-- Add a movie item to F's default list
insert into list_items (list_id, movie_id, added_by)
select id, '33333333-3333-3333-3333-333333333333', 'ffffffff-ffff-ffff-ffff-ffffffffffff'
from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default;

-- A TV title, deliberately given no movie_tags row: it exists only to exercise
-- list_items_insert_via_list's media_type clause below, and a tag row here
-- would perturb the "A can read movie tags" count.
insert into movies (id, title, year, media_type) values
  ('77777777-7777-7777-7777-777777777777', 'Test Show', 2023, 'tv');

insert into tags (id, tag_type, tag_value) values (1, 'genre', 'sci-fi');
insert into movie_tags (movie_id, tag_id) values
  ('33333333-3333-3333-3333-333333333333', 1);

-- B's private data, which A must never reach.
insert into list_items (list_id, movie_id, added_by)
select id, '33333333-3333-3333-3333-333333333333', '22222222-2222-2222-2222-222222222222'
from lists where owner_user_id = '22222222-2222-2222-2222-222222222222';

insert into user_movie_status (user_id, movie_id, watched, rating)
values ('22222222-2222-2222-2222-222222222222',
        '33333333-3333-3333-3333-333333333333', true, 'love');

-- C's group. handle_new_group fires here, so C arrives as owner and the
-- group's one list already exists. invite_code is set explicitly rather than
-- defaulted so D can join with a known value below.
insert into groups (id, name, invite_code, created_by) values
  ('99999999-9999-9999-9999-999999999999', 'Test Group', 'TESTCODE',
   'cccccccc-cccc-cccc-cccc-cccccccccccc');

insert into list_items (list_id, movie_id, added_by)
select id, '33333333-3333-3333-3333-333333333333', 'cccccccc-cccc-cccc-cccc-cccccccccccc'
from lists where owner_group_id = '99999999-9999-9999-9999-999999999999';

-- C's private rating. Group membership must not expose it to D (SPEC §11).
insert into user_movie_status (user_id, movie_id, watched, rating)
values ('cccccccc-cccc-cccc-cccc-cccccccccccc',
        '33333333-3333-3333-3333-333333333333', true, 'hate');

-- Global-percentage fixtures on a movie outside the group candidate pool:
-- `hyped` is positive and `dont_care` stays in the hype denominator. Neither
-- row affects tag weights because both are unwatched.
insert into user_movie_status (user_id, movie_id, watched, hype) values
  ('22222222-2222-2222-2222-222222222222',
   '66666666-6666-6666-6666-666666666666', false, 'hyped'),
  ('cccccccc-cccc-cccc-cccc-cccccccccccc',
   '66666666-6666-6666-6666-666666666666', false, 'dont_care');

-- Phase 4. Also exercises the path the migration's backfill uses.
select public._rebuild_tag_weights('cccccccc-cccc-cccc-cccc-cccccccccccc');

-- Phase 5. Both tables are written here as postgres because that is the only
-- way an inbox row can exist at all: authenticated holds no INSERT grant on
-- ingest_inbox, which is the property the assertions below pin. The hashes are
-- literals -- the real ones are HMACs keyed on INGEST_TOKEN_PEPPER, which is
-- application-side and has no bearing on who can read the row.
insert into ingest_tokens (id, user_id, token_hash, label) values
  ('a1a1a1a1-a1a1-a1a1-a1a1-a1a1a1a1a1a1',
   '11111111-1111-1111-1111-111111111111', 'hash-a', 'A phone'),
  ('b1b1b1b1-b1b1-b1b1-b1b1-b1b1b1b1b1b1',
   '22222222-2222-2222-2222-222222222222', 'hash-b', 'B phone');

-- A's row carries a candidate, so resolving it below is the real two-column
-- update the Inbox performs rather than a status flip on its own.
insert into ingest_inbox (id, user_id, raw_text, source, candidate_movie_ids) values
  ('a2a2a2a2-a2a2-a2a2-a2a2-a2a2a2a2a2a2',
   '11111111-1111-1111-1111-111111111111', 'Inception (2010)', 'paste',
   array['33333333-3333-3333-3333-333333333333']::uuid[]),
  ('b2b2b2b2-b2b2-b2b2-b2b2-b2b2b2b2b2b2',
   '22222222-2222-2222-2222-222222222222', 'B''s private share', 'ios_shortcut',
   '{}'::uuid[]);

-- Phase 11 fixtures: reports, movie_nights, watch_confirmations, notification_prefs, push_subscriptions
insert into reports (id, reporter_id, target_type, target_id, reason) values
  ('10101010-1010-1010-1010-101010101010', '11111111-1111-1111-1111-111111111111', 'user', '22222222-2222-2222-2222-222222222222', 'Spam profile');

insert into groups (id, name, invite_code, created_by) values
  ('88888888-8888-8888-8888-888888888888', 'Phase 11 Group', 'P11CODE', 'cccccccc-cccc-cccc-cccc-cccccccccccc');

insert into group_members (group_id, user_id, role) values
  ('88888888-8888-8888-8888-888888888888', 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'member');

insert into movie_nights (id, group_id, mode, picked_movie_id, created_by) values
  ('20202020-2020-2020-2020-202020202020', '88888888-8888-8888-8888-888888888888', 'home', '33333333-3333-3333-3333-333333333333', 'cccccccc-cccc-cccc-cccc-cccccccccccc');

insert into movie_night_attendees (movie_night_id, user_id) values
  ('20202020-2020-2020-2020-202020202020', 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  ('20202020-2020-2020-2020-202020202020', 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee');

insert into watch_confirmations (movie_night_id, user_id, status) values
  ('20202020-2020-2020-2020-202020202020', 'cccccccc-cccc-cccc-cccc-cccccccccccc', 'confirmed'),
  ('20202020-2020-2020-2020-202020202020', 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'pending');

insert into notification_prefs (user_id, category, push, email) values
  ('11111111-1111-1111-1111-111111111111', 'watch_confirmation', true, false),
  ('22222222-2222-2222-2222-222222222222', 'watch_confirmation', false, true);

insert into push_subscriptions (id, user_id, endpoint, p256dh, auth) values
  ('30303030-3030-3030-3030-303030303030', '11111111-1111-1111-1111-111111111111', 'https://push.example.com/a', 'keys_a', 'auth_a'),
  ('40404040-4040-4040-4040-404040404040', '22222222-2222-2222-2222-222222222222', 'https://push.example.com/b', 'keys_b', 'auth_b');

-- Labelled `weights:` for the same reason one assertion below is labelled
-- `constraint:` -- this is §4.1's arithmetic, not access control, and it runs
-- as postgres. C rated exactly one movie, `hate`; that movie carries exactly
-- one tag, genre. So: -2 (hate) x 3 (genre) / 1 rated movie.
--
-- Both this number and D's +9 below depend on movie 33333333 having exactly
-- one movie_tags row. Add another and they break with a confusing value rather
-- than a clear failure.
select is(
  (select weight::numeric from user_tag_weights
   where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  -6::numeric,
  'weights: hate -2 x genre 3 / 1 rated movie'
);

-- Added after C's weight assertion so this tagless TV rating cannot change
-- Phase 4's deliberately exact denominator above. It exists only to pin that a
-- `like` remains in the global Loved denominator.
insert into user_movie_status (user_id, movie_id, watched, rating) values
  ('22222222-2222-2222-2222-222222222222',
   '77777777-7777-7777-7777-777777777777', true, 'love'),
  ('cccccccc-cccc-cccc-cccc-cccccccccccc',
   '77777777-7777-7777-7777-777777777777', true, 'like');

-- --------------------------------------------------- controls: A as itself

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (select count(*)::int from profiles where id = '11111111-1111-1111-1111-111111111111'),
  1,
  'control: A sees its own profile row'
);

select is(
  (select count(*)::int from profiles),
  7,
  'control: A sees all non-blocked profiles'
);

select is(
  (select count(*)::int from lists where is_default),
  1,
  'control: A sees its auto-created default list'
);

select lives_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '33333333-3333-3333-3333-333333333333',
           '11111111-1111-1111-1111-111111111111'
    from lists where owner_user_id = '11111111-1111-1111-1111-111111111111'$$,
  'control: A can add an item to its own list'
);

-- Personal lists accept TV (SPEC §3); only group lists are movies-only.
select lives_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '77777777-7777-7777-7777-777777777777',
           '11111111-1111-1111-1111-111111111111'
    from lists where owner_user_id = '11111111-1111-1111-1111-111111111111'$$,
  'control: A can add a TV title to its own list'
);

select lives_ok(
  $$insert into user_movie_status (user_id, movie_id, watched, hype)
    values ('11111111-1111-1111-1111-111111111111',
            '33333333-3333-3333-3333-333333333333', false, 'hyped')$$,
  'control: A can create its own movie status'
);

select lives_ok(
  $$update user_movie_status set hype = 'superhyped'
    where user_id = '11111111-1111-1111-1111-111111111111'$$,
  'control: A can update its own movie status'
);

select is(
  (select hype::text from user_movie_status
   where user_id = '11111111-1111-1111-1111-111111111111'),
  'superhyped',
  'control: A''s update actually landed'
);

-- The aggregate sees all current votes even though the caller can select only
-- its own user_movie_status rows. Movie 33333333 has A's superhype plus B/C's
-- love/hate ratings: the two pools stay independent.
select results_eq(
  $$select hyped_percent, loved_percent
    from public.get_movie_vote_percentages(
      '33333333-3333-3333-3333-333333333333')$$,
  $$values (100, 50)$$,
  'global percentages combine private votes in separate hype and rating pools'
);

select results_eq(
  $$select hyped_percent, loved_percent
    from public.get_movie_vote_percentages(
      '66666666-6666-6666-6666-666666666666')$$,
  $$values (50, null::int)$$,
  'hyped includes hyped votes while dont-care remains in the denominator'
);

select results_eq(
  $$select hyped_percent, loved_percent
    from public.get_movie_vote_percentages(
      '77777777-7777-7777-7777-777777777777')$$,
  $$values (null::int, 50)$$,
  'liked remains in the Loved denominator'
);

select results_eq(
  $$select hyped_percent, loved_percent
    from public.get_movie_vote_percentages(
      '55555555-5555-5555-5555-555555555555')$$,
  $$values (null::int, null::int)$$,
  'a movie with no relevant votes returns null percentages'
);

-- The shared catalog cache is readable by any signed-in user.
select is(
  (select count(*)::int from movies),
  4,
  'A can read the movie cache'
);

select is(
  (select count(*)::int from movie_tags),
  1,
  'A can read movie tags'
);

-- ------------------------------------------------- negatives: A vs B's rows

select is(
  (select count(*)::int from profiles
   where id = '22222222-2222-2222-2222-222222222222'),
  1,
  'A can read B''s profile (profiles widened)'
);

-- No error: RLS filters the row out, so the UPDATE simply matches nothing.
update profiles set display_name = 'hacked'
where id = '22222222-2222-2222-2222-222222222222';

select is(
  (select display_name from profiles where id = '22222222-2222-2222-2222-222222222222'),
  null,
  'A cannot update B''s profile'
);

select is(
  (select count(*)::int from lists
   where owner_user_id = '22222222-2222-2222-2222-222222222222'),
  0,
  'A cannot read B''s lists'
);

select throws_ok(
  $$insert into lists (name, owner_user_id)
    values ('stolen', '22222222-2222-2222-2222-222222222222')$$,
  '42501',
  null,
  'A cannot create a list owned by B'
);

select is(
  (select count(*)::int from list_items
   where added_by = '22222222-2222-2222-2222-222222222222'),
  0,
  'A cannot read list items in B''s list'
);

-- Pins the parent-list join in list_items_insert_via_list. The read assertion
-- above would still pass if that policy were `using (added_by = auth.uid())`;
-- this one only passes if list ownership is what is actually checked. Phase 3
-- rewrites this policy, so it is the one most worth holding down.
select throws_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    values ((select id from lists
             where owner_user_id = '22222222-2222-2222-2222-222222222222'),
            '33333333-3333-3333-3333-333333333333',
            '11111111-1111-1111-1111-111111111111')$$,
  '42501',
  null,
  'A cannot add an item to B''s list'
);

-- Constraint coverage, not access control: the composite pk still applies once
-- RLS has let the row through.
select throws_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '33333333-3333-3333-3333-333333333333',
           '11111111-1111-1111-1111-111111111111'
    from lists where owner_user_id = '11111111-1111-1111-1111-111111111111'$$,
  '23505',
  null,
  'constraint: A cannot re-add the same movie to the same list twice'
);

select is(
  (select count(*)::int from user_movie_status
   where user_id = '22222222-2222-2222-2222-222222222222'),
  0,
  'A cannot read B''s movie status'
);

select throws_ok(
  $$update user_movie_status
    set user_id = '22222222-2222-2222-2222-222222222222'
    where user_id = '11111111-1111-1111-1111-111111111111'$$,
  '42501',
  null,
  'A cannot reassign its own status row to B (WITH CHECK)'
);

-- The catalog is a server-side write-through cache: only service_role writes.
select throws_ok(
  $$insert into movies (title) values ('injected')$$,
  '42501',
  null,
  'A cannot write to the movie cache'
);

-- ---------------------------------------------- A: ingest (phase 5)
-- Still impersonating A. Every negative here is paired with a control on the
-- same table, so none of them can pass because A sees nothing at all.

select is(
  (select count(*)::int from ingest_inbox),
  1,
  'control: A sees exactly its own inbox row'
);

select is(
  (select count(*)::int from ingest_tokens),
  1,
  'control: A sees exactly its own token'
);

select is(
  (select count(*)::int from ingest_inbox
   where user_id = '22222222-2222-2222-2222-222222222222'),
  0,
  'A cannot read B''s inbox'
);

select is(
  (select count(*)::int from ingest_tokens
   where user_id = '22222222-2222-2222-2222-222222222222'),
  0,
  'A cannot read B''s ingest tokens'
);

-- token_hash is excluded from the SELECT grant, so this fails on the column
-- privilege rather than returning A's own hash to A's browser. RLS is
-- row-level and would happily hand it over; the grant is the gate.
select throws_ok(
  $$select token_hash from ingest_tokens$$,
  '42501',
  null,
  'A cannot read token_hash even on its own token'
);

-- No INSERT grant and no INSERT policy on ingest_inbox: rows come from
-- /api/ingest, which is the only thing that has verified a token. The absence
-- is the enforcement, exactly as for the catalog tables (phase 0),
-- group_members (phase 3) and user_tag_weights (phase 4).
select throws_ok(
  $$insert into ingest_inbox (user_id, raw_text)
    values ('11111111-1111-1111-1111-111111111111', 'forged')$$,
  '42501',
  null,
  'A cannot insert an inbox row, even its own'
);

-- Rejecting sets a status; §5's whole point is that a share is never silently
-- lost, so there is no DELETE grant to undo that with.
select throws_ok(
  $$delete from ingest_inbox$$,
  '42501',
  null,
  'A cannot delete an inbox row'
);

-- UPDATE is granted on (status, resolved_movie_id) only, so resolve and reject
-- are structurally the only two edits that exist. What the user shared and what
-- the endpoint found are not theirs to rewrite afterwards.
select throws_ok(
  $$update ingest_inbox set raw_text = 'rewritten'$$,
  '42501',
  null,
  'A cannot rewrite the raw text of its own inbox row'
);

select lives_ok(
  $$update ingest_inbox
    set status = 'resolved',
        resolved_movie_id = '33333333-3333-3333-3333-333333333333'
    where id = 'a2a2a2a2-a2a2-a2a2-a2a2-a2a2a2a2a2a2'$$,
  'control: A can resolve its own inbox row'
);

select is(
  (select resolved_movie_id from ingest_inbox
   where id = 'a2a2a2a2-a2a2-a2a2-a2a2-a2a2a2a2a2a2'),
  '33333333-3333-3333-3333-333333333333'::uuid,
  'control: A''s resolve actually landed'
);

-- The check constraint, not a policy -- labelled the way the composite-key
-- assertion above is. A resolved row must name the movie it resolved to, or
-- the Inbox query and the badge count would disagree about what "resolved"
-- means.
select throws_ok(
  $$update ingest_inbox set status = 'resolved', resolved_movie_id = null
    where id = 'a2a2a2a2-a2a2-a2a2-a2a2-a2a2a2a2a2a2'$$,
  '23514',
  null,
  'constraint: a resolved inbox row cannot have a null movie'
);

select lives_ok(
  $$insert into ingest_tokens (user_id, token_hash, label)
    values ('11111111-1111-1111-1111-111111111111', 'hash-a2', 'A laptop')$$,
  'control: A can mint its own token'
);

select throws_ok(
  $$insert into ingest_tokens (user_id, token_hash, label)
    values ('22222222-2222-2222-2222-222222222222', 'hash-forged', 'forged')$$,
  '42501',
  null,
  'A cannot mint a token for B'
);

-- UPDATE is granted on (revoked_at) alone, which makes revoke the only edit a
-- token can take: relabelling and re-pointing it at another user are not
-- features, and the grant is what keeps that true.
select throws_ok(
  $$update ingest_tokens set label = 'renamed'$$,
  '42501',
  null,
  'A cannot relabel a token'
);

select lives_ok(
  $$update ingest_tokens set revoked_at = now()
    where id = 'a1a1a1a1-a1a1-a1a1-a1a1-a1a1a1a1a1a1'$$,
  'control: A can revoke its own token'
);

-- ------------------------------------ negatives: A as a non-member (phase 3)
-- SPEC §11's named test: "a non-member must not read a group's list". A is
-- still impersonated here, so the controls at the top of this block cover these
-- too.

select is(
  (select count(*)::int from groups),
  0,
  'non-member A cannot read the group (nor therefore its invite code)'
);

select is(
  (select count(*)::int from group_members),
  0,
  'non-member A cannot read the group''s membership'
);

select is(
  (select count(*)::int from lists where owner_group_id is not null),
  0,
  'non-member A cannot read the group''s list'
);

select is(
  (select count(*)::int from list_items
   where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  0,
  'non-member A cannot read items in the group''s list'
);

select throws_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    values ((select id from lists
             where owner_group_id = '99999999-9999-9999-9999-999999999999'),
            '33333333-3333-3333-3333-333333333333',
            '11111111-1111-1111-1111-111111111111')$$,
  '42501',
  null,
  'non-member A cannot add an item to the group''s list'
);

-- Distinct from "A cannot read B's profile": C *is* in a group, so this pins
-- that the widened profiles policy leaks only to shared-group peers.
select is(
  (select count(*)::int from profiles
   where id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  1,
  'A can read C''s profile (profiles widened)'
);

-- recommend_movies is SECURITY DEFINER and reads every present member's
-- ratings and tag weights, so is_group_member is the only thing standing
-- between a non-member and the group's private data.
select throws_ok(
  $$select * from public.recommend_movies(
      '99999999-9999-9999-9999-999999999999',
      array['11111111-1111-1111-1111-111111111111']::uuid[])$$,
  '42501',
  null,
  'non-member A cannot run the recommender for the group'
);

-- ------------------------------------------- D: joining, and member access
-- Every assertion in this block is a positive that only passes as a real,
-- impersonated D, so the block controls itself: with claims unset the join
-- returns null and all of them fail.

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select is(
  (select public.join_group_by_code('  testcode  ')),
  '99999999-9999-9999-9999-999999999999'::uuid,
  'control: D joins by invite code, case- and whitespace-insensitively'
);

select is(
  (select public.join_group_by_code('NOSUCH00')),
  null,
  'an unknown invite code resolves to null rather than erroring'
);

select is(
  (select count(*)::int from groups),
  1,
  'control: D reads the group it just joined'
);

select is(
  (select count(*)::int from group_members),
  2,
  'control: D reads the group''s membership (C and itself)'
);

select is(
  (select count(*)::int from lists where owner_group_id is not null),
  1,
  'control: D reads the group''s list'
);

select is(
  (select count(*)::int from list_items
   where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  1,
  'control: D reads what C added to the group list'
);

-- The regression guard for app/page.tsx's default-list .single(): being in a
-- group must not make a second is_default list visible.
select is(
  (select count(*)::int from lists where is_default),
  1,
  'control: D still sees exactly one is_default list while in a group'
);

select is(
  (select count(*)::int from lists
   where owner_group_id = '99999999-9999-9999-9999-999999999999' and is_default),
  0,
  'design: the group''s list is not is_default'
);

select is(
  (select count(*)::int from profiles
   where id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  1,
  'control: D reads its group peer C''s profile'
);

-- SPEC §11: sharing a group must not expose another member's ratings. Phase
-- 4's recommender reads them server-side; that is not a reason to widen here.
select is(
  (select count(*)::int from user_movie_status
   where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  0,
  'D cannot read group peer C''s movie status'
);

-- Both writes into group_members are SECURITY DEFINER functions, so
-- authenticated holds no INSERT grant at all -- the same "no write policy is
-- the enforcement" argument phase 0 made for the catalog tables.
select throws_ok(
  $$insert into group_members (group_id, user_id)
    values ('99999999-9999-9999-9999-999999999999',
            '11111111-1111-1111-1111-111111111111')$$,
  '42501',
  null,
  'D cannot add a member to the group directly'
);

-- Group lists exist only because handle_new_group made them: lists_insert_own
-- checks auth.uid() = owner_user_id, which is NULL for a group-owned row.
select throws_ok(
  $$insert into lists (name, owner_group_id)
    values ('sneaky', '99999999-9999-9999-9999-999999999999')$$,
  '42501',
  null,
  'D cannot create a second list owned by the group'
);

select lives_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '55555555-5555-5555-5555-555555555555',
           'dddddddd-dddd-dddd-dddd-dddddddddddd'
    from lists where owner_group_id = '99999999-9999-9999-9999-999999999999'$$,
  'control: D adds to the group list'
);

-- A third film, so this fails on the policy's added_by clause rather than on
-- list_items' (list_id, movie_id) primary key.
select throws_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '66666666-6666-6666-6666-666666666666',
           'cccccccc-cccc-cccc-cccc-cccccccccccc'
    from lists where owner_group_id = '99999999-9999-9999-9999-999999999999'$$,
  '42501',
  null,
  'D cannot attribute an add to C (added_by is pinned to auth.uid())'
);

-- The other clause list_items_insert_via_list checks: a group-owned list only
-- accepts a movie. "control: D adds to the group list" above is the positive
-- on this same table and policy.
select throws_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '77777777-7777-7777-7777-777777777777',
           'dddddddd-dddd-dddd-dddd-dddddddddddd'
    from lists where owner_group_id = '99999999-9999-9999-9999-999999999999'$$,
  '42501',
  null,
  'D cannot add a TV title to the group''s list'
);

-- Public-launch hardening (20260924231422): on a group list only the adder or
-- the group's creator may remove an item. Phase 3 let any member remove any
-- addition, which phase 12's instantly joinable public groups turned into
-- "any stranger can empty the list". RLS filters rather than raises on
-- DELETE/UPDATE, so these read the row back instead of expecting an error.
select lives_ok(
  $$delete from list_items
    where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc'$$,
  'D''s delete of C''s addition runs without error'
);

select is(
  (select count(*)::int from list_items
   where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  1,
  'D (a plain member) cannot remove C''s addition from the group list'
);

update list_items set note = 'hijacked'
where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc';

select is(
  (select note from list_items
   where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  null::text,
  'D cannot edit the note on C''s addition'
);

-- The positive that makes the two negatives above mean something: D can
-- still write its own additions through the same two policies.
select lives_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '66666666-6666-6666-6666-666666666666',
           'dddddddd-dddd-dddd-dddd-dddddddddddd'
    from lists where owner_group_id = '99999999-9999-9999-9999-999999999999'$$,
  'control: D adds a second film to the group list'
);

update list_items set note = 'D''s own note'
where movie_id = '66666666-6666-6666-6666-666666666666'
  and added_by = 'dddddddd-dddd-dddd-dddd-dddddddddddd';

select is(
  (select note from list_items
   where movie_id = '66666666-6666-6666-6666-666666666666'
     and added_by = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  'D''s own note'::text,
  'control: D can edit the note on its own addition'
);

-- C created the group, so C is its moderator: C can remove D's addition,
-- and its own.
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

delete from list_items
where movie_id = '66666666-6666-6666-6666-666666666666'
  and added_by = 'dddddddd-dddd-dddd-dddd-dddddddddddd';

select is(
  (select count(*)::int from list_items
   where movie_id = '66666666-6666-6666-6666-666666666666'
     and added_by = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  0,
  'the group''s creator C can remove member D''s addition'
);

-- The creator's power is removal, not editing: C cannot rewrite D's words.
update list_items set note = 'rewritten by C'
where movie_id = '55555555-5555-5555-5555-555555555555'
  and added_by = 'dddddddd-dddd-dddd-dddd-dddddddddddd';

select is(
  (select note from list_items
   where movie_id = '55555555-5555-5555-5555-555555555555'
     and added_by = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  null::text,
  'the group''s creator cannot edit a member''s note'
);

select lives_ok(
  $$delete from list_items
    where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc'$$,
  'control: C removes its own addition'
);

select is(
  (select count(*)::int from list_items
   where added_by = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  0,
  'control: C''s delete of its own item actually landed'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

-- ------------------------------------------ D: tag weights (phase 4)
-- Tag weights are ratings in another shape, so SPEC §11 applies to them
-- unchanged: sharing a group must not expose them either. C has weights by now
-- (see fixtures), so the zero below is a real denial rather than an empty table.

select is(
  (select count(*)::int from user_tag_weights
   where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  0,
  'D cannot read group peer C''s tag weights'
);

-- No INSERT/UPDATE/DELETE grant and no such policy: the absence is the
-- enforcement, exactly as for the catalog tables and group_members. Nothing but
-- _rebuild_tag_weights can write here, so a weight is always the derived
-- function of that user's ratings -- including for the user themselves.
select throws_ok(
  $$insert into user_tag_weights (user_id, tag_id, weight)
    values ('dddddddd-dddd-dddd-dddd-dddddddddddd', 1, 99)$$,
  '42501',
  null,
  'D cannot write even its own tag weights directly'
);

select throws_ok(
  $$delete from user_tag_weights$$,
  '42501',
  null,
  'D cannot delete tag weights directly'
);

select lives_ok(
  $$insert into user_movie_status (user_id, movie_id, watched, rating)
    values ('dddddddd-dddd-dddd-dddd-dddddddddddd',
            '33333333-3333-3333-3333-333333333333', true, 'love')$$,
  'control: D rates a movie'
);

select results_eq(
  $$select hyped_percent, loved_percent
    from public.get_movie_vote_percentages(
      '33333333-3333-3333-3333-333333333333')$$,
  $$values (100, 67)$$,
  'global percentages round to the nearest whole percent'
);

-- The zero-argument wrapper, which is what app/status/actions.ts calls. It
-- reads auth.uid() internally: the only user it can rebuild is the caller.
select lives_ok(
  $$select public.rebuild_user_tag_weights()$$,
  'control: D rebuilds its own tag weights'
);

-- love +3 x genre 3 / 1 rated movie. A different number from C's -6 above, so
-- this also pins that the rebuild is per-caller rather than global.
select results_eq(
  $$select tag_id, weight::numeric from user_tag_weights
    where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'$$,
  $$values (1, 9::numeric)$$,
  'control: D''s own weights are exactly love 3 x genre 3 / 1 rated movie'
);

-- ------------------------------------- D: the recommender (phase 4)

-- Without this guard a member could pass any uuid as "present" and read a
-- stranger's taste back off the scores.
select throws_ok(
  $$select * from public.recommend_movies(
      '99999999-9999-9999-9999-999999999999',
      array['11111111-1111-1111-1111-111111111111']::uuid[])$$,
  '42501',
  null,
  'D cannot blend a non-member''s taste into the group''s picks'
);

-- The group list holds only 55555555 by now: C's 33333333 was added in the
-- fixtures and deleted a few assertions ago. Neither present member has watched
-- 55555555, so it is the one eligible candidate, and no group member has seen
-- it -- which is what §4.4's "Nobody here has seen it" reads.
select results_eq(
  $$select movie_id, seen_count from public.recommend_movies(
      '99999999-9999-9999-9999-999999999999',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            'dddddddd-dddd-dddd-dddd-dddddddddddd']::uuid[])$$,
  $$values ('55555555-5555-5555-5555-555555555555'::uuid, 0)$$,
  'control: D gets the group''s one eligible candidate, unseen by the group'
);

select lives_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '33333333-3333-3333-3333-333333333333',
           'dddddddd-dddd-dddd-dddd-dddddddddddd'
    from lists where owner_group_id = '99999999-9999-9999-9999-999999999999'$$,
  'control: D puts a movie it has watched back on the group list'
);

-- §4.2: excluded is anything ANY present member has watched. D watched
-- 33333333 in the control above, so re-listing it must not make it a candidate.
select results_eq(
  $$select movie_id from public.recommend_movies(
      '99999999-9999-9999-9999-999999999999',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            'dddddddd-dddd-dddd-dddd-dddddddddddd']::uuid[])$$,
  $$values ('55555555-5555-5555-5555-555555555555'::uuid)$$,
  'a movie a present member has watched is not a candidate'
);

-- §4.5's reroll: exclude the previous picks and recompute.
select is(
  (select count(*)::int from public.recommend_movies(
     '99999999-9999-9999-9999-999999999999',
     array['cccccccc-cccc-cccc-cccc-cccccccccccc',
           'dddddddd-dddd-dddd-dddd-dddddddddddd']::uuid[],
     array['55555555-5555-5555-5555-555555555555']::uuid[])),
  0,
  'reroll: an excluded movie is not returned again'
);

-- ---------------------------------------- D: widen_seeds (SPEC §4.2 widen)
-- Exercises supabase/migrations/20260809120000_widen_candidate_pool.sql.

-- movies and movie_external_ids are catalog tables -- authenticated holds
-- SELECT only (phase 0), so these fixtures need the superuser bypass, same as
-- the file's own top fixtures. reset role / set local role authenticated is
-- this file's established idiom for that (see e.g. lines 954-967).
reset role;

-- A second highly-rated group-list film, so the ordering assertion below has
-- two seeds whose score order and insertion order disagree: 33333333 was
-- inserted first but scores lower (C's hate cancels most of D's love) --
-- catching a fallback to insertion order rather than rating_score.
insert into movies (id, title, year) values
  ('88888888-8888-8888-8888-888888888888', 'Widely Loved Movie', 2019);

insert into movie_external_ids (movie_id, provider, external_id) values
  ('33333333-3333-3333-3333-333333333333', 'tmdb', 'movie-333'),
  ('88888888-8888-8888-8888-888888888888', 'tmdb', 'movie-888');

insert into list_items (list_id, movie_id, added_by)
select id, '88888888-8888-8888-8888-888888888888',
       'dddddddd-dddd-dddd-dddd-dddddddddddd'
from lists where owner_group_id = '99999999-9999-9999-9999-999999999999';

-- love+3 from both C and D, sum 6 -- versus 33333333's hate(-2)+love(3) = 1.
-- Both present members having watched it (a rating requires watched = true)
-- also keeps it out of `candidates`, same as 33333333 -- a seed is not
-- required to be an eligible candidate itself.
insert into user_movie_status (user_id, movie_id, watched, rating) values
  ('cccccccc-cccc-cccc-cccc-cccccccccccc',
   '88888888-8888-8888-8888-888888888888', true, 'love'),
  ('dddddddd-dddd-dddd-dddd-dddddddddddd',
   '88888888-8888-8888-8888-888888888888', true, 'love');

set local role authenticated;
set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

-- Positive control first, per this file's own house rule (line 4-9): a real
-- result before any negative on the same function. The group list now holds
-- three films (33333333, 55555555, 88888888); 55555555 is the only one
-- unwatched by a present member, so this is the same "one eligible candidate"
-- state the recommender block above already proved, computed independently by
-- widen_seeds -- which is what a page deciding whether to widen depends on.
select is(
  (select candidate_count from public.widen_seeds(
      '99999999-9999-9999-9999-999999999999',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            'dddddddd-dddd-dddd-dddd-dddddddddddd']::uuid[])),
  1,
  'control: widen_seeds counts the same one eligible candidate as recommend_movies'
);

select results_eq(
  $$select seed_external_ids from public.widen_seeds(
      '99999999-9999-9999-9999-999999999999',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            'dddddddd-dddd-dddd-dddd-dddddddddddd']::uuid[])$$,
  $$values (array['movie-888', 'movie-333']::text[])$$,
  'seeds come back ranked by rating weight (6 then 1), not insertion order'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$select * from public.widen_seeds(
      '99999999-9999-9999-9999-999999999999',
      array['dddddddd-dddd-dddd-dddd-dddddddddddd']::uuid[])$$,
  '42501',
  null,
  'non-member A cannot call widen_seeds for the group'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select throws_ok(
  $$select * from public.widen_seeds(
      '99999999-9999-9999-9999-999999999999',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            'dddddddd-dddd-dddd-dddd-dddddddddddd',
            '11111111-1111-1111-1111-111111111111']::uuid[])$$,
  '42501',
  null,
  'p_present containing a non-member is rejected, same guard as recommend_movies'
);

-- --------------------------- D: night_rejections (SPEC §4.5 "none of these")
-- Exercises supabase/migrations/20260809130000_none_of_these_log.sql. Still
-- impersonating D from the widen_seeds block above.

-- Positive controls first, per this file's own house rule. A bare insert
-- statement here would abort the whole file (not just fail one assertion) if
-- the with check policy were wrong, taking every assertion after it down --
-- so the insert itself is the first control, wrapped in lives_ok rather than
-- asserted as a side effect of a later select.
select lives_ok(
  $$insert into night_rejections (group_id, user_id, movie_id, mode) values
    ('99999999-9999-9999-9999-999999999999',
     'dddddddd-dddd-dddd-dddd-dddddddddddd',
     '33333333-3333-3333-3333-333333333333', 'home')$$,
  'control: D can log a rejection for a movie in their own group'
);

select is(
  (select count(*)::int from night_rejections
    where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  1,
  'control: D reads their own rejection back'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$insert into night_rejections (group_id, user_id, movie_id, mode) values
    ('99999999-9999-9999-9999-999999999999',
     '11111111-1111-1111-1111-111111111111',
     '33333333-3333-3333-3333-333333333333', 'home')$$,
  '42501',
  null,
  'non-member A cannot log a rejection for the group'
);

set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select throws_ok(
  $$insert into night_rejections (group_id, user_id, movie_id, mode) values
    ('99999999-9999-9999-9999-999999999999',
     'dddddddd-dddd-dddd-dddd-dddddddddddd',
     '33333333-3333-3333-3333-333333333333', 'home')$$,
  '42501',
  null,
  'C cannot log a rejection under D''s user_id'
);

select is(
  (select count(*)::int from night_rejections
    where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  0,
  'select_own: C cannot see D''s rejection, even as a fellow group member'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select throws_ok(
  $$delete from night_rejections where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'$$,
  '42501',
  null,
  'no delete grant: D cannot remove their own logged rejection -- it is a log, not a list'
);

-- -------------------------- C, E: remote-night lobby (SPEC §4.5 "remote nights")
-- Exercises supabase/migrations/20260809140000_remote_night_lobby.sql, reusing
-- the phase 11 fixtures: group 88888888... (C is owner via handle_new_group,
-- E is the explicit member), and the already-closed night 20202020....

-- D (left impersonated from the night_rejections block above) is not a
-- member of this group, so movie_nights_select_member would hide the fixture
-- row from a check run under D's claims -- switch to C, a real member, first.
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select is(
  (select closed_at is not null from movie_nights
    where id = '20202020-2020-2020-2020-202020202020'),
  true,
  'control: the phase 11 fixture night is closed (backfilled from held_at)'
);

-- Positive control first, per this file's own house rule -- and captured into
-- a temp table (the _deleted_group_list idiom above) rather than re-derived,
-- since there is no other way to name the row a security definer function
-- just created.
select lives_ok(
  $$create temp table _lobby_open as
    select public.open_movie_night(
      '88888888-8888-8888-8888-888888888888', 'home') as night_id$$,
  'control: C opens a remote night for their phase 11 group'
);

select is(
  (select closed_at from movie_nights where id = (select night_id from _lobby_open)),
  null::timestamptz,
  'the new lobby is open'
);

select is(
  (select count(*)::int from movie_night_attendees
    where movie_night_id = (select night_id from _lobby_open)),
  1,
  'the opener is the lobby''s only attendee so far'
);

select is(
  (select public.open_movie_night(
    '88888888-8888-8888-8888-888888888888', 'home')),
  (select night_id from _lobby_open),
  'idempotent: opening again returns the same lobby, not a second one'
);

set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select lives_ok(
  $$select public.join_movie_night((select night_id from _lobby_open))$$,
  'control: E, a fellow member, joins the open lobby'
);

select is(
  (select count(*)::int from movie_night_attendees
    where movie_night_id = (select night_id from _lobby_open)),
  2,
  'the roster now has both C and E'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$select public.open_movie_night(
      '88888888-8888-8888-8888-888888888888', 'home')$$,
  '42501',
  null,
  'non-member A cannot open a remote night for the group'
);

select throws_ok(
  $$select public.join_movie_night((select night_id from _lobby_open))$$,
  '42501',
  null,
  'non-member A cannot join the open lobby'
);

set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select lives_ok(
  $$select public.close_movie_night(
      (select night_id from _lobby_open),
      '33333333-3333-3333-3333-333333333333', 'theatre')$$,
  'control: E, an attendee, closes the lobby with the group''s pick'
);

select is(
  (select row(picked_movie_id, mode, closed_at is not null) from movie_nights
    where id = (select night_id from _lobby_open)),
  row('33333333-3333-3333-3333-333333333333'::uuid, 'theatre'::text, true),
  'closing sets picked_movie_id, mode and closed_at'
);

select is(
  (select count(*)::int from movie_night_attendees
    where movie_night_id = (select night_id from _lobby_open)),
  2,
  'closing does not rewrite the roster -- C and E are still both attendees'
);

select throws_ok(
  $$select public.join_movie_night((select night_id from _lobby_open))$$,
  '42501',
  null,
  'a closed night refuses a new joiner -- attendance there is a watch claim'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

-- ------------------------------------ D: onboarding and imports (phase 8)

select throws_ok(
  $$update profiles set onboarded_at = now()
    where id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'$$,
  '42501',
  null,
  'D cannot mark onboarding complete directly'
);

select lives_ok(
  $$update profiles
    set username = 'dee_test', region = 'IN'
    where id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'$$,
  'control: D can save its onboarding profile fields'
);

-- Public-launch hardening: the 18+ confirmation gates onboarding, and only
-- confirm_age() can set it.
select throws_ok(
  $$update profiles set age_confirmed_at = now()
    where id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'$$,
  '42501',
  null,
  'D cannot set its age confirmation directly'
);

select throws_ok(
  $$select public.complete_onboarding()$$,
  '22023',
  'age confirmation required',
  'onboarding cannot complete without the 18+ confirmation'
);

select lives_ok(
  $$select public.confirm_age()$$,
  'control: D confirms it is 18 or older'
);

select ok(
  (select age_confirmed_at is not null from profiles
   where id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  'confirm_age stamps the protected profile field'
);

select throws_ok(
  $$select public.complete_onboarding()$$,
  '22023',
  'five ratings required',
  'onboarding cannot complete with fewer than five ratings'
);

-- Insert the extra catalog rows outside RLS. The authenticated control below
-- still writes every status row through D's real policy.
reset role;

insert into movies (id, title, year) values
  ('80000001-0000-0000-0000-000000000001', 'Onboarding 1', 2001),
  ('80000002-0000-0000-0000-000000000002', 'Onboarding 2', 2002),
  ('80000003-0000-0000-0000-000000000003', 'Onboarding 3', 2003),
  ('80000004-0000-0000-0000-000000000004', 'Onboarding 4', 2004),
  ('80000005-0000-0000-0000-000000000005', 'Onboarding 5', 2005),
  ('80000006-0000-0000-0000-000000000006', 'Onboarding 6', 2006),
  ('80000007-0000-0000-0000-000000000007', 'Onboarding 7', 2007),
  ('80000008-0000-0000-0000-000000000008', 'Onboarding 8', 2008),
  ('80000009-0000-0000-0000-000000000009', 'Onboarding 9', 2009);

set local role authenticated;
set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select lives_ok(
  $$insert into user_movie_status (user_id, movie_id, watched, rating)
    select
      'dddddddd-dddd-dddd-dddd-dddddddddddd',
      id,
      true,
      'like'::movie_rating
    from movies
    where id::text in (
      '80000001-0000-0000-0000-000000000001',
      '80000002-0000-0000-0000-000000000002',
      '80000003-0000-0000-0000-000000000003',
      '80000004-0000-0000-0000-000000000004'
    )$$,
  'control: D can add four more ratings to reach the five-rating minimum'
);

select lives_ok(
  $$select public.complete_onboarding()$$,
  'control: D completes onboarding after five ratings'
);

select lives_ok(
  $$insert into user_movie_status (user_id, movie_id, watched, rating)
    select
      'dddddddd-dddd-dddd-dddd-dddddddddddd',
      id,
      true,
      'like'::movie_rating
    from movies
    where id::text in (
      '80000005-0000-0000-0000-000000000005',
      '80000006-0000-0000-0000-000000000006',
      '80000007-0000-0000-0000-000000000007',
      '80000008-0000-0000-0000-000000000008',
      '80000009-0000-0000-0000-000000000009'
    )$$,
  'control: D rates the remaining onboarding movies for downstream state'
);

select ok(
  (select onboarded_at is not null from profiles
   where id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  'onboarding completion stamps the protected profile field'
);

select lives_ok(
  $$insert into imports (id, user_id, source, total)
    values (
      'a8000000-0000-0000-0000-000000000001',
      'dddddddd-dddd-dddd-dddd-dddddddddddd',
      'imdb',
      2
    )$$,
  'control: D can create its own import'
);

select lives_ok(
  $$insert into import_rows (
      id, import_id, row_number, imdb_id, title, year, watched, rating
    ) values
      (
        'a8100000-0000-0000-0000-000000000001',
        'a8000000-0000-0000-0000-000000000001',
        1, 'tt-import-1', 'Imported Rating', 2020, true, 'love'
      ),
      (
        'a8100000-0000-0000-0000-000000000002',
        'a8000000-0000-0000-0000-000000000001',
        2, 'tt-import-2', 'Imported Watchlist', 2021, false, null
      )$$,
  'control: D can enqueue rows under its own import'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (select count(*)::int from imports
   where id = 'a8000000-0000-0000-0000-000000000001'),
  0,
  'A cannot read D''s import'
);

select is(
  (select count(*)::int from import_rows
   where import_id = 'a8000000-0000-0000-0000-000000000001'),
  0,
  'A cannot read D''s import rows'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select lives_ok(
  $$update imports set status = 'processing'
    where id = 'a8000000-0000-0000-0000-000000000001'$$,
  'control: D can start its own import'
);

select lives_ok(
  $$select public.apply_import_match(
      'a8100000-0000-0000-0000-000000000001',
      '55555555-5555-5555-5555-555555555555')$$,
  'control: D can apply a matched rating row'
);

select is(
  (select count(*)::int
   from list_items li
   join lists l on l.id = li.list_id
   where l.owner_user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'
     and li.movie_id = '55555555-5555-5555-5555-555555555555'),
  1,
  'an imported match is added to D''s personal list'
);

select results_eq(
  $$select watched, rating::text, watched_at
    from user_movie_status
    where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'
      and movie_id = '55555555-5555-5555-5555-555555555555'$$,
  $$values (true, 'love'::text, null::timestamptz)$$,
  'an imported rating wins and keeps its historical watch date unknown'
);

select lives_ok(
  $$select public.apply_import_match(
      'a8100000-0000-0000-0000-000000000002',
      '33333333-3333-3333-3333-333333333333')$$,
  'control: D can apply a matched watchlist row'
);

select results_eq(
  $$select watched, rating::text
    from user_movie_status
    where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'
      and movie_id = '33333333-3333-3333-3333-333333333333'$$,
  $$values (true, 'love'::text)$$,
  'a watchlist import does not downgrade an existing watched rating'
);

select is(
  (select public.finish_import(
    'a8000000-0000-0000-0000-000000000001')::text),
  'completed'::text,
  'a fully matched import completes'
);

select results_eq(
  $$select processed, matched, jsonb_array_length(unmatched_rows)
    from imports
    where id = 'a8000000-0000-0000-0000-000000000001'$$,
  $$values (2, 2, 0)$$,
  'the completed import records exact progress'
);

-- Reviewing what didn't match. Until 20261226070157_fix_import_review.sql
-- both ways of settling a title failed on their last statement.

select lives_ok(
  $$insert into imports (id, user_id, source, total)
    values ('a8000000-0000-0000-0000-000000000002',
            'dddddddd-dddd-dddd-dddd-dddddddddddd', 'letterboxd', 3)$$,
  'control: D can start a second import once the first is done'
);

select lives_ok(
  $$insert into import_rows (id, import_id, row_number, title, year, watched, rating) values
      ('a8200000-0000-0000-0000-000000000001', 'a8000000-0000-0000-0000-000000000002',
       1, 'Watched, never rated there', 2020, true, null),
      ('a8200000-0000-0000-0000-000000000002', 'a8000000-0000-0000-0000-000000000002',
       2, 'Needs a match', 2021, true, 'hate'),
      ('a8200000-0000-0000-0000-000000000003', 'a8000000-0000-0000-0000-000000000002',
       3, 'Not worth matching', 2022, true, null)$$,
  'control: D can enqueue the rows'
);

update imports set status = 'processing' where id = 'a8000000-0000-0000-0000-000000000002';

select lives_ok(
  $$select public.apply_import_match(
      'a8200000-0000-0000-0000-000000000001', '55555555-5555-5555-5555-555555555555')$$,
  'a watched title with no rating is applied'
);

select is(
  (select rating::text from user_movie_status
   where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'
     and movie_id = '55555555-5555-5555-5555-555555555555'),
  'love',
  'and does not erase the rating D already gave it'
);

update import_rows set status = 'unmatched'
where id in ('a8200000-0000-0000-0000-000000000002', 'a8200000-0000-0000-0000-000000000003');

select is(
  (select public.finish_import('a8000000-0000-0000-0000-000000000002')::text),
  'needs_review',
  'an import with leftovers waits for review'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$select public.dismiss_import_row('a8200000-0000-0000-0000-000000000003')$$,
  '42501', 'import row not found',
  'A cannot dismiss a title from D''s import'
);

select throws_ok(
  $$select public.apply_import_match(
      'a8200000-0000-0000-0000-000000000002', '33333333-3333-3333-3333-333333333333')$$,
  '42501', 'import row not found',
  'A cannot match one either'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select lives_ok(
  $$select public.apply_import_match(
      'a8200000-0000-0000-0000-000000000002', '33333333-3333-3333-3333-333333333333')$$,
  'D can choose the match for a leftover title'
);

select is(
  (select rating::text from user_movie_status
   where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'
     and movie_id = '33333333-3333-3333-3333-333333333333'),
  'hate',
  'and a rating that was imported still wins'
);

select results_eq(
  $$select status::text, processed, matched, jsonb_array_length(unmatched_rows)
    from imports where id = 'a8000000-0000-0000-0000-000000000002'$$,
  $$values ('needs_review'::text, 3, 2, 1)$$,
  'the import stays in review while a title is left'
);

select lives_ok(
  $$select public.apply_import_match(
      'a8200000-0000-0000-0000-000000000002', '33333333-3333-3333-3333-333333333333')$$,
  'choosing a match twice is harmless'
);

select lives_ok(
  $$select public.dismiss_import_row('a8200000-0000-0000-0000-000000000003')$$,
  'D can dismiss the other one'
);

select results_eq(
  $$select status::text, processed, matched, jsonb_array_length(unmatched_rows)
    from imports where id = 'a8000000-0000-0000-0000-000000000002'$$,
  $$values ('completed'::text, 3, 2, 0)$$,
  'settling the last title completes the import'
);

select throws_ok(
  $$select public.dismiss_import_row('a8200000-0000-0000-0000-000000000003')$$,
  '42501', 'import row not found',
  'a settled title cannot be dismissed again'
);

select throws_ok(
  $$select public.apply_import_match(
      'a8200000-0000-0000-0000-000000000003', '33333333-3333-3333-3333-333333333333')$$,
  '22023', 'import row dismissed',
  'or matched after being dismissed'
);

-- Closing the tab halfway through an upload used to block every later import.
insert into imports (id, user_id, source, total, created_at)
values ('a8000000-0000-0000-0000-000000000003', 'dddddddd-dddd-dddd-dddd-dddddddddddd',
        'imdb', 5, now() - interval '10 minutes');

select lives_ok(
  $$update imports set status = 'failed', error = 'interrupted'
    where user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd' and status = 'uploading'
      and created_at < now() - interval '2 minutes'$$,
  'D can give up on an interrupted upload, as createImport does'
);

-- ------------------------------------------------ theatre mode (phase 9)

-- Fresh movies, not the earlier fixture ones: 55555555 was imported as D's
-- watched rating a few assertions ago (see 'an imported match is added to
-- D''s personal list' above), which would make it ineligible as a theatre
-- candidate for D and mask what this block is actually testing. Written
-- outside RLS because movie_releases is a service-role-only cache with no
-- authenticated write path at all -- there is no other way to create a row.
reset role;

insert into movies (id, title, year) values
  ('90000001-0000-0000-0000-000000000001', 'Now Showing', 2026),
  ('90000002-0000-0000-0000-000000000002', 'Coming Soon', 2026);

insert into movie_releases (movie_id, region, release_date, release_type) values
  ('90000001-0000-0000-0000-000000000001', 'IN', '2026-07-25', 'theatrical'),
  ('90000002-0000-0000-0000-000000000002', 'IN', '2026-08-20', 'upcoming');

set local role authenticated;
set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

-- Positive control, load-bearing per phase 0's rule: no negative on a table
-- without a control proving a real read succeeds first.
select is(
  (select count(*)::int from movie_releases where region = 'IN'),
  2,
  'control: D can read the region release cache'
);

select throws_ok(
  $$insert into movie_releases (movie_id, region, release_date, release_type)
    values ('90000001-0000-0000-0000-000000000001', 'US', now()::date, 'theatrical')$$,
  '42501',
  null,
  'D cannot write to the release cache directly'
);

select throws_ok(
  $$update movie_releases set release_date = now()::date$$,
  '42501',
  null,
  'D cannot update the release cache directly'
);

select throws_ok(
  $$delete from movie_releases$$,
  '42501',
  null,
  'D cannot delete from the release cache directly'
);

-- Same membership guard as p_present, exercised through the new argument:
-- without it a caller could pass any uuid as "present" regardless of which
-- pool scored the picks.
select throws_ok(
  $$select * from public.recommend_movies(
      '99999999-9999-9999-9999-999999999999',
      array['11111111-1111-1111-1111-111111111111']::uuid[],
      '{}'::uuid[],
      array['90000001-0000-0000-0000-000000000001']::uuid[])$$,
  '42501',
  null,
  'D cannot blend a non-member''s taste into a theatre-mode pick either'
);

-- Neither fresh movie is on any list in this group, and p_candidates is
-- non-null -- so both coming back is what proves the caller-supplied set
-- overrides the group-list pool entirely, rather than merely filtering it.
select results_eq(
  $$select movie_id from public.recommend_movies(
      '99999999-9999-9999-9999-999999999999',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            'dddddddd-dddd-dddd-dddd-dddddddddddd']::uuid[],
      '{}'::uuid[],
      array['90000001-0000-0000-0000-000000000001',
            '90000002-0000-0000-0000-000000000002']::uuid[])
    order by movie_id$$,
  $$values ('90000001-0000-0000-0000-000000000001'::uuid),
           ('90000002-0000-0000-0000-000000000002'::uuid)$$,
  'p_candidates overrides the group-list pool with the caller-supplied set'
);

-- -------------------------------------------------------- leaving a group

-- This block switches request.jwt.claims but never the role, and it deliberately
-- ends with D impersonated and back in the group. Both matter: the delete block
-- below opens "still impersonating D" and reads `count(*) from groups` as D, so
-- a stray `reset role` or a left-over C impersonation here would surface as a
-- failure down there, looking unrelated.

-- The owner first, while we are switching claims anyway. Not throws_ok:
-- authenticated holds the DELETE grant on group_members now, so the
-- `role <> 'owner'` clause stops C by filtering the row out of the delete's
-- target set, silently. Non-vacuous -- C is still a member and can read the row.
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

delete from group_members
where group_id = '99999999-9999-9999-9999-999999999999'
  and user_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc';

select is(
  (select count(*)::int from group_members
   where group_id = '99999999-9999-9999-9999-999999999999'
     and user_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  1,
  'C, the group''s owner, cannot leave its own group'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select lives_ok(
  $$delete from group_members
    where group_id = '99999999-9999-9999-9999-999999999999'
      and user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'$$,
  'control: D, a member, can leave the group'
);

-- The user-visible consequence -- the group page 404s -- and self-controlling:
-- only a real D could have made the delete above succeed. Asserting this rather
-- than a row count read outside RLS is what keeps the block free of a role
-- switch; is_group_member being false here is equivalent to the row being gone.
select is(
  (select count(*)::int from groups
   where id = '99999999-9999-9999-9999-999999999999'),
  0,
  'after leaving, D can no longer read the group'
);

-- Leaving is recoverable, unlike deleting -- and this doubles as the fixture
-- restore the delete block below depends on. Wrapped in an assertion rather
-- than called bare: a naked `select` of a function would emit a row that is not
-- TAP. D rejoins with role = 'member', exactly as before.
select is(
  (select public.join_group_by_code('TESTCODE')),
  '99999999-9999-9999-9999-999999999999'::uuid,
  'D can rejoin after leaving'
);

-- The policy's other clause, isolated. C's negative above is stopped by
-- `role <> 'owner'` alone, so it says nothing about who may remove whom; D's
-- row is role = 'member', which passes that clause and leaves
-- `user_id = auth.uid()` as the only thing refusing C. That clause is the whole
-- of what keeps removing another member unbuilt -- and the owner has no more
-- power here than anyone else. A no-op, so the fixture survives for the delete
-- block below.
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

delete from group_members
where group_id = '99999999-9999-9999-9999-999999999999'
  and user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd';

select is(
  (select count(*)::int from group_members
   where group_id = '99999999-9999-9999-9999-999999999999'
     and user_id = 'dddddddd-dddd-dddd-dddd-dddddddddddd'),
  1,
  'C, the owner, cannot remove another member'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

-- ------------------------------------------------------- deleting a group

-- Still impersonating D: a member, so D can SELECT the group and therefore
-- count it -- unlike A, who is worth no delete negative here since
-- groups_select_member already pins that A cannot see the group at all.

delete from groups where id = '99999999-9999-9999-9999-999999999999';

-- Not throws_ok: authenticated now holds the DELETE grant (see this phase's
-- migration), so a non-owner is stopped by RLS filtering the row out of the
-- delete's target set, which is silent -- the same shape as "A cannot update
-- B's profile" above.
select is(
  (select count(*)::int from groups),
  1,
  'D (a member, not the owner) cannot delete the group'
);

-- The control the house rule requires: no negative above without a positive on
-- the same table. C is the creator.
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

-- Captured before the delete: once the group is gone, `lists` cascades away
-- too, and `list_items where list_id in (select ... from lists where
-- owner_group_id = ...)` would then match against an empty subquery and pass
-- vacuously, proving nothing about the cascade at all.
create temp table _deleted_group_list as
  select id from lists where owner_group_id = '99999999-9999-9999-9999-999999999999';

select lives_ok(
  $$delete from groups where id = '99999999-9999-9999-9999-999999999999'$$,
  'control: C, the group''s creator, can delete it'
);

-- Read outside RLS: a zero read as C would prove nothing once the delete has
-- removed C's own group_members row -- it would pass even if the cascade had
-- not fired. reset role is the idiom this file already uses to get back to the
-- superuser; `set local role postgres` is not valid here since authenticated is
-- not a member of that role.
reset role;

select is(
  (select count(*)::int from group_members
   where group_id = '99999999-9999-9999-9999-999999999999'),
  0,
  'cascade: deleting the group removes its membership'
);

select is(
  (select count(*)::int from lists
   where owner_group_id = '99999999-9999-9999-9999-999999999999'),
  0,
  'cascade: deleting the group removes its list'
);

select is(
  (select count(*)::int from list_items
   where list_id in (select id from _deleted_group_list)),
  0,
  'cascade: deleting the group removes its list''s items'
);

-- ------------------------------------------------------------ anon access

-- ----------------------------------------------------------- Phase 10 Social tests

-- Positives & Controls: E as itself
set local role authenticated;
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select is(
  (select count(*)::int from profiles where id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  1,
  'E reads F''s profile'
);

select is(
  (select count(*)::int from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  1,
  'E reads F''s followers-visibility list'
);

select is(
  (select count(*)::int from list_items li join lists l on l.id = li.list_id where l.owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  1,
  'E reads items from F''s followers-visibility list'
);

select is(
  (select count(*)::int from follows where follower_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'),
  1,
  'E reads its own follows row'
);

-- F as itself
set local role authenticated;
set local request.jwt.claims = '{"sub":"ffffffff-ffff-ffff-ffff-ffffffffffff","role":"authenticated"}';

select is(
  (select count(*)::int from blocks where blocker_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  1,
  'F reads its own blocks row'
);

select is(
  (select count(*)::int from list_hidden_from h join lists l on l.id = h.list_id where l.owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'F reads its own list_hidden_from rows'
);

-- A as itself (does not follow F)
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (select count(*)::int from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'A cannot read F''s list while it is followers'
);

select is(
  (select count(*)::int from list_items li join lists l on l.id = li.list_id where l.owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'A cannot read items from F''s followers list'
);

-- Switch F's list to public as postgres
reset role;
update lists set visibility = 'public' where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default;

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (select count(*)::int from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  1,
  'A reads F''s list once F sets it public'
);

select is(
  (select count(*)::int from list_items li join lists l on l.id = li.list_id where l.owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  1,
  'A reads items from F''s public list'
);

-- Switch F's list to private as postgres
reset role;
update lists set visibility = 'private' where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default;

set local role authenticated;
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select is(
  (select count(*)::int from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'Nobody but owner reads a private list (E gets 0)'
);

-- Restore F's list to public for remaining tests
reset role;
update lists set visibility = 'public' where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default;

-- E cannot write to F's list despite reading it
set local role authenticated;
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select throws_ok(
  $$insert into list_items (list_id, movie_id, added_by)
    select id, '55555555-5555-5555-5555-555555555555', 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'
    from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default$$,
  '42501',
  null,
  'E, who can read F''s list, cannot insert into it'
);

select is(
  (select count(*)::int from list_items li join lists l on l.id = li.list_id
   where l.owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and li.movie_id = '55555555-5555-5555-5555-555555555555'),
  0,
  'E insert on F''s list failed'
);

-- Both target the row the fixtures block already seeded onto F's default list
-- (movie 33333333), not an absent one -- otherwise a statement matching zero
-- rows would "pass" without ever exercising the policy.
--
-- No error, same as "A cannot update B's profile" above: list_items_update_via_list
-- / _delete_via_list are USING-clause policies. E can read this row (via
-- can_read_list), but does not own the list and shares no group with F, so the
-- write matches nothing -- it silently affects 0 rows rather than throwing.
update list_items set note = 'hacked'
where list_id = (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default)
  and movie_id = '33333333-3333-3333-3333-333333333333';

select is(
  (select note from list_items
   where list_id = (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default)
     and movie_id = '33333333-3333-3333-3333-333333333333'),
  null,
  'E, who can read F''s list, cannot update an item on it'
);

delete from list_items
where list_id = (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default)
  and movie_id = '33333333-3333-3333-3333-333333333333';

select is(
  (select count(*)::int from list_items
   where list_id = (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default)
     and movie_id = '33333333-3333-3333-3333-333333333333'),
  1,
  'E, who can read F''s list, cannot delete an item on it'
);

-- G as itself (G is blocked by F)
set local role authenticated;
set local request.jwt.claims = '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","role":"authenticated"}';

select is(
  (select count(*)::int from profiles where id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'G cannot read F''s profile (blocked)'
);

-- F as itself (reverse direction of block)
set local role authenticated;
set local request.jwt.claims = '{"sub":"ffffffff-ffff-ffff-ffff-ffffffffffff","role":"authenticated"}';

select is(
  (select count(*)::int from profiles where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
  0,
  'F cannot read G''s profile (symmetric block)'
);

-- G cannot read F's public list (block beats visibility)
set local role authenticated;
set local request.jwt.claims = '{"sub":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","role":"authenticated"}';

select is(
  (select count(*)::int from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'G cannot read F''s public list (block beats visibility)'
);

select is(
  (select count(*)::int from blocks where blocker_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'G cannot read the block row F created against them'
);

select is(
  (select count(*)::int from follows where follower_id = '11111111-1111-1111-1111-111111111111'),
  0,
  'A cannot read E->F follow edge'
);

select throws_ok(
  $$insert into follows (follower_id, followee_id) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ffffffff-ffff-ffff-ffff-ffffffffffff')$$,
  '42501',
  null,
  'G cannot follow F (is_blocked_with check)'
);

select throws_ok(
  $$insert into follows (follower_id, followee_id) values ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'ffffffff-ffff-ffff-ffff-ffffffffffff')$$,
  '42501',
  null,
  'A cannot insert a follow edge on behalf of E'
);

select throws_ok(
  $$insert into blocks (blocker_id, blocked_id) values ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222')$$,
  '42501',
  null,
  'Direct insert into blocks as authenticated fails'
);

select throws_ok(
  $$insert into list_hidden_from (list_id, user_id)
    select id, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee' from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default$$,
  '42501',
  null,
  'Direct insert into list_hidden_from as authenticated fails'
);

-- Test list_hidden_from filtering: insert row as postgres
reset role;
insert into list_hidden_from (list_id, user_id)
select id, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'
from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default;

set local role authenticated;
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select is(
  (select count(*)::int from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'With a list_hidden_from row for E on F''s public list, E gets 0 rows'
);

-- Test block_user procedure tearing down follow edges (last test mutating state)
set local role authenticated;
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select lives_ok(
  $$select block_user('ffffffff-ffff-ffff-ffff-ffffffffffff')$$,
  'E blocks F using block_user()'
);

select is(
  (select count(*)::int from follows where follower_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee' and followee_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff'),
  0,
  'E->F follow edge is torn down after block_user()'
);

-- anon holds no grant on these tables, so it is stopped one layer earlier than
-- RLS: the read is refused outright rather than returning an empty set.

set local role anon;
set local request.jwt.claims = '';

select throws_ok(
  $$select count(*) from profiles$$,
  '42501',
  null,
  'anon cannot read profiles'
);

select throws_ok(
  $$select count(*) from lists$$,
  '42501',
  null,
  'anon cannot read lists'
);

select throws_ok(
  $$select count(*) from user_tag_weights$$,
  '42501',
  null,
  'anon cannot read tag weights'
);

select throws_ok(
  $$select count(*) from ingest_inbox$$,
  '42501',
  null,
  'anon cannot read the ingest inbox'
);

-- /api/ingest is the one route reachable without a cookie (SPEC §5), so this is
-- the assertion that the token table is still not reachable *through* it: the
-- route holds the service-role key, and anon holds nothing.
select throws_ok(
  $$select count(*) from ingest_tokens$$,
  '42501',
  null,
  'anon cannot read ingest tokens'
);

select throws_ok(
  $$select * from public.get_movie_vote_percentages(
      '33333333-3333-3333-3333-333333333333')$$,
  '42501',
  null,
  'anon cannot read global vote percentages'
);

select throws_ok(
  $$select count(*) from imports$$,
  '42501',
  null,
  'anon cannot read imports'
);

select throws_ok(
  $$select count(*) from import_rows$$,
  '42501',
  null,
  'anon cannot read import rows'
);

select throws_ok(
  $$select count(*) from follows$$,
  '42501',
  null,
  'anon cannot read follows'
);

select throws_ok(
  $$select count(*) from blocks$$,
  '42501',
  null,
  'anon cannot read blocks'
);

select throws_ok(
  $$select count(*) from list_hidden_from$$,
  '42501',
  null,
  'anon cannot read list hidden-from rows'
);

-- -------------------------------------------------------- Phase 11 RLS tests

-- 1. reports
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
set local role authenticated;

select is(
  (select count(*) from reports where reporter_id = '11111111-1111-1111-1111-111111111111'),
  1::bigint,
  'reporter can read own report'
);

select is(
  (select count(*) from reports where reporter_id = '22222222-2222-2222-2222-222222222222'),
  0::bigint,
  'user A cannot read user B report'
);

set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222","role":"authenticated"}';

select lives_ok(
  $$insert into reports (reporter_id, target_type, target_id, reason) values ('22222222-2222-2222-2222-222222222222', 'user', '11111111-1111-1111-1111-111111111111', 'Abuse report')$$,
  'user B can insert their own report'
);

select throws_ok(
  $$update reports set reason = 'Changed' where id = '10101010-1010-1010-1010-101010101010'$$,
  '42501',
  null,
  'authenticated user cannot update reports'
);

-- 1a. Post-review fix: 'list_item' reports need target_movie_id, since
-- list_items has no single-column id -- the original schema let a 'list_item'
-- report name only a list_id, and app/moderation/actions.ts's delete on that
-- shape removed every item in the list instead of one note.
select throws_ok(
  $$insert into reports (reporter_id, target_type, target_id, reason)
    values ('22222222-2222-2222-2222-222222222222', 'list_item',
            (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default),
            'Bad note')$$,
  '23514',
  null,
  'list_item report without target_movie_id is rejected by the check constraint'
);

select lives_ok(
  $$insert into reports (reporter_id, target_type, target_id, target_movie_id, reason)
    values ('22222222-2222-2222-2222-222222222222', 'list_item',
            (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default),
            '33333333-3333-3333-3333-333333333333', 'Bad note on movie A')$$,
  'list_item report with target_movie_id succeeds'
);

-- The bug this fixes: two different notes in the same list used to share one
-- target_id with no way to tell them apart, so the second report in a list
-- was silently swallowed as a duplicate (23505) rather than recorded. With
-- target_movie_id in the unique index, a second note in the same list is a
-- distinct target and must be reportable.
select lives_ok(
  $$insert into reports (reporter_id, target_type, target_id, target_movie_id, reason)
    values ('22222222-2222-2222-2222-222222222222', 'list_item',
            (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default),
            '55555555-5555-5555-5555-555555555555', 'Bad note on movie B')$$,
  'a second, different list_item report in the same list is not treated as a duplicate'
);

-- A true duplicate -- same reporter, same list, same movie -- is still caught
-- by the widened unique index. NULLS NOT DISTINCT is what makes this
-- assertion, and the equivalent one for 'user'/'list' reports, mean anything:
-- without it every NULL target_movie_id would compare as distinct and this
-- insert would succeed instead of violating the index.
select throws_ok(
  $$insert into reports (reporter_id, target_type, target_id, target_movie_id, reason)
    values ('22222222-2222-2222-2222-222222222222', 'list_item',
            (select id from lists where owner_user_id = 'ffffffff-ffff-ffff-ffff-ffffffffffff' and is_default),
            '33333333-3333-3333-3333-333333333333', 'Reporting the same note again')$$,
  '23505',
  null,
  'a true duplicate list_item report (same list, same movie) is still rejected'
);

-- 2. movie_nights & movie_night_attendees
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select is(
  (select count(*) from movie_nights where id = '20202020-2020-2020-2020-202020202020'),
  1::bigint,
  'group member can read movie night'
);

select is(
  (select count(*) from movie_night_attendees where movie_night_id = '20202020-2020-2020-2020-202020202020'),
  2::bigint,
  'group member can read movie night attendees'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (select count(*) from movie_nights where id = '20202020-2020-2020-2020-202020202020'),
  0::bigint,
  'non-member cannot read movie night'
);

select is(
  (select count(*) from movie_night_attendees where movie_night_id = '20202020-2020-2020-2020-202020202020'),
  0::bigint,
  'non-member cannot read movie night attendees'
);

select throws_ok(
  $$insert into movie_nights (group_id, mode, created_by) values ('99999999-9999-9999-9999-999999999999', 'home', '11111111-1111-1111-1111-111111111111')$$,
  '42501',
  null,
  'authenticated user cannot directly insert into movie_nights'
);

-- 3. watch_confirmations
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select is(
  (select count(*) from watch_confirmations where user_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc'),
  1::bigint,
  'user can read own watch confirmation'
);

select is(
  (select count(*) from watch_confirmations where user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'),
  0::bigint,
  'co-attendee row is not readable'
);

-- Unauthorized update touches zero rows: USING clause filters it out
update watch_confirmations set status = 'confirmed' where user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee';

set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select is(
  (select status from watch_confirmations where user_id = 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'),
  'pending'::text,
  'unauthorized update targeting another user row changes nothing'
);

-- 4. notification_prefs
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (select count(*) from notification_prefs where user_id = '11111111-1111-1111-1111-111111111111'),
  1::bigint,
  'user can read own notification_prefs'
);

select is(
  (select count(*) from notification_prefs where user_id = '22222222-2222-2222-2222-222222222222'),
  0::bigint,
  'user cannot read another user notification_prefs'
);

-- 5. push_subscriptions
select is(
  (select count(*) from push_subscriptions where user_id = '11111111-1111-1111-1111-111111111111'),
  1::bigint,
  'user can read own push_subscriptions'
);

select is(
  (select count(*) from push_subscriptions where user_id = '22222222-2222-2222-2222-222222222222'),
  0::bigint,
  'user cannot read another user push_subscriptions'
);

-- Anon negatives for Phase 11 tables
set local role anon;
reset "request.jwt.claims";

select throws_ok(
  $$select count(*) from reports$$,
  '42501',
  null,
  'anon cannot read reports'
);

select throws_ok(
  $$select count(*) from movie_nights$$,
  '42501',
  null,
  'anon cannot read movie_nights'
);

select throws_ok(
  $$select count(*) from movie_night_attendees$$,
  '42501',
  null,
  'anon cannot read movie_night_attendees'
);

select throws_ok(
  $$select count(*) from watch_confirmations$$,
  '42501',
  null,
  'anon cannot read watch_confirmations'
);

select throws_ok(
  $$select count(*) from notification_prefs$$,
  '42501',
  null,
  'anon cannot read notification_prefs'
);

select throws_ok(
  $$select count(*) from push_subscriptions$$,
  '42501',
  null,
  'anon cannot read push_subscriptions'
);

reset role;

-- ------------------------------------------------------------- Phase 12 tests

-- 1. Control -- after a hype vote is written to user_movie_status for actor A,
-- A can select exactly one hype_history row for that movie with resolved_rating is null.
insert into user_movie_status (user_id, movie_id, hype)
values ('11111111-1111-1111-1111-111111111111', '33333333-3333-3333-3333-333333333333', 'superhyped')
on conflict (user_id, movie_id) do update set hype = 'superhyped', watched = false, rating = null;

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111"}';

select is(
  (select count(*) from hype_history
   where movie_id = '33333333-3333-3333-3333-333333333333'
     and hype = 'superhyped'
     and resolved_rating is null),
  1::bigint,
  'A can read own hype_history open prediction'
);

-- 2. A cannot see B's hype_history rows (0 rows).
set local role authenticated;
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222"}';

select is(
  (select count(*) from hype_history
   where user_id = '11111111-1111-1111-1111-111111111111'),
  0::bigint,
  'B cannot see A hype_history rows'
);

-- 3. authenticated has no INSERT grant -- a direct insert into hype_history throws 42501.
select throws_ok(
  $$insert into hype_history (user_id, movie_id, hype) values ('22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333', 'hyped')$$,
  '42501',
  null,
  'authenticated has no INSERT grant on hype_history'
);

-- 4. anon cannot read hype_history -- throws 42501.
set local role anon;
reset "request.jwt.claims";

select throws_ok(
  $$select count(*) from hype_history$$,
  '42501',
  null,
  'anon cannot read hype_history'
);

reset role;

-- 5. Resolution -- set watched = true then rating = 'love' for A's movie;
-- the open row now has resolved_rating = 'love' and there is still exactly 1 row for that (user, movie).
update user_movie_status
   set watched = true, rating = 'love', hype = null
 where user_id = '11111111-1111-1111-1111-111111111111'
   and movie_id = '33333333-3333-3333-3333-333333333333';

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111"}';

select is(
  (select count(*) from hype_history
   where movie_id = '33333333-3333-3333-3333-333333333333'
     and resolved_rating = 'love'),
  1::bigint,
  'resolution sets resolved_rating on the open row'
);

reset role;

-- 6. Re-hyping -- two successive hype votes on an unresolved movie leave exactly one open row, carrying the second value.
insert into user_movie_status (user_id, movie_id, hype)
values ('11111111-1111-1111-1111-111111111111', '55555555-5555-5555-5555-555555555555', 'dont_care')
on conflict (user_id, movie_id) do update set hype = 'dont_care', watched = false, rating = null;

update user_movie_status
   set hype = 'hyped'
 where user_id = '11111111-1111-1111-1111-111111111111'
   and movie_id = '55555555-5555-5555-5555-555555555555';

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111"}';

select is(
  (select count(*) from hype_history
   where movie_id = '55555555-5555-5555-5555-555555555555'
     and resolved_rating is null
     and hype = 'hyped'),
  1::bigint,
  're-hyping replaces open prediction leaving exactly one open row with updated value'
);

reset role;

-- 7. Re-rating after resolution -- change that rating from love to like;
-- the same row now reads like, and there is still exactly one row for the pair.
update user_movie_status
   set rating = 'like'
 where user_id = '11111111-1111-1111-1111-111111111111'
   and movie_id = '33333333-3333-3333-3333-333333333333';

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111"}';

select is(
  (select count(*) from hype_history
   where movie_id = '33333333-3333-3333-3333-333333333333'
     and resolved_rating = 'like'),
  1::bigint,
  're-rating updates resolved_rating on the resolved row'
);

-- Joinable groups assertions (10)

reset role;
-- Create a public group as C and an invite-only group as C
insert into groups (id, name, invite_code, created_by, visibility) values
  ('44444444-4444-4444-4444-444444444444', 'Public Group', 'PUBCODE',
   'cccccccc-cccc-cccc-cccc-cccccccccccc', 'public'),
  ('77777777-7777-7777-7777-777777777770', 'Private Group', 'PRIVCODE',
   'cccccccc-cccc-cccc-cccc-cccccccccccc', 'invite');

-- 8. A non-member selecting the public group directly from groups gets 0 rows (policy not widened)
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111"}';

select is(
  (select count(*) from groups where id = '44444444-4444-4444-4444-444444444444'),
  0::bigint,
  'non-member selecting public group directly from groups table gets 0 rows'
);

-- 9. public_groups() returns the public group to a non-member.
select is(
  (select count(*) from public_groups(20) where id = '44444444-4444-4444-4444-444444444444'),
  1::bigint,
  'public_groups() returns the public group to non-members'
);

-- 10. public_groups() does not return an invite-only group.
select is(
  (select count(*) from public_groups(20) where id = '77777777-7777-7777-7777-777777777770'),
  0::bigint,
  'public_groups() does not return invite-only groups'
);

-- 11. public_groups() does not expose the invite code.
select throws_ok(
  $$select invite_code from public_groups(20)$$,
  '42703',
  null,
  'public_groups() does not expose invite_code'
);

-- 12. join_public_group(<public group>) returns group id and group_members row exists.
select is(
  (select join_public_group('44444444-4444-4444-4444-444444444444')),
  '44444444-4444-4444-4444-444444444444'::uuid,
  'join_public_group on public group returns group id'
);

select is(
  (select count(*) from group_members
   where group_id = '44444444-4444-4444-4444-444444444444'
     and user_id = '11111111-1111-1111-1111-111111111111'),
  1::bigint,
  'join_public_group on public group inserts a group_members row'
);

-- 13. join_public_group(<invite-only group>) returns null and inserts nothing.
select is(
  (select join_public_group('77777777-7777-7777-7777-777777777770')),
  null::uuid,
  'join_public_group on invite-only group returns null'
);

-- Checked as postgres, not A: A is not a peer of this group, so
-- group_members_select_peers would hide any row here regardless of whether
-- one exists, making the count trivially 0 either way under RLS.
reset role;

select is(
  (select count(*) from group_members
   where group_id = '77777777-7777-7777-7777-777777777770'
     and user_id = '11111111-1111-1111-1111-111111111111'),
  0::bigint,
  'join_public_group on invite-only group inserts nothing'
);

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111"}';

-- 14. set_group_visibility called by a non-owner member returns false and value is unchanged.
-- Actor A is now a member of Public Group (from join_public_group above), but not owner.
select is(
  (select set_group_visibility('44444444-4444-4444-4444-444444444444', 'invite')),
  false,
  'non-owner cannot set_group_visibility'
);

-- 15. A direct update groups set name = ... by the owner throws 42501.
set local role authenticated;
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc"}';

select throws_ok(
  $$update groups set name = 'Renamed Group' where id = '44444444-4444-4444-4444-444444444444'$$,
  '42501',
  null,
  'direct update on groups throws 42501 for owner'
);

reset role;

-- ------------------------------ prune_catalog (TMDB's 6-month cache limit)
-- 20260924120000_catalog_refresh.sql. Fixtures are backdated rather than
-- waiting a day: now() is fixed for the whole transaction, so "older than a
-- day" has to be written into the rows. Explicit tag ids, because the phase 0
-- fixture above inserts tags (id 1) without advancing tags_id_seq.

insert into movies (id, title, fetched_at) values
  ('0e000000-0000-0000-0000-000000000001', 'Orphan, old',       now() - interval '2 days'),
  ('0e000000-0000-0000-0000-000000000002', 'Orphan, new',       now()),
  ('0e000000-0000-0000-0000-000000000003', 'Orphan, on a list', now() - interval '2 days'),
  ('0e000000-0000-0000-0000-000000000004', 'Mapped, old',       now() - interval '2 days');

insert into movie_external_ids (movie_id, provider, external_id) values
  ('0e000000-0000-0000-0000-000000000004', 'tmdb', 'movie-900000004');

insert into list_items (list_id, movie_id, added_by)
select id, '0e000000-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111'
from lists where owner_user_id = '11111111-1111-1111-1111-111111111111' and is_default;

insert into tags (id, tag_type, tag_value, fetched_at) values
  (9001, 'keyword', 'prune test: orphan, old', now() - interval '2 days'),
  (9002, 'keyword', 'prune test: orphan, new', now()),
  (9003, 'keyword', 'prune test: in use, old', now() - interval '2 days');

insert into movie_tags (movie_id, tag_id) values
  ('0e000000-0000-0000-0000-000000000004', 9003);

insert into movie_releases (movie_id, region, release_date, release_type, fetched_at) values
  ('0e000000-0000-0000-0000-000000000004', 'ZZ', null, 'theatrical', now() - interval '200 days'),
  ('0e000000-0000-0000-0000-000000000004', 'ZY', null, 'theatrical', now());

select is(
  public.prune_catalog(now() - interval '180 days'),
  '{"releases": 1, "orphan_movies": 1, "orphan_tags": 1}'::jsonb,
  'prune_catalog deletes one stale release, one orphan movie and one orphan tag'
);

select is(
  (select count(*) from movies where id = '0e000000-0000-0000-0000-000000000001'),
  0::bigint,
  'prune_catalog deletes an unmapped, unreferenced movie older than a day'
);

select is(
  (select count(*) from movies where id = '0e000000-0000-0000-0000-000000000002'),
  1::bigint,
  'prune_catalog keeps an unmapped movie younger than a day (cacheMovie may be mid-write)'
);

-- The load-bearing negative: an orphan is never supposed to be referenced, but
-- if one ever is, deleting it would cascade into a user's list.
select is(
  (select count(*) from movies where id = '0e000000-0000-0000-0000-000000000003'),
  1::bigint,
  'prune_catalog keeps an unmapped movie that is on a list'
);

select is(
  (select count(*) from movies where id = '0e000000-0000-0000-0000-000000000004'),
  1::bigint,
  'prune_catalog keeps a mapped movie however old (refreshing it is refresh.ts''s job)'
);

select is(
  (select count(*) from tags where id = 9001),
  0::bigint,
  'prune_catalog deletes a tag no movie uses, older than a day'
);

select is(
  (select count(*) from tags where id = 9002),
  1::bigint,
  'prune_catalog keeps an unused tag younger than a day (cacheMovie may be mid-write)'
);

select is(
  (select count(*) from tags where id = 9003),
  1::bigint,
  'prune_catalog keeps a tag a movie still uses'
);

select is(
  (select array_agg(region) from movie_releases
   where movie_id = '0e000000-0000-0000-0000-000000000004'),
  array['ZY']::text[],
  'prune_catalog deletes only the release row older than the cutoff'
);

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111"}';

select throws_ok(
  $$select public.prune_catalog(now())$$,
  '42501',
  null,
  'authenticated cannot call prune_catalog'
);

set local role anon;
set local request.jwt.claims = '';

select throws_ok(
  $$select public.prune_catalog(now())$$,
  '42501',
  null,
  'anon cannot call prune_catalog'
);

reset role;

-- ------------------------------------ lobby expiry (12 hours, SPEC §4.5)
-- 20260924130000_lobby_expiry.sql. Group 88888888's earlier lobby was closed
-- by the block above, so the group has no open lobby here. The expired lobby
-- is inserted as postgres with a backdated held_at, since now() is fixed for
-- the whole transaction.

insert into movie_nights (id, group_id, mode, held_at, created_by, closed_at) values
  ('ab000000-0000-0000-0000-000000000001', '88888888-8888-8888-8888-888888888888',
   'home', now() - interval '13 hours', 'cccccccc-cccc-cccc-cccc-cccccccccccc', null);
insert into movie_night_attendees (movie_night_id, user_id) values
  ('ab000000-0000-0000-0000-000000000001', 'cccccccc-cccc-cccc-cccc-cccccccccccc');

set local role authenticated;
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select throws_ok(
  $$select public.join_movie_night('ab000000-0000-0000-0000-000000000001')$$,
  '42501',
  'this night is no longer open',
  'a member cannot join a lobby opened more than 12 hours ago'
);

set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select throws_ok(
  $$select public.close_movie_night('ab000000-0000-0000-0000-000000000001',
      '33333333-3333-3333-3333-333333333333', 'home')$$,
  '42501',
  'this lobby has expired',
  'an attendee cannot log a pick against an expired lobby'
);

-- A non-member's call is refused before open_movie_night's delete runs, so
-- it can't clear another group's lobby, expired or not.
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$select public.open_movie_night('88888888-8888-8888-8888-888888888888', 'home')$$,
  '42501',
  null,
  'non-member A is refused open_movie_night on the expired lobby''s group'
);

reset role;

select is(
  (select count(*)::int from movie_nights where id = 'ab000000-0000-0000-0000-000000000001'),
  1,
  'the non-member''s refused call left the expired lobby in place'
);

set local role authenticated;
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select lives_ok(
  $$create temp table _lobby_fresh as
    select public.open_movie_night(
      '88888888-8888-8888-8888-888888888888', 'home') as night_id$$,
  'control: C starts a new remote night while an expired one is still open'
);

select isnt(
  (select night_id from _lobby_fresh),
  'ab000000-0000-0000-0000-000000000001'::uuid,
  'open_movie_night hands back a new lobby, not the expired one'
);

reset role;

select is(
  (select count(*)::int from movie_nights where id = 'ab000000-0000-0000-0000-000000000001'),
  0,
  'the expired lobby is deleted when the group opens a new one'
);

select is(
  (select count(*)::int from movie_night_attendees
    where movie_night_id = 'ab000000-0000-0000-0000-000000000001'),
  0,
  'the expired lobby''s old roster goes with it'
);

-- The boundary from the other side: 11 hours is still open. Without this, a
-- function that expired every lobby on sight would pass everything above.
update movie_nights set held_at = now() - interval '11 hours'
where id = (select night_id from _lobby_fresh);

set local role authenticated;
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select is(
  (select public.open_movie_night('88888888-8888-8888-8888-888888888888', 'home')),
  (select night_id from _lobby_fresh),
  'an 11-hour-old lobby is still open: opening again returns it'
);

set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select lives_ok(
  $$select public.join_movie_night((select night_id from _lobby_fresh))$$,
  'a member can still join an 11-hour-old lobby'
);

reset role;

-- ------------------------------------ rate limits (public-launch hardening)
-- consume_rate_limit is the only path into rate_limit_hits, and the budgets
-- live inside it. now() is fixed for the whole transaction, so every call
-- below lands in the same window: the boundary test is deterministic.

set local role authenticated;
set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select throws_ok(
  $$select public.consume_rate_limit('made_up_bucket')$$,
  '22023',
  null,
  'an unknown bucket is refused rather than counted'
);

-- widen's budget is 20 per minute: 20 calls pass, the 21st is refused.
select is(
  (select bool_and(public.consume_rate_limit('widen')) from generate_series(1, 20)),
  true,
  'control: D''s first 20 widen calls in a window are allowed'
);

select is(
  public.consume_rate_limit('widen'),
  false,
  'D''s 21st widen call in the same window is refused'
);

-- Budgets are per user: D using up widen leaves E's untouched.
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select is(
  public.consume_rate_limit('widen'),
  true,
  'E''s widen budget is independent of D''s'
);

select throws_ok(
  $$select count(*) from rate_limit_hits$$,
  '42501',
  null,
  'E cannot read the rate limit counters directly'
);

select throws_ok(
  $$delete from rate_limit_hits$$,
  '42501',
  null,
  'E cannot reset the rate limit counters directly'
);

reset role;
set local role anon;

select throws_ok(
  $$select public.consume_rate_limit('search')$$,
  '42501',
  null,
  'anon cannot call consume_rate_limit'
);

reset role;

-- log_movie_night counts against 'night' (10 an hour). Fill E's budget for
-- this window as postgres rather than logging ten nights, then check the
-- eleventh is refused.
insert into rate_limit_hits (user_id, bucket, window_start, hits)
values ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'night',
        to_timestamp(floor(extract(epoch from now()) / 3600) * 3600), 10)
on conflict (user_id, bucket, window_start) do update set hits = 10;

set local role authenticated;
set local request.jwt.claims = '{"sub":"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee","role":"authenticated"}';

select throws_ok(
  $$select public.log_movie_night(
      '88888888-8888-8888-8888-888888888888', 'home',
      '55555555-5555-5555-5555-555555555555',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc']::uuid[])$$,
  'P0429',
  null,
  'log_movie_night refuses once the caller''s hourly night budget is spent'
);

-- The positive for the line above: C, with budget left, logs the same night.
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select lives_ok(
  $$select public.log_movie_night(
      '88888888-8888-8888-8888-888888888888', 'home',
      '55555555-5555-5555-5555-555555555555',
      array['eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee']::uuid[])$$,
  'control: a member with night budget left can still log a night'
);

reset role;

-- ------------------------- public-group nights (20260925063651_public_group_nights.sql)
-- A stranger (A) in a group that has been public must not be able to read a
-- member's (C's) taste or watch history back off the picker. C's data enters
-- a night only through a lobby C joined, and only for someone who is in it.

insert into movies (id, title, year) values
  ('b1000000-0000-0000-0000-000000000001', 'Public List Film', 2020),
  ('b1000000-0000-0000-0000-000000000002', 'Film C Has Watched', 2021),
  ('b1000000-0000-0000-0000-000000000003', 'Widened Film', 2022);

-- handle_new_group makes C the owner and creates the group list.
insert into groups (id, name, invite_code, created_by, visibility) values
  ('b2000000-0000-0000-0000-000000000001', 'Strangers Welcome', 'STRANGERS',
   'cccccccc-cccc-cccc-cccc-cccccccccccc', 'public');

insert into group_members (group_id, user_id) values
  ('b2000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111');

insert into list_items (list_id, movie_id, added_by)
select l.id, m.id, 'cccccccc-cccc-cccc-cccc-cccccccccccc'
from lists l,
     (values ('b1000000-0000-0000-0000-000000000001'::uuid),
             ('b1000000-0000-0000-0000-000000000002'::uuid)) as m (id)
where l.owner_group_id = 'b2000000-0000-0000-0000-000000000001';

insert into user_movie_status (user_id, movie_id, watched, rating) values
  ('cccccccc-cccc-cccc-cccc-cccccccccccc',
   'b1000000-0000-0000-0000-000000000002', true, 'love');

select isnt(
  (select opened_to_public_at from groups where id = 'b2000000-0000-0000-0000-000000000001'),
  null::timestamptz,
  'creating a group as public stamps opened_to_public_at'
);

-- The owner flips it back. The stranger is still a member, so the rule has to
-- hold anyway -- every assertion below runs against the flipped group.
update groups set visibility = 'invite'
where id = 'b2000000-0000-0000-0000-000000000001';

select isnt(
  (select opened_to_public_at from groups where id = 'b2000000-0000-0000-0000-000000000001'),
  null::timestamptz,
  'flipping back to invite-only keeps the stamp'
);

update groups set opened_to_public_at = null
where id = 'b2000000-0000-0000-0000-000000000001';

select isnt(
  (select opened_to_public_at from groups where id = 'b2000000-0000-0000-0000-000000000001'),
  null::timestamptz,
  'even a direct update can''t clear the stamp'
);

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select is(
  (select opened_to_public_at is not null from groups
   where id = 'b2000000-0000-0000-0000-000000000001'),
  true,
  'control: a member can read the stamp (the night page decides its UI from it)'
);

-- Positive control before the negatives: picking for yourself alone works.
select is(
  (select count(*)::int from public.recommend_movies(
     'b2000000-0000-0000-0000-000000000001',
     array['11111111-1111-1111-1111-111111111111']::uuid[])),
  2,
  'control: the stranger can run the picker for themselves alone'
);

-- C watched this film. Counting the whole membership, "Nobody here has seen
-- it" would vanish and tell A so.
select is(
  (select seen_count from public.recommend_movies(
     'b2000000-0000-0000-0000-000000000001',
     array['11111111-1111-1111-1111-111111111111']::uuid[])
   where movie_id = 'b1000000-0000-0000-0000-000000000002'),
  0,
  'in a public group seen_count counts present members only, so absent members'' watches don''t leak'
);

select throws_ok(
  $$select * from public.recommend_movies(
      'b2000000-0000-0000-0000-000000000001',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc']::uuid[])$$,
  '42501',
  null,
  'a stranger cannot run the picker on a member alone'
);

select throws_ok(
  $$select * from public.recommend_movies(
      'b2000000-0000-0000-0000-000000000001',
      array['11111111-1111-1111-1111-111111111111',
            'cccccccc-cccc-cccc-cccc-cccccccccccc']::uuid[])$$,
  '42501',
  null,
  'a stranger cannot mark a member present without a lobby'
);

select throws_ok(
  $$select * from public.widen_seeds(
      'b2000000-0000-0000-0000-000000000001',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc']::uuid[])$$,
  '42501',
  null,
  'a stranger cannot read a member''s top-rated films through widen_seeds'
);

-- p_extra (part 2): scored on top of the group list, not instead of it.
select is(
  (select count(*)::int from public.recommend_movies(
     'b2000000-0000-0000-0000-000000000001',
     array['11111111-1111-1111-1111-111111111111']::uuid[],
     p_extra => array['b1000000-0000-0000-0000-000000000003']::uuid[])),
  3,
  'p_extra adds widened titles to the group list pool rather than replacing it'
);

-- C opens a lobby. A isn't in it yet, so still can't count C.
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select lives_ok(
  $$create temp table _public_lobby as
    select public.open_movie_night(
      'b2000000-0000-0000-0000-000000000001', 'home') as night_id$$,
  'control: C opens a remote night in the public group'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$select * from public.recommend_movies(
      'b2000000-0000-0000-0000-000000000001',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc']::uuid[])$$,
  '42501',
  null,
  'watching a lobby from outside it doesn''t let a stranger read its attendees'
);

select lives_ok(
  $$select public.join_movie_night((select night_id from _public_lobby))$$,
  'control: A joins the lobby'
);

-- Both chose to be in this night, so both are counted. C's watched film drops
-- out, as it would in any night C is at.
select results_eq(
  $$select movie_id from public.recommend_movies(
      'b2000000-0000-0000-0000-000000000001',
      array['11111111-1111-1111-1111-111111111111',
            'cccccccc-cccc-cccc-cccc-cccccccccccc']::uuid[])$$,
  $$values ('b1000000-0000-0000-0000-000000000001'::uuid)$$,
  'once both have joined the lobby, the picker counts them both'
);

reset role;

-- An expired lobby doesn't count, same 12 hours as lib/lobby.ts.
update movie_nights set held_at = now() - interval '13 hours'
where id = (select night_id from _public_lobby);

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select throws_ok(
  $$select * from public.recommend_movies(
      'b2000000-0000-0000-0000-000000000001',
      array['11111111-1111-1111-1111-111111111111',
            'cccccccc-cccc-cccc-cccc-cccccccccccc']::uuid[])$$,
  '42501',
  null,
  'an expired lobby no longer counts as consent'
);

reset role;

-- ------------------------------ per-network rate limits (20260925063716_ip_rate_limits.sql)

set local role service_role;

select throws_ok(
  $$select public.consume_ip_rate_limit('network-key-0000000001', 'made_up_bucket')$$,
  '22023',
  null,
  'an unknown network bucket is refused rather than counted'
);

select throws_ok(
  $$select public.consume_ip_rate_limit('short', 'errors')$$,
  '22023',
  null,
  'a key too short to be an HMAC is refused'
);

select is(
  (select bool_and(public.consume_ip_rate_limit('network-key-0000000001', 'errors'))
   from generate_series(1, 30)),
  true,
  'control: a network''s first 30 error reports in a window are allowed'
);

select is(
  public.consume_ip_rate_limit('network-key-0000000001', 'errors'),
  false,
  'the 31st error report from the same network is refused'
);

select is(
  public.consume_ip_rate_limit('network-key-0000000002', 'errors'),
  true,
  'another network''s budget is independent'
);

reset role;

-- A network that never comes back: its old window is swept by the next call
-- from anywhere.
insert into ip_rate_limit_hits (ip_key, bucket, window_start, hits)
values ('network-key-gone-away', 'search', now() - interval '2 hours', 5);

set local role service_role;
select public.consume_ip_rate_limit('network-key-0000000003', 'search');
reset role;

select is(
  (select count(*)::int from ip_rate_limit_hits where ip_key = 'network-key-gone-away'),
  0,
  'windows older than an hour are swept'
);

set local role authenticated;
set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select throws_ok(
  $$select public.consume_ip_rate_limit('network-key-0000000004', 'search')$$,
  '42501',
  null,
  'a signed-in user cannot charge a network budget (they could pick any key)'
);

select throws_ok(
  $$select count(*) from ip_rate_limit_hits$$,
  '42501',
  null,
  'a signed-in user cannot read the network counters'
);

reset role;
set local role anon;

select throws_ok(
  $$select public.consume_ip_rate_limit('network-key-0000000005', 'errors')$$,
  '42501',
  null,
  'anon cannot call consume_ip_rate_limit'
);

reset role;

-- ------------------------------ leaving a lobby (20261226062301_leave_movie_night.sql)
-- Joining a lobby is consent in a public group; leaving has to withdraw it.
-- Reuses the public group above: C owns it, A is a member, D is not.

set local role authenticated;
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select lives_ok(
  $$create temp table _leave_lobby as
    select public.open_movie_night(
      'b2000000-0000-0000-0000-000000000001', 'home') as night_id$$,
  'control: C opens a fresh lobby (the expired one above is cleared)'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';
select public.join_movie_night((select night_id from _leave_lobby));

set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

-- Positive control before the negative: with A in the lobby, C may count A.
select lives_ok(
  $$select * from public.recommend_movies(
      'b2000000-0000-0000-0000-000000000001',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            '11111111-1111-1111-1111-111111111111']::uuid[])$$,
  'control: while A is in the lobby, C''s picker can count A'
);

set local request.jwt.claims = '{"sub":"dddddddd-dddd-dddd-dddd-dddddddddddd","role":"authenticated"}';

select throws_ok(
  $$select public.leave_movie_night((select night_id from _leave_lobby))$$,
  '42501',
  null,
  'a non-member cannot call leave on another group''s lobby'
);

set local request.jwt.claims = '{"sub":"11111111-1111-1111-1111-111111111111","role":"authenticated"}';

select lives_ok(
  $$select public.leave_movie_night((select night_id from _leave_lobby))$$,
  'A leaves the lobby'
);

select lives_ok(
  $$select public.leave_movie_night((select night_id from _leave_lobby))$$,
  'leaving twice is a no-op, not an error'
);

set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

select throws_ok(
  $$select * from public.recommend_movies(
      'b2000000-0000-0000-0000-000000000001',
      array['cccccccc-cccc-cccc-cccc-cccccccccccc',
            '11111111-1111-1111-1111-111111111111']::uuid[])$$,
  '42501',
  null,
  'once A has left, C''s picker can no longer count A: consent is withdrawn'
);

select results_eq(
  $$select user_id from movie_night_attendees
    where movie_night_id = (select night_id from _leave_lobby)$$,
  $$values ('cccccccc-cccc-cccc-cccc-cccccccccccc'::uuid)$$,
  'leaving removed only the leaver''s own seat'
);

select lives_ok(
  $$select public.leave_movie_night((select night_id from _leave_lobby))$$,
  'C, the last one in, leaves too'
);

reset role;

select is(
  (select count(*)::int from movie_nights where id = (select night_id from _leave_lobby)),
  0,
  'the last one out deletes the empty lobby, freeing the group''s lobby slot'
);

-- A closed night's roster is the record of who watched the pick, so it can't
-- be left after the fact.
set local role authenticated;
set local request.jwt.claims = '{"sub":"cccccccc-cccc-cccc-cccc-cccccccccccc","role":"authenticated"}';

create temp table _closed_lobby as
  select public.open_movie_night('b2000000-0000-0000-0000-000000000001', 'home') as night_id;
select public.close_movie_night(
  (select night_id from _closed_lobby), 'b1000000-0000-0000-0000-000000000001', 'home');

select throws_ok(
  $$select public.leave_movie_night((select night_id from _closed_lobby))$$,
  '42501',
  null,
  'a closed night cannot be left'
);

reset role;

select is(
  (select count(*)::int from movie_night_attendees
   where movie_night_id = (select night_id from _closed_lobby)),
  1,
  'the closed night''s roster is untouched by the refused leave'
);

set local role anon;

select throws_ok(
  $$select public.leave_movie_night((select night_id from _closed_lobby))$$,
  '42501',
  null,
  'anon cannot call leave_movie_night'
);

reset role;

-- ---------------------------------------------------------------------------
-- After Credits connection (20261226062357): the handshake, what a token can
-- do, and what it can't. P and Q are strangers.

insert into auth.users (id, email, raw_app_meta_data, raw_user_meta_data) values
  ('ac000000-0000-0000-0000-00000000000a', 'p@test.dev', '{}'::jsonb, '{}'::jsonb),
  ('ac000000-0000-0000-0000-00000000000b', 'q@test.dev', '{}'::jsonb, '{}'::jsonb);

create temp table _ac (challenge text, wrong text);
insert into _ac values (repeat('a', 43), repeat('b', 43));
grant select on _ac to anon, authenticated, service_role;

set local role anon;
select throws_ok(
  $$select public.after_credits_start('code-0', (select challenge from _ac))$$,
  '42501', null, 'anon cannot start a connection');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub":"ac000000-0000-0000-0000-00000000000a","role":"authenticated"}';

select throws_ok(
  $$select public.after_credits_start('code-0', 'short')$$,
  '22023', null, 'a challenge that isn''t a SHA-256 is refused');
select lives_ok(
  $$select public.after_credits_start('code-1', (select challenge from _ac))$$,
  'P starts a connection');
select lives_ok(
  $$select public.after_credits_start('code-2', (select challenge from _ac))$$,
  'P starts again');
select is(
  (select count(*)::int from after_credits_links), 1,
  'starting again replaces the unfinished connection');
select throws_ok(
  $$select token_hash, code_hash from after_credits_links$$,
  '42501', null, 'the owner''s browser cannot read the hashes');
select throws_ok(
  $$insert into after_credits_links (user_id, token_hash)
    values ('ac000000-0000-0000-0000-00000000000a', 'forged')$$,
  '42501', null, 'nobody can write themselves a finished connection');
select throws_ok(
  $$select public.after_credits_redeem('code-2', (select challenge from _ac), 'tok')$$,
  '42501', null, 'a user cannot swap a code');
select throws_ok(
  $$select * from public.after_credits_check('tok')$$,
  '42501', null, 'a user cannot look up a token');
select throws_ok(
  $$select public.after_credits_rate('ac000000-0000-0000-0000-00000000000b',
      '33333333-3333-3333-3333-333333333333', 'hate')$$,
  '42501', null, 'a user cannot rate as someone else');

set local request.jwt.claims = '{"sub":"ac000000-0000-0000-0000-00000000000b","role":"authenticated"}';
select is(
  (select count(*)::int from after_credits_links), 0, 'Q cannot see P''s connection');
with gone as (delete from after_credits_links returning 1)
select is((select count(*)::int from gone), 0, 'Q cannot end P''s connection');
reset role;

set local role service_role;
select is(public.after_credits_redeem('code-1', (select challenge from _ac), 'tok-p'), false,
  'a replaced code is worthless');
select is(public.after_credits_redeem('code-2', (select wrong from _ac), 'tok-p'), false,
  'a code without the right secret is refused');
select is(public.after_credits_redeem('code-2', (select challenge from _ac), 'tok-p'), false,
  'and trying it used it up');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub":"ac000000-0000-0000-0000-00000000000a","role":"authenticated"}';
select public.after_credits_start('code-3', (select challenge from _ac));
reset role;
update after_credits_links set code_expires_at = now() - interval '1 second' where code_hash = 'code-3';
set local role service_role;
select is(public.after_credits_redeem('code-3', (select challenge from _ac), 'tok-p'), false,
  'a code expires');
reset role;

set local role authenticated;
select public.after_credits_start('code-4', (select challenge from _ac));
reset role;
set local role service_role;
select is(public.after_credits_redeem('code-4', (select challenge from _ac), 'tok-p'), true,
  'the right code and secret connect');
select is(public.after_credits_redeem('code-4', (select challenge from _ac), 'tok-again'), false,
  'a code works once');
select results_eq(
  $$select user_id, allowed from public.after_credits_check('tok-p')$$,
  $$values ('ac000000-0000-0000-0000-00000000000a'::uuid, true)$$,
  'the token is P''s');
select is_empty(
  $$select * from public.after_credits_check('tok-unknown')$$, 'an unknown token is nobody''s');
select throws_ok(
  $$insert into user_movie_status (user_id, movie_id, watched, rating)
    values ('ac000000-0000-0000-0000-00000000000a', '33333333-3333-3333-3333-333333333333', true, 'love')$$,
  '42501', null, 'the server still cannot write ratings except through the function');
reset role;

-- P was looking forward to the first film, and had already rated the second.
insert into user_movie_status (user_id, movie_id, watched, hype) values
  ('ac000000-0000-0000-0000-00000000000a', '33333333-3333-3333-3333-333333333333', false, 'superhyped');
insert into user_movie_status (user_id, movie_id, watched, rating, watched_at) values
  ('ac000000-0000-0000-0000-00000000000a', '55555555-5555-5555-5555-555555555555', true, 'like', '2025-01-01');

set local role service_role;
select is(
  public.after_credits_rate('ac000000-0000-0000-0000-00000000000a', '33333333-3333-3333-3333-333333333333', 'love', true),
  'love'::movie_rating, 'a rating given before connecting fills a gap');
select is(
  public.after_credits_rate('ac000000-0000-0000-0000-00000000000a', '55555555-5555-5555-5555-555555555555', 'hate', true),
  'like'::movie_rating, 'but never replaces one already in Venn');
reset role;
select results_eq(
  $$select watched, rating, hype, watched_at is not null from user_movie_status
    where user_id = 'ac000000-0000-0000-0000-00000000000a' and movie_id = '33333333-3333-3333-3333-333333333333'$$,
  $$values (true, 'love'::movie_rating, null::movie_hype, true)$$,
  'rating marks the film watched and clears the hype');
select results_eq(
  $$select hype, resolved_rating from hype_history
    where user_id = 'ac000000-0000-0000-0000-00000000000a' and movie_id = '33333333-3333-3333-3333-333333333333'$$,
  $$values ('superhyped'::movie_hype, 'love'::movie_rating)$$,
  'and the prediction is kept, with how it turned out');

set local role service_role;
select is(
  public.after_credits_rate('ac000000-0000-0000-0000-00000000000a', '55555555-5555-5555-5555-555555555555', 'hate'),
  'hate'::movie_rating, 'a new rating replaces the old one');
reset role;
select is(
  (select watched_at from user_movie_status
   where user_id = 'ac000000-0000-0000-0000-00000000000a' and movie_id = '55555555-5555-5555-5555-555555555555'),
  '2025-01-01'::timestamptz, 'without moving the day it was watched');
select is(
  (select count(*)::int from user_movie_status where user_id = 'ac000000-0000-0000-0000-00000000000b'),
  0, 'and touches nobody else');

insert into tags (id, tag_type, tag_value) values (990001, 'genre', 'After Credits test');
insert into movie_tags (movie_id, tag_id) values ('66666666-6666-6666-6666-666666666666', 990001);
set local role service_role;
select public.after_credits_rate('ac000000-0000-0000-0000-00000000000a', '66666666-6666-6666-6666-666666666666', 'love');
reset role;
select is(
  (select weight > 0 from user_tag_weights
   where user_id = 'ac000000-0000-0000-0000-00000000000a' and tag_id = 990001),
  true, 'and the picker''s idea of their taste follows');

update rate_limit_hits set hits = 120
where user_id = 'ac000000-0000-0000-0000-00000000000a' and bucket = 'after_credits';
set local role service_role;
select is((select allowed from public.after_credits_check('tok-p')), false,
  'a token has a budget');
select is((select allowed from public.after_credits_check('tok-p', true)), true,
  'films Venn doesn''t have yet are counted separately');
reset role;

set local role authenticated;
with gone as (delete from after_credits_links returning 1)
select is((select count(*)::int from gone), 1, 'P ends the connection');
reset role;
set local role service_role;
select is_empty(
  $$select * from public.after_credits_check('tok-p')$$, 'and the token stops working at once');
reset role;

select * from finish();

rollback;

