-- 2026-12-24. Safe to run twice.
-- The number on the app's icon; who has seen a group message, who is writing
-- there, and a name written with @ that reaches a muted phone.
begin;
set local lock_timeout = '5s';

-- ── The number on the icon ──
-- What the app itself marks: unread messages, groups that are not muted, and
-- notices. As unread_dm_count(), for a person who is not signed in here: what
-- the rules of the table hide from them (blocks, deleted for me) is left out.
create or replace function public.push_badge_count(p_user uuid)
returns integer language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select least(9999,
    (select count(*) from public.messages m
       join public.profiles p on p.id = m.sender_id and not coalesce(p.is_banned, false)
       left join public.dm_chat_state s on s.user_id = p_user and s.partner_id = m.sender_id
      where m.receiver_id = p_user and m.is_read = false
        and (s.hidden_at is null or m.created_at > s.hidden_at)
        and not public.social_pair_blocked(m.sender_id, p_user)
        and not exists(select 1 from public.dm_message_hides h
                        where h.user_id = p_user and h.message_id = m.id))
    + coalesce((select sum(g.unread) from public.group_chat_state g
                 where g.user_id = p_user and g.muted_at is null), 0)
    + (select count(*) from public.notifications n
        where n.user_id = p_user and not coalesce(n.is_read, false) and n.type is distinct from 'message')
  )::integer;
$$;
revoke all on function public.push_badge_count(uuid) from public, anon, authenticated;

create or replace function public.push_badges(p_tokens jsonb)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  return (
    with given as (select e.value as v, e.ordinality as n from jsonb_array_elements(p_tokens) with ordinality e),
    owned as (select g.v, g.n, t.user_id from given g left join public.push_tokens t on t.token = g.v->>'token'),
    -- Builds before 35 never take the number away again.
    counted as (select u.user_id, public.push_badge_count(u.user_id) as badge
                  from (select distinct user_id from owned where user_id is not null) u
                 where exists(select 1 from public.push_device_state d
                               where d.user_id = u.user_id and d.platform = 'ios' and d.app_build::integer >= 35))
    select coalesce(jsonb_agg(o.v || jsonb_build_object('badge', c.badge) order by o.n), '[]'::jsonb)
      from owned o left join counted c on c.user_id = o.user_id);
exception when others then
  return p_tokens; -- The notice matters more than its number.
end $$;
revoke all on function public.push_badges(jsonb) from public, anon, authenticated;

-- ── Seen in a group ──
alter table public.group_chat_state add column if not exists read_at timestamptz;
create or replace function public.read_group(p_group uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.social_group_member(p_group) then return; end if;
  insert into public.group_chat_state(group_id, user_id, unread, read_at)
  values (p_group, auth.uid(), 0, now())
  on conflict (group_id, user_id) do update set unread = 0, read_at = excluded.read_at;
end $$;

-- Up to when each other member has read, for the members only.
create or replace function public.group_seen(p_group uuid)
returns table(user_id uuid, read_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select s.user_id, s.read_at from public.group_chat_state s
    join public.group_members m on m.group_id = s.group_id and m.user_id = s.user_id
   where s.group_id = p_group and s.read_at is not null and s.user_id <> auth.uid()
     and public.social_group_member(p_group);
$$;
revoke all on function public.group_seen(uuid) from public, anon;
grant execute on function public.group_seen(uuid) to authenticated;

-- ── Writing in a group ──
-- The live channel 'typing:group:<id>', beside that of two people
-- (202612230108): its members only.
create or replace function public.typing_group_member(p_topic text)
returns boolean language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  return p_topic ~ '^typing:group:[0-9a-f-]{36}$'
     and public.social_group_member(substr(p_topic, 14)::uuid);
exception when others then return false;
end $$;
revoke all on function public.typing_group_member(text) from public, anon;
grant execute on function public.typing_group_member(text) to authenticated;
drop policy if exists group_typing_listen on realtime.messages;
create policy group_typing_listen on realtime.messages for select to authenticated
  using (extension = 'broadcast' and public.typing_group_member((select realtime.topic())));
drop policy if exists group_typing_tell on realtime.messages;
create policy group_typing_tell on realtime.messages for insert to authenticated
  with check (extension = 'broadcast' and public.typing_group_member((select realtime.topic())));

-- ── The claims, changed in place ──
do $do$
declare v_def text; v_old text;
begin
  v_def := pg_get_functiondef('public.push_claim(text,uuid)'::regprocedure);
  if position('push_badges' in v_def) = 0 then
    v_old := $x$'tokens', case when p_kind = 'message' and not is_request$x$;
    if position(v_old in v_def) = 0 or position($x$else tokens end, 'voip'$x$ in v_def) = 0 then
      raise exception 'push_claim is not as expected'; end if;
    v_def := replace(v_def, v_old, $x$'tokens', public.push_badges(case when p_kind = 'message' and not is_request$x$);
    execute replace(v_def, $x$else tokens end, 'voip'$x$, $x$else tokens end), 'voip'$x$);
  end if;
  v_def := pg_get_functiondef('public.push_claim_group(uuid)'::regprocedure);
  if position('push_badges' in v_def) = 0 then
    v_old := $x$public.push_reply_tickets(tokens, null, v_group, p_id)$x$;
    if position(v_old in v_def) = 0 then raise exception 'push_claim_group is not as expected'; end if;
    v_def := replace(v_def, v_old, 'public.push_badges(' || v_old || ')');
    -- Somebody named with @ hears of it, also when the group is muted.
    v_old := 'and m.user_id <> actor and s.muted_at is null';
    if position(v_old in v_def) = 0 then raise exception 'push_claim_group is not as expected'; end if;
    execute replace(v_def, v_old, $x$and m.user_id <> actor
             and (s.muted_at is null or (coalesce(p.username, '') <> '' and body_text ~* (
                  '(^|[^[:alnum:]_.])@' || regexp_replace(p.username, '([^[:alnum:]_])', '\\\1', 'g') || '($|[^[:alnum:]_])')))$x$);
  end if;
end $do$;

notify pgrst, 'reload schema';
commit;
