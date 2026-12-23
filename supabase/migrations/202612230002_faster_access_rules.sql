-- The same access rules, answered faster. Nobody sees more or less than
-- before; found with pg_stat_statements on staging (2026-12-23):
--   * every picture asks social_media_readable() first (21,500 calls, 153 ms
--     each on average): it compared user_id::text, which no index serves, so
--     each picture read every post and story there is, twice for a thumbnail;
--   * the rules of a table asked "who is this, are they active" again for
--     every row, and a chat list asked three functions per message.
-- Runs on a live database and can be run again. It locks each table for a
-- moment: when it stops with a deadlock or lock timeout nothing was changed,
-- run it again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── Asked once for a question, not once for a row ──
-- (select f()) is worked out once; the answer cannot differ between rows.
do $wrap$
declare p record; f text; short text; q text; c text;
begin
  for p in select * from pg_policies where schemaname = 'public' loop
    q := p.qual; c := p.with_check;
    foreach f in array array['auth.uid()', 'social_active()', 'social_admin()', 'is_admin()'] loop
      short := replace(replace(f, 'auth.', ''), '()', '');
      -- Those already written this way are first taken back, never doubled.
      q := replace(replace(q, '( SELECT ' || f || ' AS ' || short || ')', f), f, '(select ' || f || ')');
      c := replace(replace(c, '( SELECT ' || f || ' AS ' || short || ')', f), f, '(select ' || f || ')');
    end loop;
    if q is distinct from p.qual or c is distinct from p.with_check then
      execute format('alter policy %I on public.%I', p.policyname, p.tablename)
        || case when q is not null then ' using (' || q || ')' else '' end
        || case when c is not null then ' with check (' || c || ')' else '' end;
    end if;
  end loop;
end $wrap$;

-- ── Messages ──
-- Lists for the rules below, in a schema the API does not serve: nobody can
-- ask for the list of those who blocked them.
create or replace function account_private.my_blocked()
returns setof uuid language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select blocked_id from public.blocks where blocker_id = auth.uid()
  union all
  select blocker_id from public.blocks where blocked_id = auth.uid();
$$;
create or replace function account_private.my_hidden_messages()
returns setof uuid language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select message_id from public.dm_message_hides where user_id = auth.uid();
$$;
revoke all on function account_private.my_blocked(), account_private.my_hidden_messages() from public;
grant execute on function account_private.my_blocked(), account_private.my_hidden_messages() to anon, authenticated;

alter policy dm_messages_not_hidden on public.messages
  using (id not in (select account_private.my_hidden_messages()));
alter policy social_messages_read on public.messages
  using ((select public.social_active())
         and ((select auth.uid()) = sender_id or (select auth.uid()) = receiver_id)
         and (case when sender_id = (select auth.uid()) then receiver_id else sender_id end)
             not in (select account_private.my_blocked()));

-- ── Pictures, videos and music ──
create or replace function public.social_media_readable(p_bucket text, p_name text)
returns boolean language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
declare
  folder text := split_part(p_name, '/', 1);
  -- As a uuid, so that the indexes on the owner are used.
  owner uuid := case when folder ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then folder::uuid end;
  -- A plain name stands in its address as it is; looking for it is far
  -- quicker than taking every address of the owner apart.
  plain boolean := p_name ~ '^[A-Za-z0-9._/-]+$';
  admin boolean;
  sees boolean;
