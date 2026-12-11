-- Live video and voice/video calls on LiveKit (owner request 2026-12-11).
--
-- Media goes through LiveKit Cloud. The app gets a short-lived LiveKit
-- token from the `livekit-token` Edge Function, which asks livekit_grant()
-- below, as the signed-in user, whether they may join that room:
--   * a live's host: their own live, while they still have 100+ followers;
--   * a live's viewer: a live in progress whose host they may see (private
--     accounts: followers only), who has not hidden their story/live from
--     them, with no block either way;
--   * a call: the caller from the start, the callee once they answered.
-- Calls ring through a `calls` row (Realtime) and a 'call' notification,
-- which the existing push pipeline sends; tapping it opens the chat.
-- Additive: existing rows and functions keep working.

-- 1. Live ----------------------------------------------------------------------
alter table public.live_streams
  add column if not exists room_name text,
  add column if not exists last_heartbeat_at timestamptz;
create index if not exists live_streams_live_idx
  on public.live_streams(user_id) where is_live;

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
  update public.live_streams set is_live = false, ended_at = now()
   where user_id = me and is_live;
  insert into public.live_streams(user_id, is_live, viewer_count, started_at, last_heartbeat_at)
  values (me, true, 0, now(), now()) returning id into v;
  update public.live_streams set room_name = 'live_' || v::text where id = v;
  return jsonb_build_object('id', v, 'room', 'live_' || v::text);
end $$;
revoke all on function public.start_live() from public, anon;
grant execute on function public.start_live() to authenticated;

create or replace function public.live_heartbeat(p_live uuid, p_viewers integer)
returns boolean language sql security definer
set search_path = pg_catalog, public, pg_temp as $$
  with u as (
    update public.live_streams
       set last_heartbeat_at = now(),
           viewer_count = greatest(0, least(coalesce(p_viewers, 0), 100000))
     where id = p_live and user_id = auth.uid() and is_live
    returning 1)
  select exists(select 1 from u);
$$;
revoke all on function public.live_heartbeat(uuid, integer) from public, anon;
grant execute on function public.live_heartbeat(uuid, integer) to authenticated;

create or replace function public.end_live(p_live uuid)
returns void language sql security definer
set search_path = pg_catalog, public, pg_temp as $$
  update public.live_streams set is_live = false, ended_at = now()
   where id = p_live and user_id = auth.uid() and is_live;
$$;
revoke all on function public.end_live(uuid) from public, anon;
grant execute on function public.end_live(uuid) to authenticated;

-- Lives I may watch right now: the people I follow first, or one person.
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
     and (p_user is not null or l.user_id = auth.uid()
          or exists(select 1 from public.follows f
                     where f.follower_id = auth.uid() and f.following_id = l.user_id))
     and public.can_view_author(l.user_id)
     and not public.story_hidden_from_me(l.user_id)
   order by l.started_at desc
   limit 50;
$$;
revoke all on function public.active_lives(uuid) from public, anon;
grant execute on function public.active_lives(uuid) to authenticated;

-- 2. Calls ---------------------------------------------------------------------
create table if not exists public.calls (
  id uuid primary key default gen_random_uuid(),
  caller_id uuid not null references public.profiles(id) on delete cascade,
  callee_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null,
  status text not null default 'ringing',
  room_name text not null,
  created_at timestamptz not null default now(),
  answered_at timestamptz,
  ended_at timestamptz,
  constraint calls_kind check (kind in ('audio', 'video')),
  constraint calls_status check (status in ('ringing', 'accepted', 'declined', 'missed', 'cancelled', 'ended')),
  constraint calls_two_people check (caller_id <> callee_id)
);
create index if not exists calls_callee_idx on public.calls(callee_id, created_at desc);
create index if not exists calls_caller_idx on public.calls(caller_id, created_at desc);
alter table public.calls enable row level security;
revoke all on public.calls from public, anon, authenticated;
grant select on public.calls to authenticated;
drop policy if exists calls_two_people_read on public.calls;
create policy calls_two_people_read on public.calls for select to authenticated
  using (auth.uid() in (caller_id, callee_id));
do $$ begin
  if not exists(select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'calls') then
    alter publication supabase_realtime add table public.calls;
  end if;
end $$;

