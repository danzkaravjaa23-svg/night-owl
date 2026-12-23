-- Three faults of the chats (audit of 2026-12-23):
--   * answering somebody who wrote first became a message request, and the
--     one who had written could not go on until they accepted it;
--   * a chat I deleted came back with all its old messages when the other
--     person sent a photo, voice message, file, place or reply;
--   * a moderator could no longer open a reported chat photo, video, voice
--     message or file: 202612150001 wrote chat_media_readable anew without
--     that part, and files of group messages were never passed on.
-- Only functions and the requests already stuck; it can be run again.
-- Staging first; production with the other staging migrations.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── An answer is an ordinary message ──
-- As in 202612160001, and 'accepted' also when they wrote to me first. A
-- request one of us declined stays closed: theirs, and mine unless they have
-- written after it.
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
    or exists(select 1 from dm_requests where status='accepted' and ((requester_id=auth.uid() and target_id=p_target) or (target_id=auth.uid() and requester_id=p_target)))
    or exists(select 1 from messages m where m.sender_id=p_target and m.receiver_id=auth.uid()
      and not exists(select 1 from dm_requests r where r.status='declined'
        and ((r.requester_id=p_target and r.target_id=auth.uid())
          or (r.requester_id=auth.uid() and r.target_id=p_target and r.created_at>=m.created_at)))) then v_state:='accepted';
  elsif exists(select 1 from dm_requests where requester_id=auth.uid() and target_id=p_target) then v_state:='requested';
  elsif v_policy='following' then v_state:='closed'; end if;
  return jsonb_build_object('following',exists(select 1 from follows where follower_id=auth.uid() and following_id=p_target),
    'requested',exists(select 1 from follow_requests where requester_id=auth.uid() and target_id=p_target),
    'private',coalesce((select is_private from profiles where id=p_target),true),
    'can_view',can_view_author(p_target),'blocked',v_blocked,'dm_state',v_state,
    'can_message',v_state in ('new','accepted') or (v_state='requested' and dm_request_open(p_target)));
end $$;
revoke all on function public.get_relationship(uuid) from public;
grant execute on function public.get_relationship(uuid) to anon, authenticated;

-- The pairs already stuck: the one who is asked had written first.
update public.dm_requests r set status = 'accepted'
 where r.status = 'pending'
   and exists(select 1 from public.messages m
               where m.sender_id = r.target_id and m.receiver_id = r.requester_id);

-- ── A deleted chat ──
-- As in 202612160001 without the last step, which made a deleted chat whole
-- again. It is not needed: the list shows the chat as soon as a newer message
-- exists, and the older ones stay hidden.
create or replace function public.send_chat_message(
  p_receiver uuid, p_body text, p_media_path text default null, p_reply uuid default null)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v_rel jsonb; v_id uuid; v_body text := btrim(coalesce(p_body, ''));
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  perform 1 from public.profiles where id in (me, p_receiver) order by id for update;
  v_rel := public.get_relationship(p_receiver);
  if not coalesce((v_rel->>'can_message')::boolean, false) then
    raise exception 'Message unavailable' using errcode = '42501'; end if;
  if p_media_path is not null then
    if split_part(p_media_path, '/', 1) <> me::text or strpos(p_media_path, '..') > 0
       or not exists(select 1 from storage.objects where bucket_id = 'chat' and name = p_media_path) then
      raise exception 'Photo unavailable' using errcode = '22023'; end if;
    if v_body = '' then
      v_body := case when lower(p_media_path) ~ '\.(mp4|mov)$' then '🎬 Бичлэг' else '📷 Зураг' end;
    end if;
  end if;
  if char_length(v_body) not between 1 and 2000 then
    raise exception 'Invalid message' using errcode = '22023'; end if;
  if p_reply is not null and not exists(select 1 from public.messages m where m.id = p_reply
       and ((m.sender_id = me and m.receiver_id = p_receiver) or (m.sender_id = p_receiver and m.receiver_id = me))) then
    raise exception 'Reply unavailable' using errcode = '22023'; end if;
  if (select count(*) from public.messages where sender_id = me and created_at > now() - interval '1 minute') >= 30 then
    raise exception 'Slow down' using errcode = '54000'; end if;
  if v_rel->>'dm_state' = 'new' then
    insert into public.dm_requests(requester_id, target_id) values (me, p_receiver) on conflict do nothing;
  end if;
  insert into public.messages(sender_id, receiver_id, body, is_read, media_path, reply_to)
  values (me, p_receiver, v_body, false, p_media_path, p_reply) returning id into v_id;
  return v_id;