begin
  if folder = auth.uid()::text and public.social_active() then return true; end if;
  if p_bucket is null or p_bucket not in ('posts', 'stories', 'avatars', 'venues') then return false; end if;
  admin := coalesce(public.social_admin(), false);
  if owner is not null then
    sees := coalesce(public.can_view_author(owner), false);
    if p_bucket = 'posts' then
      if (sees or admin) and exists(
        select 1 from public.posts p
         where p.user_id = owner and (p.moderation_status = 'approved' or admin)
           and (not plain or strpos(p.media_url, p_name) > 0
                or strpos(array_to_string(p.media_urls, ' '), p_name) > 0)
           and (public.ugc_owned_media_path(p.media_url, 'posts') = p_name
                or exists(select 1 from unnest(p.media_urls) u
                           where public.ugc_owned_media_path(u, 'posts') = p_name)))
      then return true; end if;
      if exists(
        select 1 from public.events e
         where e.organizer_id = owner and (e.moderation_status = 'approved' or admin)
           and public.ugc_owned_media_path(e.cover_url, 'posts') = p_name)
      then return true; end if;
      if (sees or admin) and exists(
        select 1 from public.venue_reviews r
         where r.user_id = owner and (r.moderation_status = 'approved' or admin)
           and exists(select 1 from unnest(r.photos) u
                       where public.ugc_owned_media_path(u, 'posts') = p_name))
      then return true; end if;
    end if;
    if p_bucket = 'avatars' and exists(
      select 1 from public.profiles p
       where p.id = owner
         and ((p.moderation_public_ready and sees) or (admin and p.moderation_status = 'pending'))
         and (public.ugc_owned_media_path(p.avatar_url, 'avatars') = p_name
              or public.ugc_owned_media_path(p.cover_url, 'avatars') = p_name))
    then return true; end if;
    -- A story's picture or video, and its own music in any bucket.
    if exists(
      select 1 from public.stories s
       where s.user_id = owner
         and (not plain or strpos(s.media_url, p_name) > 0 or strpos(s.music_url, p_name) > 0)
         and ((p_bucket = 'stories' and public.ugc_owned_media_path(s.media_url, 'stories') = p_name)
              or public.ugc_owned_media_path(s.music_url, p_bucket) = p_name)
         and (public.story_open_to_me(s) or (s.moderation_status = 'pending' and admin)))
    then return true; end if;
  end if;
  if p_bucket = 'venues' and (
    exists(select 1 from public.venues v
            where (v.moderation_status = 'approved' or admin)
              and (public.ugc_owned_media_path(v.cover_url, 'venues') = p_name
                   or exists(select 1 from jsonb_array_elements_text(
                               case when jsonb_typeof(to_jsonb(v) -> 'photos') = 'array'
                                    then to_jsonb(v) -> 'photos' else '[]'::jsonb end) u
                              where public.ugc_owned_media_path(u, 'venues') = p_name)))
    or exists(select 1 from public.venue_catalog v
               where v.moderation_status = 'approved'
                 and public.ugc_owned_media_path(v.cover_url, 'venues') = p_name))
  then return true; end if;
  -- What a moderator has to look at.
  return admin and (
    (p_bucket = 'avatars' and exists(
      select 1 from admin_private.ugc_profile_drafts d
       where d.profile_id::text = folder
         and (public.ugc_owned_media_path(d.candidate ->> 'avatar_url', 'avatars') = p_name
              or public.ugc_owned_media_path(d.candidate ->> 'cover_url', 'avatars') = p_name)))
    or exists(
      select 1 from public.reports r
       where r.status = 'pending'
         and r.target_type in ('post', 'story', 'message', 'event', 'venue', 'user')
         and coalesce(r.target_snapshot ->> 'media_owner', r.target_author_id::text) = folder
         and public.ugc_owned_media_path(r.target_snapshot ->> 'media_url', p_bucket) = p_name));
end $$;

-- A thumbnail is asked for by the name of its picture first: that is the one
-- which answers.
alter policy social_media_read on storage.objects
  using (bucket_id <> all (array['posts', 'stories', 'avatars', 'venues'])
         or public.social_media_readable(bucket_id,
              case when bucket_id = 'posts' and char_length(name) > 10 and right(name, 10) = '.thumb.jpg'
                   then left(name, char_length(name) - 10) else name end)
         or (bucket_id = 'posts' and char_length(name) > 10 and right(name, 10) = '.thumb.jpg'
             and public.social_media_readable(bucket_id, name)));

notify pgrst, 'reload schema';
commit;
