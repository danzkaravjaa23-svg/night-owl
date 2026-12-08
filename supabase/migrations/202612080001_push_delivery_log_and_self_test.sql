-- Push follow-up (2026-12-08). Eight days after go-live nobody could say
-- whether Apple had ever accepted a push: the function answered 202 for
-- everything and nothing was recorded. This migration makes push verifiable.
--
--   1. admin_private.push_log: one row per device attempt (Apple's status and
--      reason) or per skipped claim (why nothing was sent). 30-day retention.
--      It never holds a full device token or any message text.
--   2. Self-test: a signed-in user asks for one fixed-text push to their own
--      devices (public.push_tests), and can read Apple's answer for it.
--   3. public.push_device_state: the notification permission and app build an
--      account last reported, so "why has this user no device?" has an answer.
--   4. The hourly limit counts only pushed messages the recipient has not read,
--      so an active chat never runs into it.
--   5. The trigger waits 15 s for the function (one retry now fits inside).
--   6. Message requests: a pending incoming request is shown before the
--      "they follow me" shortcut, which used to hide Accept/Decline and left
--      the requester locked out for good.
--
-- "push_sent_at" on messages/notifications/push_tests means CLAIMED (decided
-- once), not delivered. Delivery evidence lives in admin_private.push_log.
-- Applying this migration sends nothing by itself.

create schema if not exists admin_private;

-- ── 1. Delivery log ─────────────────────────────────────────────────────────
create table if not exists admin_private.push_log (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  kind text not null check (kind in ('message', 'notification', 'test')),
  row_id uuid not null,
  -- Last 6 hex characters only: enough to tell two devices apart.
  token_tail text check (token_tail is null or token_tail ~ '^[0-9a-f]{6}$'),
  environment text check (environment is null or environment in ('production', 'development')),
  -- Apple's HTTP status; 0 = nothing reached Apple (see reason).
  status integer not null check (status between 0 and 599),
  -- Apple's reason (BadDeviceToken, InvalidProviderToken, ...) or ours:
  -- no_device, rate_limited, blocked, banned, network, timeout, key.
  reason text check (reason is null or reason ~ '^[A-Za-z_]{1,64}$'),
  attempts integer not null default 1 check (attempts between 1 and 5)
);
create index if not exists push_log_created_idx on admin_private.push_log(created_at desc);
create index if not exists push_log_row_idx on admin_private.push_log(kind, row_id);
alter table admin_private.push_log enable row level security;
revoke all on admin_private.push_log from public, anon, authenticated;

-- Called by the push-dispatch function after it has talked to Apple.
create or replace function public.push_record(p_kind text, p_id uuid, p_results jsonb)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare item jsonb;
begin
  if p_kind is null or p_kind not in ('message', 'notification', 'test') or p_id is null
     or p_results is null or jsonb_typeof(p_results) <> 'array' then
    return;
  end if;
  for item in select value from jsonb_array_elements(p_results) limit 10 loop
    insert into admin_private.push_log(kind, row_id, token_tail, environment, status, reason, attempts)
    values (
      p_kind, p_id,
      case when item->>'tail' ~ '^[0-9a-f]{6}$' then item->>'tail' end,
      case when item->>'environment' in ('production', 'development') then item->>'environment' end,
      case when item->>'status' ~ '^[0-9]{1,3}$' and (item->>'status')::integer between 0 and 599
           then (item->>'status')::integer else 0 end,
      case when item->>'reason' ~ '^[A-Za-z_]{1,64}$' then item->>'reason' end,
      case when item->>'attempts' ~ '^[1-5]$' then (item->>'attempts')::integer else 1 end);
  end loop;
  delete from admin_private.push_log where created_at < now() - interval '30 days';
end $$;
revoke all on function public.push_record(text, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.push_record(text, uuid, jsonb) to service_role;

-- ── 2. Self-test ────────────────────────────────────────────────────────────
create table if not exists public.push_tests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  push_sent_at timestamptz
);
create index if not exists push_tests_user_idx on public.push_tests(user_id, created_at desc);
alter table public.push_tests enable row level security;
-- No policies: clients use request_push_test / push_test_result only.
revoke all on public.push_tests from public, anon, authenticated;

