-- 2026-12-23. Safe to run twice.
-- Groups, beside Instagram's: nobody was told of a group message, the list
-- did not mark it, and it could not be answered, reacted to or taken back.
-- And the author of a post may delete what others wrote under it.
begin;
set local lock_timeout = '5s';

-- ── Answers, reactions and taking back ──
alter table public.group_messages add column if not exists reply_to uuid references public.group_messages(id) on delete set null;
-- Who gave which emoji. On the row itself, so open chats hear of it at once.
alter table public.group_messages add column if not exists reactions jsonb not null default '{}'::jsonb;
alter table public.group_messages add column if not exists unsent_at timestamptz;
create index if not exists group_messages_reply_idx on public.group_messages(reply_to) where reply_to is not null;

-- Polls, reactions and taking back go through the functions only.
drop policy if exists group_messages_no_direct_poll on public.group_messages;
create policy group_messages_no_direct_poll on public.group_messages as restrictive
  for insert to authenticated
  with check (poll_id is null and poll_version = 0 and reactions = '{}'::jsonb and unsent_at is null);

-- As in 202612190001, and an answer stays inside its group.
create or replace function public.guard_group_message() returns trigger
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
begin
  if current_user not in ('anon', 'authenticated') then return new; end if;
  if char_length(btrim(coalesce(new.body, ''))) = 0 or char_length(new.body) > 4000 then
    raise exception 'Invalid message' using errcode = '22023'; end if;
  if (select count(*) from public.group_messages
       where sender_id = new.sender_id and created_at > now() - interval '1 minute') >= 30 then
    raise exception 'Slow down' using errcode = '54000'; end if;
  if new.reply_to is not null and not exists(
      select 1 from public.group_messages g where g.id = new.reply_to and g.group_id = new.group_id) then
    new.reply_to := null; end if;
  return new;
end $$;

-- p_emoji null takes my reaction back. Answers with all reactions.
create or replace function public.react_to_group_message(p_message uuid, p_emoji text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); result jsonb;
begin
  if p_emoji is not null and p_emoji not in ('❤️', '😂', '😮', '😢', '😡', '👍') then
    raise exception 'Invalid reaction' using errcode = '22023'; end if;
  update public.group_messages m
     set reactions = case when p_emoji is null then m.reactions - me::text
                          else m.reactions || jsonb_build_object(me::text, p_emoji) end
   where m.id = p_message and m.unsent_at is null and public.social_group_member(m.group_id)
  returning m.reactions into result;
  if result is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  return result;
end $$;
revoke all on function public.react_to_group_message(uuid, text) from public, anon;
grant execute on function public.react_to_group_message(uuid, text) to authenticated;

-- The words, the file and the poll are gone for everybody; the place where
-- they stood says so. (A deleted row would not reach the open chats.)
create or replace function public.unsend_group_message(p_message uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); old_poll uuid;
begin
  select poll_id into old_poll from public.group_messages
   where id = p_message and sender_id = me and unsent_at is null for update;
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
  update public.group_messages
     set body = 'Мессеж устсан', media_path = null, reply_to = null, reactions = '{}'::jsonb,
         poll_id = null, unsent_at = now()
   where id = p_message;
  delete from public.group_polls where id = old_poll;
end $$;
revoke all on function public.unsend_group_message(uuid) from public, anon;
grant execute on function public.unsend_group_message(uuid) to authenticated;

