-- Chat upgrades: photos, replies, hide (delete for me) and pin a chat, and
-- the list of people who saw your story. Same rules as the existing
-- send_direct_message: relationship state, length limits, rate limit.

-- Photos live in a private bucket; only the two people in that chat can read.
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('chat', 'chat', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic'])
on conflict (id) do nothing;

alter table public.messages add column if not exists media_path text;
alter table public.messages add column if not exists reply_to uuid references public.messages(id) on delete set null;

create or replace function public.chat_media_readable(p_name text)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and (
    split_part(p_name, '/', 1) = auth.uid()::text
    or exists(select 1 from public.messages m where m.media_path = p_name
              and auth.uid() in (m.sender_id, m.receiver_id)));
$$;
revoke all on function public.chat_media_readable(text) from public, anon;
grant execute on function public.chat_media_readable(text) to authenticated;

drop policy if exists chat_media_insert on storage.objects;
create policy chat_media_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'chat' and split_part(name, '/', 1) = auth.uid()::text
              and strpos(name, '..') = 0 and public.social_active());
drop policy if exists chat_media_read on storage.objects;
create policy chat_media_read on storage.objects for select to authenticated
  using (bucket_id = 'chat' and public.chat_media_readable(name));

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
    if v_body = '' then v_body := '📷 Зураг'; end if;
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

-- Per-user chat list state: pinned on top, or hidden ("Delete chat" for me).
create table if not exists public.dm_chat_state (
  user_id uuid not null references public.profiles(id) on delete cascade,
  partner_id uuid not null references public.profiles(id) on delete cascade,
  pinned_at timestamptz,
  hidden_at timestamptz,
  primary key (user_id, partner_id)
);
alter table public.dm_chat_state enable row level security;
revoke all on public.dm_chat_state from public, anon, authenticated;

create or replace function public.set_chat_state(p_partner uuid, p_pinned boolean default null, p_hide boolean default false)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_partner is null or p_partner = me then raise exception 'Invalid chat' using errcode = '22023'; end if;
  if p_pinned and (select count(*) from public.dm_chat_state where user_id = me and pinned_at is not null and partner_id <> p_partner) >= 3 then
    raise exception 'Pin limit' using errcode = '54000'; end if;
  insert into public.dm_chat_state(user_id, partner_id) values (me, p_partner) on conflict do nothing;
  update public.dm_chat_state set
    pinned_at = case when coalesce(p_hide, false) then null
                     when p_pinned is null then pinned_at
                     when p_pinned then coalesce(pinned_at, now()) else null end,
    hidden_at = case when coalesce(p_hide, false) then now() else hidden_at end
  where user_id = me and partner_id = p_partner;
end $$;
revoke all on function public.set_chat_state(uuid, boolean, boolean) from public, anon;
grant execute on function public.set_chat_state(uuid, boolean, boolean) to authenticated;

create or replace function public.my_chat_state()
returns table(partner_id uuid, pinned_at timestamptz, hidden_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select s.partner_id, s.pinned_at, s.hidden_at from public.dm_chat_state s
  where s.user_id = auth.uid() and (s.pinned_at is not null or s.hidden_at is not null);
$$;
revoke all on function public.my_chat_state() from public, anon;
grant execute on function public.my_chat_state() to authenticated;

-- Who saw my story (owner only), newest first.
create or replace function public.story_viewers(p_story uuid)
returns table(viewer_id uuid, username text, avatar_url text, viewed_at timestamptz)
language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not exists(select 1 from public.stories where id = p_story and user_id = auth.uid()) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  return query
    select v.viewer_id, p.username, p.avatar_url, max(v.viewed_at)
    from public.story_views v join public.profiles p on p.id = v.viewer_id
    where v.story_id = p_story and v.viewer_id <> auth.uid() and not coalesce(p.is_banned, false)
    group by v.viewer_id, p.username, p.avatar_url
    order by max(v.viewed_at) desc
    limit 500;
end $$;
revoke all on function public.story_viewers(uuid) from public, anon;
grant execute on function public.story_viewers(uuid) to authenticated;
