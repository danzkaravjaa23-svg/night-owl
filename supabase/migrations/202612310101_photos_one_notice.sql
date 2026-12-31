-- 2026-12-31. Safe to run twice.
-- Up to ten photos are sent together since build 43, each its own message:
-- the other phone rang ten times, and 30 unread notices an hour are all a
-- chat may give. The photos that follow within a minute now stay quiet.
begin;
set local lock_timeout = '5s';

-- True for a photo or video without words when the same person's last one in
-- this chat was told of within the minute (and is not read yet).
-- shortcut: the number on the icon waits for the next notice; send a silent
-- one here if anybody misses it.
create or replace function public.push_in_row(p_kind text, p_id uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select case p_kind
    when 'message' then exists(
      select 1 from public.messages m
        join public.messages b on b.sender_id = m.sender_id and b.receiver_id = m.receiver_id and b.id <> m.id
       where m.id = p_id and m.media_path is not null and m.body in ('📷 Зураг', '🎬 Бичлэг')
         and b.media_path is not null and not coalesce(b.is_read, false)
         and b.created_at > now() - interval '5 minutes' and b.push_sent_at > now() - interval '1 minute')
    when 'group_message' then exists(
      select 1 from public.group_messages m
        join public.group_messages b on b.group_id = m.group_id and b.sender_id = m.sender_id and b.id <> m.id
        join admin_private.group_push p on p.message_id = b.id
       where m.id = p_id and m.media_path is not null and m.body in ('📷 Зураг', '🎬 Бичлэг')
         and b.media_path is not null
         and b.created_at > now() - interval '5 minutes' and p.created_at > now() - interval '1 minute')
    else false end;
$$;
revoke all on function public.push_in_row(text, uuid) from public, anon, authenticated;

-- One line into push_claim as it is now (it was changed in place before).
do $patch$
declare
  v_def text := pg_get_functiondef('public.push_claim(text,uuid)'::regprocedure);
  v_test constant text := $q$  if p_kind = 'test' then return public.push_claim_test(p_id); end if;$q$;
begin
  if strpos(v_def, 'push_in_row') > 0 then return; end if; -- done already
  if strpos(v_def, v_test) = 0 then raise exception 'unexpected text of push_claim'; end if;
  execute replace(v_def, v_test, v_test || $q$
  if public.push_in_row(p_kind, p_id) then return null; end if;$q$);
end
$patch$;

notify pgrst, 'reload schema';
commit;
