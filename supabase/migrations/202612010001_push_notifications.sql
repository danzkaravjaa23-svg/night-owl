-- Push notifications (APNs) for new direct messages and activity notifications.
--
-- Flow: an AFTER INSERT trigger on public.messages / public.notifications asks
-- pg_net to POST {kind, id} to the "push-dispatch" Edge Function. The function
-- calls public.push_claim(kind, id) with the service role. push_claim marks
-- the row as pushed exactly once and returns the recipient's device tokens
-- plus the alert text, or null when nothing should be sent. A forged or
-- repeated call therefore can only re-deliver nothing: the claim is
-- idempotent, limited to fresh rows and rate-limited per sender/recipient.
--
-- Dispatch is OFF until admin_private.push_config.enabled is set to true with
-- the function URL, so applying this migration alone sends nothing.
-- Inserts never fail because of push: every dispatch error is swallowed.

create extension if not exists pg_net;
create schema if not exists admin_private;

-- ── Device tokens ────────────────────────────────────────────────────────────
create table if not exists public.push_tokens (
  token text primary key check (token ~ '^[0-9a-f]{64,200}$'),
  user_id uuid not null references public.profiles(id) on delete cascade,
  platform text not null default 'ios' check (platform = 'ios'),
  environment text not null check (environment in ('production', 'development')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists push_tokens_user_idx on public.push_tokens(user_id);
alter table public.push_tokens enable row level security;
-- No policies: clients use the two RPCs below; only the service role reads tokens.
revoke all on public.push_tokens from public, anon, authenticated;

-- A device belongs to whoever is signed in on it now: registering moves the
-- token to the current account, so a shared phone never gets the previous
-- account's messages.
create or replace function public.register_push_token(p_token text, p_environment text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_token is null or p_token !~ '^[0-9a-f]{64,200}$'
     or p_environment not in ('production', 'development') then
    raise exception 'Invalid push token' using errcode = '22023';
  end if;
  insert into public.push_tokens(token, user_id, environment)
  values (p_token, me, p_environment)
  on conflict (token) do update
    set user_id = excluded.user_id, environment = excluded.environment, updated_at = now();
  -- Keep at most 10 devices per account; the oldest registrations go first.
  delete from public.push_tokens t
   where t.user_id = me
     and t.token not in (select token from public.push_tokens
                          where user_id = me order by updated_at desc limit 10);
end $$;

-- Holding the token is proof of the device (only the device and our server
-- know it), so the device may drop it without a session: a sign-out that
-- could not reach the server is retried later while signed out.
create or replace function public.unregister_push_token(p_token text)
returns void language sql security definer set search_path = pg_catalog, public, pg_temp as $$
  delete from public.push_tokens where token = p_token;
$$;

revoke all on function public.register_push_token(text, text) from public, anon;
revoke all on function public.unregister_push_token(text) from public;
grant execute on function public.register_push_token(text, text) to authenticated;
grant execute on function public.unregister_push_token(text) to anon, authenticated;

-- ── Once-only claim markers ──────────────────────────────────────────────────
alter table public.messages add column if not exists push_sent_at timestamptz;
alter table public.notifications add column if not exists push_sent_at timestamptz;
-- Partial indexes keep the per-sender rate-limit count to recently pushed rows.
-- (Production rollout: build these with CREATE INDEX CONCURRENTLY first.)
create index if not exists messages_push_rate_idx
  on public.messages(sender_id, receiver_id, push_sent_at) where push_sent_at is not null;
create index if not exists notifications_push_rate_idx
  on public.notifications(actor_id, user_id, push_sent_at) where push_sent_at is not null;

-- ── Private dispatch configuration (singleton) ───────────────────────────────
create table if not exists admin_private.push_config (
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default false,
  dispatch_url text check (dispatch_url is null or dispatch_url ~ '^https://[a-z0-9-]+\.supabase\.co/functions/v1/push-dispatch$'),
  max_per_sender_hour integer not null default 30 check (max_per_sender_hour between 1 and 500),
  fresh_minutes integer not null default 15 check (fresh_minutes between 1 and 120)
);
insert into admin_private.push_config(singleton) values (true) on conflict do nothing;
alter table admin_private.push_config enable row level security;
revoke all on admin_private.push_config from public, anon, authenticated;

-- ── Claim: decide once whether and what to push ──────────────────────────────
create or replace function public.push_claim(p_kind text, p_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  cfg admin_private.push_config;
  recipient uuid; actor uuid; body_text text; kind_type text; post uuid;
  actor_label text; is_request boolean := false;
  title text; alert text; route text; thread text; recent integer;
  tokens jsonb;
begin
  select * into cfg from admin_private.push_config where singleton;
  if not found or not cfg.enabled then return null; end if;

  if p_kind = 'message' then
    update public.messages m set push_sent_at = now()
     where m.id = p_id and m.push_sent_at is null
       and m.created_at > now() - make_interval(mins => cfg.fresh_minutes)
    returning m.receiver_id, m.sender_id, m.body into recipient, actor, body_text;
    if recipient is null then return null; end if;
    select count(*) into recent from public.messages
     where sender_id = actor and receiver_id = recipient
       and push_sent_at > now() - interval '1 hour';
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

  if recent > cfg.max_per_sender_hour then return null; end if;
  if exists(select 1 from public.profiles p
             where p.id in (recipient, actor) and coalesce(p.is_banned, false)) then
    return null;
  end if;
  if public.social_pair_blocked(recipient, actor) then return null; end if;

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
  if tokens = '[]'::jsonb then return null; end if;

  return jsonb_build_object('title', title, 'body', alert, 'route', route,
                            'thread', thread, 'tokens', tokens);
end $$;

-- APNs said the token is gone (410 / BadDeviceToken): forget it.
create or replace function public.push_drop_token(p_token text)
returns void language sql security definer set search_path = pg_catalog, public, pg_temp as $$
  delete from public.push_tokens where token = p_token;
$$;

revoke all on function public.push_claim(text, uuid) from public, anon, authenticated;
revoke all on function public.push_drop_token(text) from public, anon, authenticated;
grant execute on function public.push_claim(text, uuid) to service_role;
grant execute on function public.push_drop_token(text) to service_role;

-- ── Dispatch trigger ─────────────────────────────────────────────────────────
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
      timeout_milliseconds := 5000);
  end if;
  return new;
exception when others then
  return new; -- A push problem must never block a message or notification.
end $$;
revoke all on function public.push_dispatch_enqueue() from public, anon, authenticated;

drop trigger if exists push_dispatch_message on public.messages;
create trigger push_dispatch_message after insert on public.messages
  for each row execute function public.push_dispatch_enqueue('message');
drop trigger if exists push_dispatch_notification on public.notifications;
create trigger push_dispatch_notification after insert on public.notifications
  for each row
  when (new.type is distinct from 'message' and new.actor_id is distinct from new.user_id)
  execute function public.push_dispatch_enqueue('notification');

-- ── Unread badge ─────────────────────────────────────────────────────────────
-- Same visibility as the inbox: RLS already hides blocked partners; banned
-- senders are hidden from the conversation list, so they never count either.
create or replace function public.unread_dm_count()
returns integer language sql stable security invoker set search_path = pg_catalog, public, pg_temp as $$
  select count(*)::integer
    from public.messages m
    join public.profiles p on p.id = m.sender_id
   where m.receiver_id = auth.uid() and m.is_read = false
     and not coalesce(p.is_banned, false);
$$;
revoke all on function public.unread_dm_count() from public, anon;
grant execute on function public.unread_dm_count() to authenticated;