end $$;
revoke all on function public.send_chat_message(uuid, text, text, uuid) from public, anon;
grant execute on function public.send_chat_message(uuid, text, text, uuid) to authenticated;

-- ── What was reported reaches the moderator ──
-- As in 202612150001, and once more a moderator for a file somebody reported.
create or replace function public.chat_media_readable(p_name text)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  with wanted(path) as (
    select p_name
    union all
    select left(p_name, char_length(p_name) - 10)
     where char_length(p_name) > 10 and right(p_name, 10) = '.thumb.jpg')
  select auth.uid() is not null and (
    split_part(p_name, '/', 1) = auth.uid()::text
    or exists(select 1 from public.messages m
               where m.media_path in (select path from wanted)
                 and auth.uid() in (m.sender_id, m.receiver_id))
    or exists(select 1 from public.group_messages g
                join public.group_members me on me.group_id = g.group_id and me.user_id = auth.uid()
               where g.media_path in (select path from wanted))
    or (public.is_admin() and exists(select 1 from public.reports r
               where r.target_type in ('message', 'group_message')
                 and r.target_snapshot->>'chat_media_path' in (select path from wanted))));
$$;
revoke all on function public.chat_media_readable(text) from public, anon;
grant execute on function public.chat_media_readable(text) to authenticated;

-- As in 202612110006, and the file of a group message too.
create or replace function public.ugc_report_capture()
returns trigger language plpgsql
set search_path to 'pg_catalog', 'public', 'pg_temp' as $function$
declare tbl text; owner_col text; r jsonb; body text; media text; media_parts text[]; chat_media text;
begin
  if current_setting('role',true)='service_role'
     or (auth.uid() is null and coalesce(current_setting('role',true),'none') not in ('anon','authenticated')
         and session_user not in ('anon','authenticated')) then
    return new;
  end if;
  tbl:=case new.target_type when 'post' then 'posts' when 'comment' then 'comments' when 'user' then 'profiles'
    when 'venue' then 'venues' when 'story' then 'stories' when 'message' then 'messages'
    when 'group_message' then 'group_messages' when 'event' then 'events' when 'review' then 'venue_reviews'
    when 'note' then 'notes' when 'collection' then 'place_collections' end;
  owner_col:=case new.target_type when 'user' then 'id' when 'venue' then 'owner_id' when 'event' then 'organizer_id'
    when 'message' then 'sender_id' when 'group_message' then 'sender_id' else 'user_id' end;
  if tbl is null then raise exception 'Invalid report type' using errcode='22023'; end if;
  execute format('select to_jsonb(t) from public.%I t where id=$1',tbl) into r using new.target_id;
  if r is null then raise exception 'Report target unavailable' using errcode='42501'; end if;
  new.target_author_id:=(r->>owner_col)::uuid;
  body:=left(coalesce(r->>'text',r->>'body',r->>'caption',r->>'comment',r->>'description',r->>'bio',
                      r->>'title',r->>'name',r->>'username',''),2000);
  media:=case when new.target_type in ('post','story') then r->>'media_url'
    when new.target_type='message' then r->>'story_media_url'
    when new.target_type='review' then r->'photos'->>0
    when new.target_type in ('event','venue','user') then coalesce(r->>'cover_url',r->>'avatar_url')
    else null end;
  media_parts:=regexp_match(coalesce(media,''),'/storage/v1/object/public/(posts|stories|avatars|venues)/([^/?#]+)/([^?#]+)$');
  if media_parts is not null and not public.social_media_readable(media_parts[1],media_parts[2]||'/'||media_parts[3]) then
    media:=null; media_parts:=null;
  end if;
  -- What was sent in the chat or group: the reporter is in it, so the file is
  -- theirs to show; the moderator reads it through chat_media_readable.
  if new.target_type in ('message','group_message') then
    chat_media:=nullif(r->>'media_path','');
  end if;
  new.target_snapshot:=jsonb_build_object('body',body,'media_url',media,
    'media_owner',case when media_parts is not null then media_parts[2] else null end,
    'note_text',case when new.target_type='message' then left(r->>'note_text',300) else null end,
    'chat_media_path',chat_media);
  return new;
end $function$;
revoke all on function public.ugc_report_capture() from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
