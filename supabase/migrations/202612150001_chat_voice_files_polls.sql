-- Voice messages and files in chats, photos/voice/files in group chats, and
-- polls in group chats (tester requests of 2026-12-14).
--
-- A voice message or a file travels like a chat photo: an object in the
-- private `chat` bucket under its sender's folder, named by media_path. The
-- message text says what it is ("🎤 Дуут мессеж · 0:12", "📎 гэрээ.pdf"), so
-- older builds and notifications show something readable.
-- Staging first; production with the other staging migrations.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

update storage.buckets
   set allowed_mime_types = array[
         'image/jpeg', 'image/png', 'image/webp', 'image/heic',
         'video/mp4', 'video/quicktime',
         'audio/mp4',
         'application/pdf', 'application/zip', 'text/plain', 'text/csv',
         'application/msword', 'application/vnd.ms-excel', 'application/vnd.ms-powerpoint',
         'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
         'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
         'application/vnd.openxmlformats-officedocument.presentationml.presentation']
 where id = 'chat';

-- ── Polls: read and written only through the functions below ──
create table if not exists public.group_polls (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.group_chats(id) on delete cascade,
  creator_id uuid not null references public.profiles(id) on delete cascade,
  question text not null,
  options text[] not null,
  multiple boolean not null default false,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  constraint group_polls_question check (char_length(question) between 1 and 200),
  constraint group_polls_options check (cardinality(options) between 2 and 10)
);
create index if not exists group_polls_group_idx on public.group_polls(group_id, created_at desc);
create index if not exists group_polls_creator_idx on public.group_polls(creator_id);
create table if not exists public.group_poll_votes (
  poll_id uuid not null references public.group_polls(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  option smallint not null check (option between 0 and 9),
  created_at timestamptz not null default now(),
  primary key (poll_id, user_id, option)
);
create index if not exists group_poll_votes_user_idx on public.group_poll_votes(user_id);
alter table public.group_polls enable row level security;
alter table public.group_poll_votes enable row level security;
revoke all on public.group_polls, public.group_poll_votes from public, anon, authenticated;

-- ── Group messages can carry a file or a poll ──
alter table public.group_messages add column if not exists media_path text;
alter table public.group_messages add column if not exists poll_id uuid references public.group_polls(id) on delete cascade;
-- Grows with every vote: the message row changes, so open chats hear of it.
alter table public.group_messages add column if not exists poll_version integer not null default 0;
-- Members write this table directly, and being named here makes a file
-- readable for the group: only the sender's own files may be.
alter table public.group_messages drop constraint if exists group_messages_own_media;
alter table public.group_messages add constraint group_messages_own_media check (
  media_path is null or (split_part(media_path, '/', 1) = sender_id::text
                         and strpos(media_path, '..') = 0 and char_length(media_path) <= 300));
create index if not exists group_messages_media_path on public.group_messages(media_path) where media_path is not null;
create unique index if not exists group_messages_poll on public.group_messages(poll_id) where poll_id is not null;

-- A poll's message is written by create_group_poll only.
drop policy if exists group_messages_no_direct_poll on public.group_messages;
create policy group_messages_no_direct_poll on public.group_messages as restrictive
  for insert to authenticated with check (poll_id is null and poll_version = 0);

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
               where g.media_path in (select path from wanted)));
$$;
revoke all on function public.chat_media_readable(text) from public, anon;
grant execute on function public.chat_media_readable(text) to authenticated;

-- ── Poll functions ──
create or replace function public.group_poll_json(p_poll uuid, p_me uuid)
returns jsonb language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select jsonb_build_object(
    'id', p.id, 'question', p.question, 'options', to_jsonb(p.options), 'multiple', p.multiple,
    'closed', p.closed_at is not null, 'mine_to_close', p.creator_id = p_me,
    'counts', (select jsonb_agg((select count(*) from public.group_poll_votes v
                                  where v.poll_id = p.id and v.option = i.n) order by i.n)
                 from generate_series(0, cardinality(p.options) - 1) as i(n)),
    'mine', coalesce((select jsonb_agg(v.option order by v.option) from public.group_poll_votes v
                       where v.poll_id = p.id and v.user_id = p_me), '[]'::jsonb),
    'voters', (select count(distinct v.user_id) from public.group_poll_votes v where v.poll_id = p.id))
  from public.group_polls p where p.id = p_poll;