-- Rings p_callee. Allowed exactly when I may message them directly.
create or replace function public.start_call(p_callee uuid, p_kind text)
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v uuid; label text; avatar text;
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_kind is null or p_kind not in ('audio', 'video') then
    raise exception 'Invalid call' using errcode = '22023';
  end if;
  if p_callee is null or p_callee = me
     or coalesce(public.get_relationship(p_callee)->>'dm_state', '') <> 'accepted' then
    raise exception 'This person cannot be called' using errcode = '42501';
  end if;
  if (select count(*) from public.calls where caller_id = me and created_at > now() - interval '10 minutes') >= 20 then
    raise exception 'Too many calls; try again later' using errcode = '54000';
  end if;
  update public.calls set status = 'cancelled', ended_at = now()
   where caller_id = me and status = 'ringing';
  v := gen_random_uuid();
  insert into public.calls(id, caller_id, callee_id, kind, room_name)
  values (v, me, p_callee, p_kind, 'call_' || v::text);
  select username, avatar_url into label, avatar from public.profiles where id = me;
  insert into public.notifications(user_id, actor_id, actor_name, actor_avatar, type, message)
  values (p_callee, me, label, avatar, 'call',
          case p_kind when 'video' then 'танд видео дуудлага хийлээ' else 'танд дуут дуудлага хийлээ' end);
  return v;
end $$;
revoke all on function public.start_call(uuid, text) from public, anon;
grant execute on function public.start_call(uuid, text) to authenticated;

create or replace function public.answer_call(p_call uuid, p_accept boolean)
returns void language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  update public.calls
     set status = case when coalesce(p_accept, false) then 'accepted' else 'declined' end,
         answered_at = case when coalesce(p_accept, false) then now() end,
         ended_at = case when coalesce(p_accept, false) then null else now() end
   where id = p_call and callee_id = auth.uid() and status = 'ringing'
     and created_at > now() - interval '2 minutes';
  if not found then
    raise exception 'The call is no longer ringing' using errcode = 'P0002';
  end if;
end $$;
revoke all on function public.answer_call(uuid, boolean) from public, anon;
grant execute on function public.answer_call(uuid, boolean) to authenticated;

-- Hangs up. A caller who gave up waiting reports it as missed.
create or replace function public.end_call(p_call uuid, p_missed boolean default false)
returns void language sql security definer
set search_path = pg_catalog, public, pg_temp as $$
  update public.calls
     set status = case
           when status = 'accepted' then 'ended'
           when caller_id = auth.uid() and coalesce(p_missed, false) then 'missed'
           when caller_id = auth.uid() then 'cancelled'
           else 'declined' end,
         ended_at = now()
   where id = p_call and auth.uid() in (caller_id, callee_id)
     and status in ('ringing', 'accepted');
$$;
revoke all on function public.end_call(uuid, boolean) from public, anon;
grant execute on function public.end_call(uuid, boolean) to authenticated;

-- 3. Who may join which LiveKit room -------------------------------------------
create or replace function public.livekit_grant(p_kind text, p_id uuid)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); room text; host uuid; c public.calls; label text;
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  select coalesce(nullif(username, ''), 'Night Owl') into label from public.profiles where id = me;
  if p_kind = 'live_host' then
    select l.room_name into room from public.live_streams l
     where l.id = p_id and l.user_id = me and l.is_live;
    if room is null or not public.can_go_live() then
      raise exception 'Not allowed' using errcode = '42501';
    end if;
    return jsonb_build_object('room', room, 'publish', true, 'identity', me, 'name', label);
  elsif p_kind = 'live_view' then
    select l.room_name, l.user_id into room, host from public.live_streams l
     where l.id = p_id and l.is_live and l.last_heartbeat_at > now() - interval '90 seconds';
    if room is null or host = me or not public.can_view_author(host)
       or public.story_hidden_from_me(host) or public.social_pair_blocked(me, host) then
      raise exception 'Not allowed' using errcode = '42501';
    end if;
    return jsonb_build_object('room', room, 'publish', false, 'identity', me, 'name', label);
  elsif p_kind = 'call' then
    select * into c from public.calls
     where id = p_id and me in (caller_id, callee_id)
       and created_at > now() - interval '4 hours'
       and (status = 'accepted' or (status = 'ringing' and caller_id = me));
    if c.id is null or public.social_pair_blocked(c.caller_id, c.callee_id) then
      raise exception 'Not allowed' using errcode = '42501';
    end if;
    return jsonb_build_object('room', c.room_name, 'publish', true, 'identity', me, 'name', label);
  end if;
  raise exception 'Invalid kind' using errcode = '22023';
end $$;
revoke all on function public.livekit_grant(text, uuid) from public, anon;
grant execute on function public.livekit_grant(text, uuid) to authenticated;

