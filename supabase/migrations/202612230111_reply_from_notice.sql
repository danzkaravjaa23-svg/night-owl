-- 2026-12-23. Safe to run twice.
-- Answering a message on the notice itself, without opening the app. The app
-- is not running then, so its sign-in cannot be used: every notice of a
-- message carries a ticket, good for one answer, in that chat, from that
-- phone, for a day. Signing out takes the phone's token and its tickets.
begin;
set local lock_timeout = '5s';

create table if not exists admin_private.push_reply (
  ticket uuid primary key default gen_random_uuid(),
  token text not null,
  user_id uuid not null references public.profiles(id) on delete cascade,
  partner_id uuid,
  group_id uuid,
  message_id uuid, -- answered in a group, where many write
  used boolean not null default false,
  created_at timestamptz not null default now()
);
alter table admin_private.push_reply enable row level security;
revoke all on admin_private.push_reply from public, anon, authenticated;
create index if not exists push_reply_user_idx on admin_private.push_reply(user_id);
create index if not exists push_reply_created_idx on admin_private.push_reply(created_at);

-- Gives every phone in p_tokens a ticket of its own ('reply').
create or replace function public.push_reply_tickets(p_tokens jsonb, p_partner uuid, p_group uuid, p_message uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare result jsonb;
begin
  delete from admin_private.push_reply where created_at < now() - interval '2 days';
  with given as (select e.value as v, e.ordinality as n from jsonb_array_elements(p_tokens) with ordinality e),
  made as (
    insert into admin_private.push_reply(token, user_id, partner_id, group_id, message_id)
    select t.token, t.user_id, p_partner, p_group, p_message
      from given g join public.push_tokens t on t.token = g.v->>'token'
    returning ticket, token)
  select coalesce(jsonb_agg(g.v || jsonb_build_object('reply', m.ticket) order by g.n), '[]'::jsonb)
    into result from given g left join made m on m.token = g.v->>'token';
  return result;
exception when others then
  return p_tokens; -- The notice matters more than the answer.
end $$;
revoke all on function public.push_reply_tickets(jsonb, uuid, uuid, uuid) from public, anon, authenticated;

create or replace function public.reply_from_push(p_ticket uuid, p_body text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare r admin_private.push_reply; v_words text := btrim(coalesce(p_body, ''));
begin
  if char_length(v_words) not between 1 and 4000 then
    raise exception 'Invalid message' using errcode = '22023'; end if;
  update admin_private.push_reply p set used = true
   where p.ticket = p_ticket and not p.used and p.created_at > now() - interval '24 hours'
     and exists(select 1 from public.push_tokens t where t.token = p.token and t.user_id = p.user_id)
  returning * into r;
  if not found then
    -- Asked again because the answer to the first time was lost.
    if exists(select 1 from admin_private.push_reply where ticket = p_ticket and used) then return; end if;
    raise exception 'Reply unavailable' using errcode = '42501';
  end if;
  -- As that person, until this call ends: the rules of the chat decide.
  perform set_config('request.jwt.claim.sub', r.user_id::text, true);
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', r.user_id, 'role', 'authenticated')::text, true);
  if r.group_id is not null then
    if not public.social_group_member(r.group_id) then
      raise exception 'Reply unavailable' using errcode = '42501'; end if;
    insert into public.group_messages(group_id, sender_id, body, reply_to)
    values (r.group_id, r.user_id, v_words,
            (select g.id from public.group_messages g where g.id = r.message_id and g.group_id = r.group_id));
    perform public.read_group(r.group_id);
  else
    perform public.send_chat_message(r.partner_id, v_words, null, null);
    update public.messages set is_read = true
     where sender_id = r.partner_id and receiver_id = r.user_id and not coalesce(is_read, false);
  end if;
end $$;
revoke all on function public.reply_from_push(uuid, text) from public;
grant execute on function public.reply_from_push(uuid, text) to anon, authenticated;

-- One change each into the claims as they are now. A request that was not
-- accepted yet gets no ticket: answering would accept it unseen.
do $do$
declare v_def text; v_old text; v_new text;
begin
  v_def := pg_get_functiondef('public.push_claim(text,uuid)'::regprocedure);
  if position('push_reply_tickets' in v_def) = 0 then
    v_old := $x$'thread', thread, 'tokens', tokens, 'voip', voip,$x$;
    v_new := $x$'thread', thread, 'tokens', case when p_kind = 'message' and not is_request
                              then public.push_reply_tickets(tokens, actor, null, p_id) else tokens end, 'voip', voip,$x$;
    if position(v_old in v_def) = 0 then raise exception 'push_claim is not as expected'; end if;
    execute replace(v_def, v_old, v_new);
  end if;
  v_def := pg_get_functiondef('public.push_claim_group(uuid)'::regprocedure);
  if position('push_reply_tickets' in v_def) = 0 then
    v_old := $x$'tokens', tokens, 'voip'$x$;
    v_new := $x$'tokens', public.push_reply_tickets(tokens, null, v_group, p_id), 'voip'$x$;
    if position(v_old in v_def) = 0 then raise exception 'push_claim_group is not as expected'; end if;
    execute replace(v_def, v_old, v_new);
  end if;
end $do$;

notify pgrst, 'reload schema';
commit;
