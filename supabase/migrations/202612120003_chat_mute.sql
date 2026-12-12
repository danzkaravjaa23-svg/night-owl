-- Mute one chat (tester request of 2026-12-12): no push for that person's
-- messages, no in-app chime (the app reads muted_at from my_chat_state); the
-- chat still shows the messages as unread. The other person is never told.
-- Calls still ring. Only push_claim gains the 'muted' skip; the rest of it is
-- 202612120002 unchanged.

alter table public.dm_chat_state add column if not exists muted_at timestamptz;

create or replace function public.mute_chat(p_partner uuid, p_muted boolean default true)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_partner is null or p_partner = me then raise exception 'Invalid chat' using errcode = '22023'; end if;
  insert into public.dm_chat_state(user_id, partner_id) values (me, p_partner) on conflict do nothing;
  update public.dm_chat_state set
    muted_at = case when coalesce(p_muted, true) then coalesce(muted_at, now()) else null end
  where user_id = me and partner_id = p_partner;
end $$;
revoke all on function public.mute_chat(uuid, boolean) from public, anon;
grant execute on function public.mute_chat(uuid, boolean) to authenticated;

-- Same rows as before plus muted_at (the return type changes, so the
-- function is recreated; older builds read the columns they know by name).
drop function if exists public.my_chat_state();
create function public.my_chat_state()
returns table(partner_id uuid, pinned_at timestamptz, hidden_at timestamptz,
              archived_at timestamptz, muted_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select s.partner_id, s.pinned_at, s.hidden_at, s.archived_at, s.muted_at
    from public.dm_chat_state s
   where s.user_id = auth.uid()
     and (s.pinned_at is not null or s.hidden_at is not null
          or s.archived_at is not null or s.muted_at is not null);
$$;
revoke all on function public.my_chat_state() from public, anon;
grant execute on function public.my_chat_state() to authenticated;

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
  -- The recipient muted this chat: the message stays unread in the app,
  -- the phone stays quiet. Calls are not messages and still ring.
  elsif p_kind = 'message' and exists(select 1 from public.dm_chat_state s
                where s.user_id = recipient and s.partner_id = actor
                  and s.muted_at is not null) then
    skip := 'muted';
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