-- A test reaches only the caller's own devices, with a fixed text, at most
-- three times in ten minutes. The row id is the unguessable once-only ticket
-- the unauthenticated function needs, so a forged call still gains nothing.
create or replace function public.request_push_test()
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid();
  cfg admin_private.push_config;
  devices integer;
  test_id uuid;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select * into cfg from admin_private.push_config where singleton;
  if not found or not cfg.enabled or cfg.dispatch_url is null then
    return jsonb_build_object('ok', false, 'reason', 'disabled');
  end if;
  -- One request at a time per account, so the limit below is exact.
  perform 1 from public.profiles where id = me for update;
  select count(*) into devices from public.push_tokens where user_id = me;
  if devices = 0 then return jsonb_build_object('ok', false, 'reason', 'no_device'); end if;
  if (select count(*) from public.push_tests
       where user_id = me and created_at > now() - interval '10 minutes') >= 3 then
    return jsonb_build_object('ok', false, 'reason', 'rate_limited');
  end if;
  delete from public.push_tests where created_at < now() - interval '7 days';
  insert into public.push_tests(user_id) values (me) returning id into test_id;
  return jsonb_build_object('ok', true, 'id', test_id, 'devices', devices);
end $$;
revoke all on function public.request_push_test() from public, anon;
grant execute on function public.request_push_test() to authenticated;

create or replace function public.push_claim_test(p_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  cfg admin_private.push_config;
  recipient uuid;
  tokens jsonb;
begin
  select * into cfg from admin_private.push_config where singleton;
  if not found or not cfg.enabled then return null; end if;
  update public.push_tests t set push_sent_at = now()
   where t.id = p_id and t.push_sent_at is null
     and t.created_at > now() - make_interval(mins => cfg.fresh_minutes)
  returning t.user_id into recipient;
  if recipient is null then return null; end if;
  if exists(select 1 from public.profiles p
             where p.id = recipient and coalesce(p.is_banned, false)) then
    insert into admin_private.push_log(kind, row_id, status, reason) values ('test', p_id, 0, 'banned');
    return null;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('token', t.token, 'environment', t.environment)), '[]'::jsonb)
    into tokens from public.push_tokens t where t.user_id = recipient;
  if tokens = '[]'::jsonb then
    insert into admin_private.push_log(kind, row_id, status, reason) values ('test', p_id, 0, 'no_device');
    return null;
  end if;
  return jsonb_build_object('title', 'Night Owl', 'body', 'Туршилтын мэдэгдэл амжилттай ирлээ.',
                            'route', '/notifications', 'thread', 'test', 'tokens', tokens);
end $$;
revoke all on function public.push_claim_test(uuid) from public, anon, authenticated;
grant execute on function public.push_claim_test(uuid) to service_role;

-- What happened to my own test: pending (no answer yet), accepted (Apple took
-- it for at least one device) or failed (with Apple's reasons).
create or replace function public.push_test_result(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid();
  results jsonb;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if not exists(select 1 from public.push_tests where id = p_id and user_id = me) then
    return jsonb_build_object('state', 'unknown', 'results', '[]'::jsonb);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('status', l.status, 'reason', l.reason) order by l.id), '[]'::jsonb)
    into results from admin_private.push_log l where l.kind = 'test' and l.row_id = p_id;
  return jsonb_build_object(
    'state', case
      when results = '[]'::jsonb then 'pending'
      when exists(select 1 from admin_private.push_log l
                   where l.kind = 'test' and l.row_id = p_id and l.status = 200) then 'accepted'
      else 'failed' end,
    'results', results);
end $$;
revoke all on function public.push_test_result(uuid) from public, anon;
grant execute on function public.push_test_result(uuid) to authenticated;

-- ── 3. Permission state per account and platform ────────────────────────────
-- Last writer wins per (account, platform): no device or install identifier.
create table if not exists public.push_device_state (
  user_id uuid not null references public.profiles(id) on delete cascade,
  platform text not null check (platform in ('ios', 'web', 'other')),
  permission text not null check (permission in
    ('authorized', 'denied', 'not_determined', 'off', 'unsupported', 'register_failed')),
  app_build text check (app_build is null or app_build ~ '^[0-9]{1,6}$'),
  updated_at timestamptz not null default now(),
  primary key (user_id, platform)
);
alter table public.push_device_state enable row level security;
revoke all on public.push_device_state from public, anon, authenticated;

