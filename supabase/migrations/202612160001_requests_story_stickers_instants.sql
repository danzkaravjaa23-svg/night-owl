-- Tester requests of 2026-12-15 and 16:
--   * more than one message while a message request waits for an answer;
--   * stickers on a video story that keep their place and size;
--   * where my own "Яг Одоо" photo went: my photos of the last 24 hours, how
--     many friends receive one and how many have opened it.
-- Additive: older builds keep working as before.
-- Staging first; production with the other staging migrations.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── Message requests ──
-- True while my request to p_target waits for an answer and I have not yet
-- written 30 messages into it. A declined request is closed: nothing more can
-- be sent, and the sender is still only told that it waits.
create or replace function public.dm_request_open(p_target uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select exists(
    select 1 from public.dm_requests r
     where r.requester_id = auth.uid() and r.target_id = p_target
       and r.status = 'pending'
       and (select count(*) from public.messages m
             where m.sender_id = r.requester_id and m.receiver_id = r.target_id
               and m.created_at >= r.created_at) < 30);
$$;
revoke all on function public.dm_request_open(uuid) from public, anon, authenticated;

-- Unchanged except for can_message, which says whether a message can be sent
-- now. dm_state stays 'requested', so older builds keep waiting.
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
    'can_view',can_view_author(p_target),'blocked',v_blocked,'dm_state',v_state,
    'can_message',v_state in ('new','accepted') or (v_state='requested' and dm_request_open(p_target)));
end $$;

-- Both unchanged except that they ask can_message. (202611030009 added the
-- approved check to send_direct_message; it stays.)
create or replace function public.send_direct_message(p_receiver uuid,p_body text,p_note text default null,p_story uuid default null,p_venue text default null)
returns uuid language plpgsql security definer set search_path=public,pg_temp as $$
declare v_rel jsonb; v_id uuid; v_media text;
begin
  perform 1 from profiles where id in (auth.uid(),p_receiver) order by id for update;
  v_rel:=get_relationship(p_receiver);
  if not coalesce((v_rel->>'can_message')::boolean,false) then raise exception 'Message unavailable' using errcode='42501'; end if;
  if length(trim(p_body)) not between 1 and 2000 or length(coalesce(p_note,''))>300 then
    raise exception 'Invalid message' using errcode='22023'; end if;
  if (select count(*) from messages where sender_id=auth.uid() and created_at>now()-interval '1 minute')>=30 then
    raise exception 'Slow down' using errcode='54000'; end if;
  if p_story is not null then
    select media_url into v_media from stories where moderation_status='approved' and id=p_story and expires_at>now() and can_view_author(user_id);
    if not found then raise exception 'Story unavailable' using errcode='42501'; end if;
  end if;
  if p_venue is not null and not exists(select 1 from venue_catalog where ref=p_venue) then
    raise exception 'Venue unavailable' using errcode='22023'; end if;
  if v_rel->>'dm_state'='new' then insert into dm_requests(requester_id,target_id) values(auth.uid(),p_receiver); end if;
  insert into messages(sender_id,receiver_id,body,is_read,note_text,story_media_url,venue_ref)
    values(auth.uid(),p_receiver,trim(p_body),false,p_note,v_media,p_venue) returning id into v_id;
  return v_id;
end $$;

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
  -- A new message brings a hidden chat back for the receiver, like Instagram.
  update public.dm_chat_state set hidden_at = null where user_id = p_receiver and partner_id = me;
  return v_id;
end $$;
-- ── End of message requests ──

-- A request rings the phone once, however many messages follow it: the later
-- ones are marked as pushed before push_claim sees them, so it leaves them.
create or replace function public.dm_request_one_push()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  if exists(select 1 from public.dm_requests r
              join public.messages m
                on m.sender_id = r.requester_id and m.receiver_id = r.target_id
               and m.created_at >= r.created_at
             where r.requester_id = new.sender_id and r.target_id = new.receiver_id
               and r.status = 'pending') then
    -- A day back, so it does not count toward the hourly limit of pushes.
    new.push_sent_at := now() - interval '1 day';
  end if;
  return new;
end $$;
revoke all on function public.dm_request_one_push() from public, anon, authenticated;
drop trigger if exists dm_request_one_push on public.messages;
create trigger dm_request_one_push before insert on public.messages
  for each row execute function public.dm_request_one_push();

-- ── Stickers on a video story ──
-- A photo story has its stickers in the picture; a video cannot. Each one is
-- {"t": sticker or emoji, "x": 0-1, "y": 0-1, "s": size, "a": angle}.
create or replace function public.story_stickers_valid(p jsonb)
returns boolean language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case
    when p is null then true
    when jsonb_typeof(p) <> 'array' then false
    when jsonb_array_length(p) > 20 or pg_column_size(p) > 8192 then false
    else not exists(
      select 1 from jsonb_array_elements(p) e
       where jsonb_typeof(e) <> 'object'
          or jsonb_typeof(e->'t') is distinct from 'string'
          or char_length(e->>'t') not between 1 and 64
          or jsonb_typeof(e->'x') is distinct from 'number'
          or jsonb_typeof(e->'y') is distinct from 'number'
          or jsonb_typeof(e->'s') is distinct from 'number'
          or jsonb_typeof(e->'a') is distinct from 'number')
  end;
$$;
-- A check runs with the rights of whoever writes the story: without this no
-- one could publish a story at all.
revoke all on function public.story_stickers_valid(jsonb) from public, anon;
grant execute on function public.story_stickers_valid(jsonb) to authenticated, service_role;
alter table public.stories add column if not exists stickers jsonb;
alter table public.stories drop constraint if exists stories_stickers_valid;
alter table public.stories add constraint stories_stickers_valid
  check (public.story_stickers_valid(stickers));

-- ── My own instants ──
-- How many friends an instant reaches, and mine of the last 24 hours, newest
-- first. The photo itself comes from open_instant, which gives senders their
-- own as often as they like.
-- (my_instants() of 202612090001 gives the rows only, and stays as it is.)
create or replace function public.my_instants_summary()
returns jsonb language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select case when auth.uid() is null then null else jsonb_build_object(
    'friends', (select count(*) from public.follows f
                  join public.profiles p on p.id = f.follower_id and not coalesce(p.is_banned, false)
                 where f.following_id = auth.uid()
                   and public.instant_pair_allowed(auth.uid(), f.follower_id)),
    'sent', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', i.id, 'created_at', i.created_at,
               'views', (select count(*) from public.instant_views v where v.instant_id = i.id))
             order by i.created_at desc)
        from public.instants i
       where i.user_id = auth.uid() and i.expires_at > now()), '[]'::jsonb)) end;
$$;
revoke all on function public.my_instants_summary() from public, anon;
grant execute on function public.my_instants_summary() to authenticated;

notify pgrst, 'reload schema';
commit;
