-- Followers hear that somebody they follow has started a live.
--   * start_live() leaves a 'live' notice for each follower who may watch
--     it: the rule of stories (story_open_to: nobody banned, no block, not
--     hidden from them), and nobody who muted the host's stories;
--   * once an hour at most: a host who starts again after a dropped
--     connection does not ring the same people twice;
--   * the notice names no live: the app asks active_lives() for the host's
--     live when it is tapped, so a live that is over opens the profile.
-- Its push opens the notices, as for every kind push_claim does not know.
-- Older builds show the row with the bell and open the host's profile.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- Starts my live (ending an older one of mine). No title: nothing to
-- moderate before people can join.
create or replace function public.start_live()
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v uuid;
begin
  if me is null or not public.can_go_live() then
    raise exception 'Live needs at least 100 followers' using errcode = '42501';
  end if;
  -- One start of mine at a time, so two at once cannot both pass the hour below.
  perform 1 from public.profiles where id = me for update;
  update public.live_streams set is_live = false, ended_at = now()
   where user_id = me and is_live;
  insert into public.live_streams(user_id, is_live, viewer_count, started_at, last_heartbeat_at)
  values (me, true, 0, now(), now()) returning id into v;
  update public.live_streams set room_name = 'live_' || v::text where id = v;
  -- shortcut: one row and one push call per follower, at most 5000; a host
  -- with more followers needs a queue that tells the rest.
  insert into public.notifications(user_id, actor_id, actor_name, type, message)
  select f.follower_id, me, h.username, 'live',
         coalesce(h.username, 'Хэн нэгэн') || ' live эхлүүллээ'
    from public.follows f join public.profiles h on h.id = f.following_id
   where f.following_id = me
     and public.story_open_to(me, f.follower_id)
     and not exists(select 1 from public.user_mutes m
                     where m.user_id = f.follower_id and m.muted_id = me and m.mute_stories)
     -- The hour counts from the follower's notice: the host can rewrite
     -- their own live_streams rows, not this.
     and not exists(select 1 from public.notifications x
                     where x.user_id = f.follower_id and x.actor_id = me and x.type = 'live'
                       and x.created_at > now() - interval '1 hour')
   limit 5000;
  return jsonb_build_object('id', v, 'room', 'live_' || v::text);
end $$;
revoke all on function public.start_live() from public, anon;
grant execute on function public.start_live() to authenticated;
commit;