-- Who made the group names it; any member once that person is gone.
create or replace function public.rename_group(p_group uuid, p_name text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if char_length(btrim(coalesce(p_name, ''))) not between 1 and 60 then
    raise exception 'Invalid name' using errcode = '22023'; end if;
  update public.group_chats g set name = btrim(p_name)
   where g.id = p_group and public.social_group_member(g.id)
     and coalesce(g.created_by, auth.uid()) = auth.uid();
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
end $$;
revoke all on function public.rename_group(uuid, text) from public, anon;
grant execute on function public.rename_group(uuid, text) to authenticated;

-- ── What I have not read, and which groups are quiet for me ──
-- One row for me and a group: my phone listens to its own rows only.
create table if not exists public.group_chat_state (
  group_id uuid not null references public.group_chats(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  unread integer not null default 0,
  muted_at timestamptz,
  primary key (group_id, user_id)
);
create index if not exists group_chat_state_user_idx on public.group_chat_state(user_id);
alter table public.group_chat_state enable row level security;
revoke all on public.group_chat_state from public, anon, authenticated;
grant select on public.group_chat_state to authenticated;
drop policy if exists group_chat_state_mine on public.group_chat_state;
create policy group_chat_state_mine on public.group_chat_state for select to authenticated
  using (user_id = (select auth.uid()));
do $$ begin
  if not exists(select 1 from pg_publication_tables where pubname = 'supabase_realtime'
                 and schemaname = 'public' and tablename = 'group_chat_state') then
    alter publication supabase_realtime add table public.group_chat_state;
  end if;
end $$;

create or replace function public.count_group_unread() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  -- In one order for everybody: two messages at once never wait for each other.
  insert into public.group_chat_state(group_id, user_id, unread)
  select m.group_id, m.user_id, 1 from public.group_members m
   where m.group_id = new.group_id and m.user_id <> new.sender_id
   order by m.user_id
  on conflict (group_id, user_id) do update set unread = least(group_chat_state.unread + 1, 999);
  return new;
exception when others then
  return new; -- A number must never hold a message back.
end $$;
revoke all on function public.count_group_unread() from public, anon, authenticated;
drop trigger if exists count_group_unread on public.group_messages;
create trigger count_group_unread after insert on public.group_messages
  for each row execute function public.count_group_unread();

-- Who leaves (or deletes the account) leaves no reactions and no number.
create or replace function public.forget_group_member() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  delete from public.group_chat_state where group_id = old.group_id and user_id = old.user_id;
  update public.group_messages set reactions = reactions - old.user_id::text
   where group_id = old.group_id and reactions ? old.user_id::text;
  return old;
end $$;
revoke all on function public.forget_group_member() from public, anon, authenticated;
drop trigger if exists forget_group_member on public.group_members;
create trigger forget_group_member after delete on public.group_members
  for each row execute function public.forget_group_member();

create or replace function public.read_group(p_group uuid)
returns void language sql security definer set search_path = pg_catalog, public, pg_temp as $$
  update public.group_chat_state set unread = 0
   where group_id = p_group and user_id = auth.uid() and unread > 0;
$$;
revoke all on function public.read_group(uuid) from public, anon;
grant execute on function public.read_group(uuid) to authenticated;

create or replace function public.mute_group(p_group uuid, p_muted boolean default true)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.social_group_member(p_group) then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  insert into public.group_chat_state(group_id, user_id, muted_at)
  values (p_group, auth.uid(), case when p_muted then now() end)
  on conflict (group_id, user_id) do update set muted_at = excluded.muted_at;
end $$;
revoke all on function public.mute_group(uuid, boolean) from public, anon;
grant execute on function public.mute_group(uuid, boolean) to authenticated;

-- ── The phones hear of a group message ──
alter table admin_private.push_log drop constraint if exists push_log_kind_check;
alter table admin_private.push_log add constraint push_log_kind_check
  check (kind in ('message', 'notification', 'test', 'group_message'));
-- Which messages were told of: marking the message itself would send its row
-- to every open chat once more.
create table if not exists admin_private.group_push (
  message_id uuid primary key,
  created_at timestamptz not null default now()
);
revoke all on admin_private.group_push from public, anon, authenticated;

create or replace function public.push_claim_group(p_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  cfg admin_private.push_config;
  v_group uuid; actor uuid; body_text text; group_name text; actor_label text;
  busy boolean; tokens jsonb;
begin
  select * into cfg from admin_private.push_config where singleton;
  if not found or not cfg.enabled then return null; end if;
  select m.group_id, m.sender_id, m.body, g.name, coalesce(nullif(p.username, ''), 'Хэн нэгэн')
    into v_group, actor, body_text, group_name, actor_label
    from public.group_messages m
    join public.group_chats g on g.id = m.group_id
    join public.profiles p on p.id = m.sender_id and not coalesce(p.is_banned, false)
   where m.id = p_id and m.unsent_at is null
     and m.created_at > now() - make_interval(mins => cfg.fresh_minutes);
  if v_group is null then return null; end if;
  insert into admin_private.group_push(message_id) values (p_id) on conflict do nothing;
  if not found then return null; end if;
  delete from admin_private.group_push where created_at < now() - interval '1 day';
  -- A lively hour: who has not looked for that long is left in peace.
  busy := (select count(*) from public.group_messages m
            where m.group_id = v_group and m.created_at > now() - interval '1 hour') > cfg.max_per_sender_hour;
  select coalesce(jsonb_agg(jsonb_build_object('token', t.token, 'environment', t.environment)), '[]'::jsonb)
    into tokens
    from (select t.token, t.environment
            from public.group_members m
            join public.profiles p on p.id = m.user_id and not coalesce(p.is_banned, false)
            join public.push_tokens t on t.user_id = m.user_id and t.kind = 'alert'
            left join public.group_chat_state s on s.group_id = m.group_id and s.user_id = m.user_id
           where m.group_id = v_group and m.user_id <> actor and s.muted_at is null
             and not (busy and coalesce(s.unread, 0) > cfg.max_per_sender_hour)
             and not public.social_pair_blocked(m.user_id, actor)
           order by t.updated_at desc limit 200) t;
  if tokens = '[]'::jsonb then
    insert into admin_private.push_log(kind, row_id, status, reason) values ('group_message', p_id, 0, 'no_device');
    return null;
  end if;
  return jsonb_build_object(
    'title', group_name,
    'body', left(actor_label || ': ' || regexp_replace(btrim(coalesce(body_text, '')), '\s+', ' ', 'g'), 160),
    'route', '/group/' || v_group::text, 'thread', 'group:' || v_group::text,
    'tokens', tokens, 'voip', '[]'::jsonb, 'call', null);
end $$;
revoke all on function public.push_claim_group(uuid) from public, anon, authenticated;
grant execute on function public.push_claim_group(uuid) to service_role;

-- As in 202612120003, and a group message goes to the function above.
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
  if p_kind = 'group_message' then return public.push_claim_group(p_id); end if;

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

-- As in 202612080001, with the new kind.
create or replace function public.push_record(p_kind text, p_id uuid, p_results jsonb)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare item jsonb;
begin
  if p_kind is null or p_kind not in ('message', 'notification', 'test', 'group_message') or p_id is null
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

drop trigger if exists push_dispatch_group_message on public.group_messages;
create trigger push_dispatch_group_message after insert on public.group_messages
  for each row execute function public.push_dispatch_enqueue('group_message');

-- ── Comments under my post ──
drop policy if exists "Post authors clear comments" on public.comments;
create policy "Post authors clear comments" on public.comments for delete to authenticated
  using (exists(select 1 from public.posts p where p.id = comments.post_id and p.user_id = (select auth.uid())));
-- As in 202611030003, and the author of the post is let through.
create or replace function public.admin_console_content_delete_guard() returns trigger
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare c admin_private.action_context%rowtype;
begin
  if public.admin_console_maintenance() then return old; end if;
  -- A post's FK cascade must remove all its comments, including other authors'.
  if tg_table_name='comments' then
    -- The author of a post may clear what others wrote under it.
    if public.social_active() and exists(select 1 from public.posts where id=old.post_id and user_id=auth.uid()) then return old; end if;
    if pg_trigger_depth()>1 and not exists(select 1 from public.posts where id=old.post_id) then return old; end if;
    -- Reply cascades can remove another author's reply while the post remains.
    if pg_trigger_depth()>1 and nullif(to_jsonb(old)->>'parent_id','') is not null
       and not exists(select 1 from public.comments where id=(to_jsonb(old)->>'parent_id')::uuid) then return old; end if;
  end if;
  if old.user_id=auth.uid() and public.social_active() then return old; end if;
  select * into c from admin_private.action_context where transaction_id=txid_current() and actor_id=auth.uid();
  if public.is_admin() and ((c.action='delete_post' and tg_table_name='posts' and c.target_id=old.id)
      or (c.action='delete_comment' and tg_table_name='comments' and c.target_id=old.id)) then return old; end if;
  raise exception 'Content moderation requires a server action' using errcode='42501';
end $$;

notify pgrst, 'reload schema';
commit;