-- 4. Push: a call notification opens the chat with the caller -------------------
create or replace function public.push_claim(p_kind text, p_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  cfg admin_private.push_config;
  recipient uuid; actor uuid; body_text text; kind_type text; post uuid;
  actor_label text; is_request boolean := false;
  title text; alert text; route text; thread text; recent integer;
  tokens jsonb; skip text;
begin
  select * into cfg from admin_private.push_config where singleton;
  if not found or not cfg.enabled then return null; end if;
  if p_kind = 'test' then return public.push_claim_test(p_id); end if;

  if p_kind = 'message' then
    update public.messages m set push_sent_at = now()
     where m.id = p_id and m.push_sent_at is null
       and m.created_at > now() - make_interval(mins => cfg.fresh_minutes)
    returning m.receiver_id, m.sender_id, m.body into recipient, actor, body_text;
    if recipient is null then return null; end if;
    -- Only pushed messages the recipient has not read yet count: an open
    -- conversation never reaches the limit, a flood at someone away does.
    select count(*) into recent from public.messages
     where sender_id = actor and receiver_id = recipient
       and push_sent_at > now() - interval '1 hour'
       and coalesce(is_read, false) = false;
    is_request := exists(select 1 from public.dm_requests r
                          where r.requester_id = actor and r.target_id = recipient
                            and r.status = 'pending');
  elsif p_kind = 'notification' then
    update public.notifications n set push_sent_at = now()
     where n.id = p_id and n.push_sent_at is null
       and n.created_at > now() - make_interval(mins => cfg.fresh_minutes)
       -- Direct messages push from their own row; self-activity never pushes.
       -- These rows are never marked, so they never count toward the limit.
       and n.type is distinct from 'message' and n.actor_id is distinct from n.user_id
    returning n.user_id, n.actor_id, n.message, n.type, (to_jsonb(n)->>'post_id')::uuid
      into recipient, actor, body_text, kind_type, post;
    if recipient is null then return null; end if;
    select count(*) into recent from public.notifications
     where actor_id = actor and user_id = recipient
       and push_sent_at > now() - interval '1 hour';
  else
    return null;
  end if;

  if recent > cfg.max_per_sender_hour then
    skip := 'rate_limited';
  elsif exists(select 1 from public.profiles p
                where p.id in (recipient, actor) and coalesce(p.is_banned, false)) then
    skip := 'banned';
  elsif public.social_pair_blocked(recipient, actor) then
    skip := 'blocked';
  end if;
  if skip is not null then
    insert into admin_private.push_log(kind, row_id, status, reason) values (p_kind, p_id, 0, skip);
    return null;
  end if;

  select coalesce(nullif(p.username, ''), 'Хэн нэгэн') into actor_label
    from public.profiles p where p.id = actor;
  actor_label := coalesce(actor_label, 'Хэн нэгэн');

  if p_kind = 'message' then
    title := actor_label;
    -- Requests never show their text on the lock screen.
    alert := case
      when is_request then 'Танд мессежийн хүсэлт илгээлээ'
      when nullif(btrim(body_text), '') is null then 'Мессеж илгээлээ'
      else left(regexp_replace(btrim(body_text), '\s+', ' ', 'g'), 160)
    end;
    route := '/dm/' || actor::text;
    thread := 'dm:' || least(actor::text, recipient::text) || ':' || greatest(actor::text, recipient::text);
  else
    title := 'Night Owl';
    alert := left(case
      when body_text ilike actor_label || '%' then body_text
      else actor_label || ' ' || coalesce(body_text, '')
    end, 160);
    route := case
      when post is not null and kind_type in ('like', 'comment', 'mention') then '/post/' || post::text
      when kind_type in ('follow', 'follow_request') then '/creator/' || actor::text
      -- A call opens the chat with the caller; a ringing call shows there.
      when kind_type = 'call' then '/dm/' || actor::text
      else '/notifications'
    end;
    thread := case when kind_type = 'call' then 'call' else 'activity' end;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('token', t.token, 'environment', t.environment)), '[]'::jsonb)
    into tokens from public.push_tokens t where t.user_id = recipient;
  if tokens = '[]'::jsonb then
    insert into admin_private.push_log(kind, row_id, status, reason) values (p_kind, p_id, 0, 'no_device');
    return null;
  end if;

  return jsonb_build_object('title', title, 'body', alert, 'route', route,
                            'thread', thread, 'tokens', tokens);
end $$;
revoke all on function public.push_claim(text, uuid) from public, anon, authenticated;
grant execute on function public.push_claim(text, uuid) to service_role;