$$;
revoke all on function public.group_poll_json(uuid, uuid) from public, anon, authenticated;

-- The polls named in p_polls that belong to a group I am in.
create or replace function public.group_polls_state(p_polls uuid[])
returns setof jsonb language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select public.group_poll_json(p.id, auth.uid())
    from public.group_polls p
   where p.id = any(p_polls[1:50]) and public.social_group_member(p.group_id);
$$;
revoke all on function public.group_polls_state(uuid[]) from public, anon;
grant execute on function public.group_polls_state(uuid[]) to authenticated;

create or replace function public.create_group_poll(
  p_group uuid, p_question text, p_options text[], p_multiple boolean default false)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid();
  v_question text := btrim(coalesce(p_question, ''));
  v_options text[];
  v_poll uuid;
begin
  if me is null or not public.social_group_member(p_group) then
    raise exception 'Group unavailable' using errcode = '42501'; end if;
  select array_agg(btrim(o) order by n) into v_options
    from unnest(p_options) with ordinality as given(o, n) where btrim(coalesce(o, '')) <> '';
  if char_length(v_question) not between 1 and 200
     or coalesce(cardinality(v_options), 0) not between 2 and 10
     or exists(select 1 from unnest(v_options) o where char_length(o) > 80)
     or (select count(distinct lower(o)) from unnest(v_options) o) <> cardinality(v_options) then
    raise exception 'Invalid poll' using errcode = '22023'; end if;
  perform 1 from public.profiles where id = me for update;
  if (select count(*) from public.group_polls where creator_id = me and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'Slow down' using errcode = '54000'; end if;
  insert into public.group_polls(group_id, creator_id, question, options, multiple)
  values (p_group, me, v_question, v_options, coalesce(p_multiple, false)) returning id into v_poll;
  -- Builds without polls show the question and the choices as text.
  insert into public.group_messages(group_id, sender_id, body, poll_id)
  values (p_group, me, '📊 ' || v_question || E'\n• ' || array_to_string(v_options, E'\n• '), v_poll);
  return v_poll;
end $$;
revoke all on function public.create_group_poll(uuid, text, text[], boolean) from public, anon;
grant execute on function public.create_group_poll(uuid, text, text[], boolean) to authenticated;

-- My choices replace the earlier ones; none takes my vote back.
create or replace function public.vote_group_poll(p_poll uuid, p_options integer[])
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid();
  poll public.group_polls;
  chosen integer[];
begin
  select * into poll from public.group_polls where id = p_poll for update;
  if me is null or not found or not public.social_group_member(poll.group_id) then
    raise exception 'Poll unavailable' using errcode = '42501'; end if;
  if poll.closed_at is not null then raise exception 'Poll closed' using errcode = '22023'; end if;
  select coalesce(array_agg(distinct o), '{}') into chosen from unnest(coalesce(p_options, '{}')) o;
  if (cardinality(chosen) > 1 and not poll.multiple)
     or exists(select 1 from unnest(chosen) o where o is null or o not between 0 and cardinality(poll.options) - 1) then
    raise exception 'Invalid choice' using errcode = '22023'; end if;
  delete from public.group_poll_votes where poll_id = p_poll and user_id = me;
  insert into public.group_poll_votes(poll_id, user_id, option) select p_poll, me, o from unnest(chosen) o;
  update public.group_messages set poll_version = poll_version + 1 where poll_id = p_poll;
  return public.group_poll_json(p_poll, me);
end $$;
revoke all on function public.vote_group_poll(uuid, integer[]) from public, anon;
grant execute on function public.vote_group_poll(uuid, integer[]) to authenticated;

create or replace function public.close_group_poll(p_poll uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  update public.group_polls set closed_at = coalesce(closed_at, now())
   where id = p_poll and creator_id = me and public.social_group_member(group_id);
  if not found then raise exception 'Poll unavailable' using errcode = '42501'; end if;
  update public.group_messages set poll_version = poll_version + 1 where poll_id = p_poll;
  return public.group_poll_json(p_poll, me);
end $$;
revoke all on function public.close_group_poll(uuid) from public, anon;
grant execute on function public.close_group_poll(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
