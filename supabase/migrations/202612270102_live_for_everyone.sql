-- A tester's wish of 2026-12-27: no number of followers is needed to go live,
-- and people who are live are found beside the stories.
--   * can_go_live(): anybody signed in whose account is in order (not banned);
--   * active_lives(): also people I do not follow, whom I may see (the rule of
--     posts: not private, no block), after the ones I follow.
-- The app asks both, so it needs no new build; older builds show the lives of
-- strangers in the story row too.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create or replace function public.can_go_live()
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and public.social_active();
$$;
revoke all on function public.can_go_live() from public, anon;
grant execute on function public.can_go_live() to authenticated;

-- As in 202612110007, without the need to follow.
create or replace function public.active_lives(p_user uuid default null)
returns table(id uuid, user_id uuid, username text, avatar_url text,
              viewer_count integer, started_at timestamptz)
language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select l.id, l.user_id, p.username, p.avatar_url, coalesce(l.viewer_count, 0), l.started_at
    from public.live_streams l
    join public.profiles p on p.id = l.user_id
   where auth.uid() is not null
     and l.is_live and l.room_name is not null
     and l.last_heartbeat_at > now() - interval '60 seconds'
     and (p_user is null or l.user_id = p_user)
     and public.can_view_author(l.user_id)
     and not public.story_hidden_from_me(l.user_id)
   order by exists(select 1 from public.follows f
                    where f.follower_id = auth.uid() and f.following_id = l.user_id) desc,
            l.started_at desc
   limit 50;
$$;
revoke all on function public.active_lives(uuid) from public, anon;
grant execute on function public.active_lives(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
