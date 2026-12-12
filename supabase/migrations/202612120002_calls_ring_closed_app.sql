-- Calls ring like a phone call, also with the app closed or the phone locked
-- (build 16+). The app registers a PushKit VoIP token next to its
-- notification token; a call notification for a call that still rings goes
-- to the VoIP token as a VoIP push (call id, caller, audio/video), which iOS
-- shows through CallKit, and skips that phone's notification token. Every
-- other push stays an ordinary notification, sent to notification tokens
-- only. Older builds never register a VoIP token and keep the old call push.
-- Staging first; production with the other staging migrations.

alter table public.push_tokens add column if not exists kind text not null default 'alert';
alter table public.push_tokens drop constraint if exists push_tokens_kind_check;
alter table public.push_tokens add constraint push_tokens_kind_check check (kind in ('alert', 'voip'));
-- For a VoIP token: the same phone's notification token (call alerts skip it).
alter table public.push_tokens add column if not exists alert_token text;
alter table public.push_tokens drop constraint if exists push_tokens_alert_token_check;
alter table public.push_tokens add constraint push_tokens_alert_token_check
  check (alert_token is null or (kind = 'voip' and alert_token ~ '^[0-9a-f]{64,200}$'));
create index if not exists push_tokens_user_kind_idx on public.push_tokens(user_id, kind);

-- Notification tokens: unchanged, except that the 10-device limit counts
-- notification tokens only.
create or replace function public.register_push_token(p_token text, p_environment text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_token is null or p_token !~ '^[0-9a-f]{64,200}$'
     or p_environment not in ('production', 'development') then
    raise exception 'Invalid push token' using errcode = '22023';
  end if;
  insert into public.push_tokens(token, user_id, environment, kind)
  values (p_token, me, p_environment, 'alert')
  on conflict (token) do update
    set user_id = excluded.user_id, environment = excluded.environment,
        kind = 'alert', alert_token = null, updated_at = now();
  -- Keep at most 10 devices per account; the oldest registrations go first.
  delete from public.push_tokens t
   where t.user_id = me and t.kind = 'alert'
     and t.token not in (select token from public.push_tokens
                          where user_id = me and kind = 'alert' order by updated_at desc limit 10);
end $$;

-- VoIP tokens: same rules (the device belongs to whoever signs in on it now,
-- at most 10 per account). unregister_push_token drops either kind.
create or replace function public.register_voip_token(p_token text, p_environment text,
                                                      p_alert_token text default null)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_token is null or p_token !~ '^[0-9a-f]{64,200}$'
     or p_environment not in ('production', 'development')
     or (p_alert_token is not null and p_alert_token !~ '^[0-9a-f]{64,200}$') then
    raise exception 'Invalid push token' using errcode = '22023';
  end if;
  insert into public.push_tokens(token, user_id, environment, kind, alert_token)
  values (p_token, me, p_environment, 'voip', p_alert_token)
  on conflict (token) do update
    set user_id = excluded.user_id, environment = excluded.environment,
        kind = 'voip', alert_token = excluded.alert_token, updated_at = now();
  delete from public.push_tokens t
   where t.user_id = me and t.kind = 'voip'
     and t.token not in (select token from public.push_tokens
                          where user_id = me and kind = 'voip' order by updated_at desc limit 10);
end $$;
revoke all on function public.register_voip_token(text, text, text) from public, anon;
grant execute on function public.register_voip_token(text, text, text) to authenticated;

-- The self-test is a notification: it counts and reaches notification tokens.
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
  select count(*) into devices from public.push_tokens where user_id = me and kind = 'alert';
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
    into tokens from public.push_tokens t where t.user_id = recipient and t.kind = 'alert';
  if tokens = '[]'::jsonb then
    insert into admin_private.push_log(kind, row_id, status, reason) values ('test', p_id, 0, 'no_device');
    return null;
  end if;
  return jsonb_build_object('title', 'Night Owl', 'body', 'Туршилтын мэдэгдэл амжилттай ирлээ.',
                            'route', '/notifications', 'thread', 'test', 'tokens', tokens);
end $$;
revoke all on function public.push_claim_test(uuid) from public, anon, authenticated;
grant execute on function public.push_claim_test(uuid) to service_role;

create or replace function public.push_claim(p_kind text, p_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  cfg admin_private.push_config;
  recipient uuid; actor uuid; body_text text; kind_type text; post uuid;
  actor_label text; is_request boolean := false;
  title text; alert text; route text; thread text; recent integer;
  tokens jsonb; voip jsonb := '[]'::jsonb; skip text;
  call_id uuid; call_kind text;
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

  -- A call that still rings goes to the phones' VoIP tokens (CallKit shows
  -- it, also with the app closed); those phones get no second call alert.
  if kind_type = 'call' then
    select c.id, c.kind into call_id, call_kind from public.calls c
     where c.caller_id = actor and c.callee_id = recipient and c.status = 'ringing'
       and c.created_at > now() - interval '1 minute'
     order by c.created_at desc limit 1;
  end if;
  if call_id is not null then
    select coalesce(jsonb_agg(jsonb_build_object('token', v.token, 'environment', v.environment)), '[]'::jsonb)
      into voip from public.push_tokens v where v.user_id = recipient and v.kind = 'voip';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('token', t.token, 'environment', t.environment)), '[]'::jsonb)
    into tokens from public.push_tokens t
   where t.user_id = recipient and t.kind = 'alert'
     and not (voip <> '[]'::jsonb and exists (
           select 1 from public.push_tokens v
            where v.user_id = recipient and v.kind = 'voip' and v.alert_token = t.token));
  if tokens = '[]'::jsonb and voip = '[]'::jsonb then
    insert into admin_private.push_log(kind, row_id, status, reason) values (p_kind, p_id, 0, 'no_device');
    return null;
  end if;

  return jsonb_build_object('title', title, 'body', alert, 'route', route,
                            'thread', thread, 'tokens', tokens, 'voip', voip,
                            'call', case when voip = '[]'::jsonb then null else jsonb_build_object(
                              'id', call_id, 'caller', actor_label, 'caller_id', actor,
                              'video', call_kind = 'video') end);
end $$;
revoke all on function public.push_claim(text, uuid) from public, anon, authenticated;
grant execute on function public.push_claim(text, uuid) to service_role;
