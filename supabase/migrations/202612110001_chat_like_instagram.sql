-- Chat, closer to Instagram Direct (tester requests for build 13):
--   * edit my own text message for 15 minutes; it then shows "edited";
--   * delete a message only for me (unsend still removes it for both);
--   * archive a chat: out of the main list until I restore it;
--   * short videos in chat, each with a small poster picture.
-- Additive: older app builds keep working (they ignore the new columns).
begin;

-- ── Edit ──
alter table public.messages add column if not exists edited_at timestamptz;

create or replace function public.edit_chat_message(p_message uuid, p_body text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v_body text := btrim(coalesce(p_body, '')); m public.messages%rowtype;
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  select * into m from public.messages where id = p_message and sender_id = me for update;
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
  -- Text only: a photo or video keeps what was sent with it.
  if m.media_path is not null then raise exception 'Not editable' using errcode = '22023'; end if;
  if m.created_at < now() - interval '15 minutes' then
    raise exception 'Edit window closed' using errcode = '22023'; end if;
  if char_length(v_body) not between 1 and 2000 then
    raise exception 'Invalid message' using errcode = '22023'; end if;
  if v_body = m.body then return; end if;
  update public.messages set body = v_body, edited_at = now() where id = p_message;
end $$;
revoke all on function public.edit_chat_message(uuid, text) from public, anon;
grant execute on function public.edit_chat_message(uuid, text) to authenticated;

-- ── Delete for me ──
create table if not exists public.dm_message_hides (
  user_id uuid not null references public.profiles(id) on delete cascade,
  message_id uuid not null references public.messages(id) on delete cascade,
  hidden_at timestamptz not null default now(),
  primary key (user_id, message_id)
);
alter table public.dm_message_hides enable row level security;
revoke all on public.dm_message_hides from public, anon, authenticated;

create or replace function public.dm_message_hidden(p_message uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select exists(select 1 from public.dm_message_hides h
                 where h.user_id = auth.uid() and h.message_id = p_message);
$$;
revoke all on function public.dm_message_hidden(uuid) from public, anon;
grant execute on function public.dm_message_hidden(uuid) to authenticated;

-- A message I deleted for myself is gone from every read of mine: the
-- thread, the chat list preview, unread counts and the live stream.
drop policy if exists dm_messages_not_hidden on public.messages;
create policy dm_messages_not_hidden on public.messages as restrictive for select to authenticated
  using (not public.dm_message_hidden(id));

create or replace function public.hide_chat_message(p_message uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if not exists(select 1 from public.messages m
                 where m.id = p_message and me in (m.sender_id, m.receiver_id)) then
    raise exception 'Message unavailable' using errcode = '42501'; end if;
  -- A hidden row can no longer be marked read by me, so settle that now.
  update public.messages set is_read = true
   where id = p_message and receiver_id = me and not coalesce(is_read, false);
  insert into public.dm_message_hides(user_id, message_id) values (me, p_message)
  on conflict do nothing;
end $$;
revoke all on function public.hide_chat_message(uuid) from public, anon;
grant execute on function public.hide_chat_message(uuid) to authenticated;

-- The pinned bar must not show a message I deleted for myself.
create or replace function public.chat_pinned_message(p_partner uuid)
returns jsonb language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select jsonb_build_object('id', m.id, 'body', m.body, 'sender_id', m.sender_id,
                            'has_photo', m.media_path is not null, 'created_at', m.created_at)
    from public.dm_pinned_messages p join public.messages m on m.id = p.message_id
   where auth.uid() is not null and p_partner <> auth.uid()
     and p.user_low = least(auth.uid(), p_partner) and p.user_high = greatest(auth.uid(), p_partner)
     and not public.dm_message_hidden(m.id)
     and not exists(select 1 from public.dm_chat_state s
                     where s.user_id = auth.uid() and s.partner_id = p_partner
                       and s.hidden_at is not null and m.created_at <= s.hidden_at);
$$;
revoke all on function public.chat_pinned_message(uuid) from public, anon;
grant execute on function public.chat_pinned_message(uuid) to authenticated;

-- ── Archive ──
alter table public.dm_chat_state add column if not exists archived_at timestamptz;

create or replace function public.archive_chat(p_partner uuid, p_archived boolean default true)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_partner is null or p_partner = me then raise exception 'Invalid chat' using errcode = '22023'; end if;
  insert into public.dm_chat_state(user_id, partner_id) values (me, p_partner) on conflict do nothing;
  -- An archived chat is not pinned: it leaves the main list.
  update public.dm_chat_state set
    archived_at = case when coalesce(p_archived, true) then coalesce(archived_at, now()) else null end,
    pinned_at = case when coalesce(p_archived, true) then null else pinned_at end
  where user_id = me and partner_id = p_partner;
end $$;
revoke all on function public.archive_chat(uuid, boolean) from public, anon;
grant execute on function public.archive_chat(uuid, boolean) to authenticated;

-- Same rows as before plus archived_at (the return type changes, so the
-- function is recreated; older builds read only the first three columns).
drop function if exists public.my_chat_state();
create function public.my_chat_state()
returns table(partner_id uuid, pinned_at timestamptz, hidden_at timestamptz, archived_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select s.partner_id, s.pinned_at, s.hidden_at, s.archived_at from public.dm_chat_state s
  where s.user_id = auth.uid()
    and (s.pinned_at is not null or s.hidden_at is not null or s.archived_at is not null);
$$;
revoke all on function public.my_chat_state() from public, anon;
grant execute on function public.my_chat_state() to authenticated;

-- ── Video in chat ──
update storage.buckets
   set file_size_limit = 52428800,
       allowed_mime_types = array['image/jpeg','image/png','image/webp','image/heic','video/mp4','video/quicktime']
 where id = 'chat';

create index if not exists messages_media_path on public.messages(media_path) where media_path is not null;

-- The poster of a chat video is stored next to it as `<file>.thumb.jpg` and
-- is readable exactly when the video is.
create or replace function public.chat_media_readable(p_name text)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and (
    split_part(p_name, '/', 1) = auth.uid()::text
    or exists(select 1 from public.messages m
               where m.media_path in (p_name,
                       case when char_length(p_name) > 10 and right(p_name, 10) = '.thumb.jpg'
                            then left(p_name, char_length(p_name) - 10) end)
                 and auth.uid() in (m.sender_id, m.receiver_id)));
$$;
revoke all on function public.chat_media_readable(text) from public, anon;
grant execute on function public.chat_media_readable(text) to authenticated;

-- Unchanged except the default text of a media message: a video says so.
create or replace function public.send_chat_message(
  p_receiver uuid, p_body text, p_media_path text default null, p_reply uuid default null)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v_state text; v_id uuid; v_body text := btrim(coalesce(p_body, ''));
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  perform 1 from public.profiles where id in (me, p_receiver) order by id for update;
  v_state := public.get_relationship(p_receiver)->>'dm_state';
  if v_state is null or v_state not in ('new', 'accepted') then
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
  if v_state = 'new' then
    insert into public.dm_requests(requester_id, target_id) values (me, p_receiver) on conflict do nothing;
  end if;
  insert into public.messages(sender_id, receiver_id, body, is_read, media_path, reply_to)
  values (me, p_receiver, v_body, false, p_media_path, p_reply) returning id into v_id;
  -- A new message brings a hidden chat back for the receiver, like Instagram.
  update public.dm_chat_state set hidden_at = null where user_id = p_receiver and partner_id = me;
  return v_id;
end $$;
revoke all on function public.send_chat_message(uuid, text, text, uuid) from public, anon;
grant execute on function public.send_chat_message(uuid, text, text, uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