create or replace function public.report_push_state(p_platform text, p_permission text, p_build text default null)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_platform is null or p_platform not in ('ios', 'web', 'other')
     or p_permission is null or p_permission not in
       ('authorized', 'denied', 'not_determined', 'off', 'unsupported', 'register_failed')
     or (p_build is not null and p_build !~ '^[0-9]{1,6}$') then
    raise exception 'Invalid push state' using errcode = '22023';
  end if;
  -- Before profile setup there is no profile row to attach to.
  if not exists(select 1 from public.profiles where id = me) then return; end if;
  insert into public.push_device_state(user_id, platform, permission, app_build)
  values (me, p_platform, p_permission, p_build)
  on conflict (user_id, platform) do update
    set permission = excluded.permission, app_build = excluded.app_build, updated_at = now();
end $$;
revoke all on function public.report_push_state(text, text, text) from public, anon;
grant execute on function public.report_push_state(text, text, text) to authenticated;

-- ── 4. Claim: log every skip, count only unread messages, delegate tests ────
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
      else '/notifications'
    end;
    thread := 'activity';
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

-- ── 5. Dispatch trigger: wait long enough for one retry ─────────────────────
-- One Apple attempt is capped at 4 s in the function, so two attempts plus
-- the claim and the log write fit inside 15 s.
create or replace function public.push_dispatch_enqueue()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare cfg admin_private.push_config;
begin
  select * into cfg from admin_private.push_config where singleton;
  if found and cfg.enabled and cfg.dispatch_url is not null then
    perform net.http_post(
      url := cfg.dispatch_url,
      body := jsonb_build_object('kind', tg_argv[0], 'id', new.id),
      headers := jsonb_build_object('Content-Type', 'application/json'),
      timeout_milliseconds := 15000);
  end if;
  return new;
exception when others then
  return new; -- A push problem must never block a message, notification or test.
end $$;
revoke all on function public.push_dispatch_enqueue() from public, anon, authenticated;

drop trigger if exists push_dispatch_test on public.push_tests;
create trigger push_dispatch_test after insert on public.push_tests
  for each row execute function public.push_dispatch_enqueue('test');

-- ── 6. Message requests: show a pending incoming request first ──────────────
-- Before: when A followed B (B not following back) and sent a first message,
-- B's side resolved to 'accepted' through the "they follow me" shortcut, so B
-- never saw Accept/Decline and A stayed on "waiting" for good.
-- Same definition as 202610160001 with the 'incoming' branch moved up.
create or replace function public.get_relationship(p_target uuid) returns jsonb
language plpgsql stable security definer set search_path=public,pg_temp as $$
declare v_policy text; v_state text; v_blocked boolean;
begin
  select dm_policy into v_policy from profiles where id=p_target and not coalesce(is_banned,false);
  v_blocked:=social_pair_blocked(auth.uid(),p_target);
  v_state:='new';
  if v_policy is null or v_blocked or not social_active() or p_target=auth.uid() then v_state:='blocked';
  elsif v_policy='nobody' then v_state:='closed';
  elsif exists(select 1 from dm_requests where requester_id=p_target and target_id=auth.uid() and status='pending') then v_state:='incoming';
  elsif v_policy='everyone' or exists(select 1 from follows where follower_id=p_target and following_id=auth.uid())
    or exists(select 1 from dm_requests where status='accepted' and ((requester_id=auth.uid() and target_id=p_target) or (target_id=auth.uid() and requester_id=p_target))) then v_state:='accepted';
  elsif exists(select 1 from dm_requests where requester_id=auth.uid() and target_id=p_target) then v_state:='requested';
  elsif v_policy='following' then v_state:='closed'; end if;
  return jsonb_build_object('following',exists(select 1 from follows where follower_id=auth.uid() and following_id=p_target),
    'requested',exists(select 1 from follow_requests where requester_id=auth.uid() and target_id=p_target),
    'private',coalesce((select is_private from profiles where id=p_target),true),
    'can_view',can_view_author(p_target),'blocked',v_blocked,'dm_state',v_state);
end $$;

-- Repair pairs already stuck by the old order: the recipient has replied, so
-- the request was accepted in everything but name.
update public.dm_requests r set status = 'accepted'
 where r.status = 'pending'
   and exists(select 1 from public.messages m
               where m.sender_id = r.target_id and m.receiver_id = r.requester_id);
