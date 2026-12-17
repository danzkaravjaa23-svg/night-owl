-- What the audit of 2026-12-18 found, closed on the server.
--   * counts and ratings (followers, likes, views, stars) could be written by
--     the phone itself; now only the server's own triggers change them;
--   * a story could be made to stay for a year, a comment or group message to
--     carry a date in the future;
--   * two people whose e-mails begin alike: the second could not sign up;
--   * usernames: "ANA" could stand beside "ana"; the rule of the app (3-20
--     letters, digits, dots, underscores) is now the server's too;
--   * liking or following again and again sent a notification every time;
--   * who a private account follows was readable by everybody;
--   * a private person was never told that somebody asks to follow them;
--   * guests (anon) had write grants that only row security held back.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '120s';

-- ── Counts belong to the server ──
-- SECURITY INVOKER on purpose: inside the counting triggers (security
-- definer) current_user is their owner, for a phone it is "authenticated".
create or replace function public.guard_counters() returns trigger
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
declare v_keep jsonb := '{}'; v_column text;
begin
  if current_user not in ('anon', 'authenticated') then return new; end if;
  foreach v_column in array tg_argv loop
    v_keep := v_keep || jsonb_build_object(v_column,
      case when tg_op = 'UPDATE' then to_jsonb(old) -> v_column else to_jsonb(0) end);
  end loop;
  return jsonb_populate_record(new, v_keep);
end $$;

drop trigger if exists guard_counters on public.profiles;
create trigger guard_counters before insert or update on public.profiles
  for each row execute function public.guard_counters('followers_count', 'following_count', 'posts_count');
drop trigger if exists guard_counters on public.posts;
create trigger guard_counters before insert or update on public.posts
  for each row execute function public.guard_counters('likes_count', 'comments_count');
drop trigger if exists guard_counters on public.comments;
create trigger guard_counters before insert or update on public.comments
  for each row execute function public.guard_counters('likes_count');
drop trigger if exists guard_counters on public.venues;
create trigger guard_counters before insert or update on public.venues
  for each row execute function public.guard_counters('rating', 'review_count', 'checkin_count');
drop trigger if exists guard_counters on public.stories;
create trigger guard_counters before insert or update on public.stories
  for each row execute function public.guard_counters('view_count');
drop trigger if exists guard_counters on public.events;
create trigger guard_counters before insert or update on public.events
  for each row execute function public.guard_counters('attendee_count');
drop trigger if exists guard_counters on public.live_streams;
create trigger guard_counters before insert or update on public.live_streams
  for each row execute function public.guard_counters('viewer_count');

-- Nobody counted who is going to an event: the number was always 0.
create or replace function public.update_attendee_count() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_event uuid := case when tg_op = 'DELETE' then old.event_id else new.event_id end;
begin
  update public.events e set attendee_count = c.going
    from (select count(*)::integer as going from public.event_rsvps
           where event_id = v_event and status = 'going') c
   where e.id = v_event and e.attendee_count is distinct from c.going;
  return null;
end $$;
revoke all on function public.update_attendee_count() from public, anon, authenticated;
drop trigger if exists on_event_rsvp_change on public.event_rsvps;
create trigger on_event_rsvp_change after insert or update or delete on public.event_rsvps
  for each row execute function public.update_attendee_count();
update public.events e set attendee_count = c.going
  from (select ev.id, count(r.user_id) filter (where r.status = 'going')::integer as going
          from public.events ev left join public.event_rsvps r on r.event_id = ev.id group by ev.id) c
 where c.id = e.id and e.attendee_count is distinct from c.going;

-- ── The clock belongs to the server too ──
create or replace function public.guard_clock() returns trigger
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
begin
  if current_user not in ('anon', 'authenticated') then return new; end if;
  new.created_at := case when tg_op = 'UPDATE' then old.created_at else now() end;
  if tg_table_name = 'stories' then
    new := jsonb_populate_record(new, jsonb_build_object('expires_at',
      case when tg_op = 'UPDATE' then to_jsonb(old) -> 'expires_at'
           else to_jsonb(now() + interval '24 hours') end));
  end if;
  return new;
end $$;
drop trigger if exists guard_clock on public.stories;
create trigger guard_clock before insert or update on public.stories
  for each row execute function public.guard_clock();
drop trigger if exists guard_clock on public.comments;
create trigger guard_clock before insert or update on public.comments
  for each row execute function public.guard_clock();
drop trigger if exists guard_clock on public.group_messages;
create trigger guard_clock before insert or update on public.group_messages
  for each row execute function public.guard_clock();

-- Group messages had no length and no pace; direct messages have both.
create index if not exists group_messages_sender_idx on public.group_messages(sender_id, created_at desc);
create or replace function public.guard_group_message() returns trigger
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
begin
  if current_user not in ('anon', 'authenticated') then return new; end if;
  if char_length(btrim(coalesce(new.body, ''))) = 0 or char_length(new.body) > 4000 then
    raise exception 'Invalid message' using errcode = '22023'; end if;
  if (select count(*) from public.group_messages
       where sender_id = new.sender_id and created_at > now() - interval '1 minute') >= 30 then
    raise exception 'Slow down' using errcode = '54000'; end if;
  return new;
end $$;
drop trigger if exists guard_group_message on public.group_messages;
create trigger guard_group_message before insert on public.group_messages
  for each row execute function public.guard_group_message();

-- ── Usernames ──
-- Always stored in small letters, so the unique index on username also keeps
-- "ANA" and "ana" apart. An old name that breaks the rule may stay.
create or replace function public.guard_username() returns trigger
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
begin
  if new.username is null then return new; end if;
  if tg_op = 'UPDATE' then
    if new.username is not distinct from old.username then return new; end if;
  end if;
  new.username := lower(btrim(new.username));
  if new.username !~ '^[a-z0-9_.]{3,20}$' then
    raise exception 'Invalid username' using errcode = '22023'; end if;
  return new;
end $$;
-- "a_": before the content guard, which keeps a copy of a held name.
drop trigger if exists a_guard_username on public.profiles;
create trigger a_guard_username before insert or update on public.profiles
  for each row execute function public.guard_username();

-- A new account starts with the first part of its e-mail. When that name is
-- taken or is no name, it gets ten letters the app knows as "not chosen yet"
-- (UserProfile.isPlaceholderUsername): the set-up page then asks for one.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  v_name text := left(regexp_replace(lower(coalesce(nullif(btrim(new.raw_user_meta_data ->> 'username'), ''),
    split_part(coalesce(new.email, ''), '@', 1))), '[^a-z0-9_.]', '', 'g'), 20);
begin
  for v_try in 0..5 loop
    if v_try > 0 or char_length(v_name) < 3 then
      v_name := 'owl' || floor(random() * 10)::integer || chr(97 + floor(random() * 26)::integer)
        || substr(md5(gen_random_uuid()::text), 1, 5);
    end if;
    begin
      insert into public.profiles(id, username, created_at) values (new.id, v_name, now())
        on conflict (id) do nothing;
      return new;
    exception when unique_violation then null; -- taken: another one
    end;
  end loop;
  raise exception 'No free username' using errcode = '23505';
end $$;

-- ── One notice a day for the same thing ──
create or replace function public.create_like_notification() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_owner uuid; v_name text;
begin
  select user_id into v_owner from public.posts where id = new.post_id;
  if v_owner is null or v_owner = new.user_id then return new; end if;
  if exists (select 1 from public.notifications where user_id = v_owner and actor_id = new.user_id
      and type = 'like' and post_id = new.post_id and message like '% таны постыг лайкласан'
      and created_at > now() - interval '24 hours') then return new; end if;
  select username into v_name from public.profiles where id = new.user_id;
  insert into public.notifications (user_id, actor_id, actor_name, type, message, post_id)
  values (v_owner, new.user_id, v_name, 'like',
          coalesce(v_name, 'Хэн нэгэн') || ' таны постыг лайкласан', new.post_id);
  return new;
end $$;

create or replace function public.create_comment_like_notification() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_owner uuid; v_post uuid; v_name text;
begin
  select user_id, post_id into v_owner, v_post from public.comments where id = new.comment_id;
  if v_owner is null or v_owner = new.user_id then return new; end if;
  if exists (select 1 from public.notifications where user_id = v_owner and actor_id = new.user_id
      and type = 'like' and post_id = v_post and message like '% таны сэтгэгдлийг лайкласан'
      and created_at > now() - interval '24 hours') then return new; end if;
  select username into v_name from public.profiles where id = new.user_id;
  insert into public.notifications (user_id, actor_id, actor_name, type, message, post_id)
  values (v_owner, new.user_id, v_name, 'like',
          coalesce(v_name, 'Хэн нэгэн') || ' таны сэтгэгдлийг лайкласан', v_post);
  return new;
end $$;

create or replace function public.create_follow_notification() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_name text;
begin
  if exists (select 1 from public.notifications where user_id = new.following_id
      and actor_id = new.follower_id and type = 'follow'
      and created_at > now() - interval '24 hours') then return new; end if;
  select username into v_name from public.profiles where id = new.follower_id;
  insert into public.notifications (user_id, actor_id, actor_name, type, message)
  values (new.following_id, new.follower_id, v_name, 'follow',
          coalesce(v_name, 'Хэн нэгэн') || ' таныг дагаж эхэллээ');
  return new;
end $$;

-- A private person answers requests in the privacy page and has to know.
create or replace function public.create_follow_request_notification() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_name text;
begin
  if exists (select 1 from public.notifications where user_id = new.target_id
      and actor_id = new.requester_id and type = 'follow_request'
      and created_at > now() - interval '24 hours') then return new; end if;
  select username into v_name from public.profiles where id = new.requester_id;
  insert into public.notifications (user_id, actor_id, actor_name, type, message)
  values (new.target_id, new.requester_id, v_name, 'follow_request',
          coalesce(v_name, 'Хэн нэгэн') || ' таныг дагах хүсэлт илгээлээ');
  return new;
end $$;
revoke all on function public.create_follow_request_notification() from public, anon, authenticated;
drop trigger if exists on_follow_request_notify on public.follow_requests;
create trigger on_follow_request_notify after insert on public.follow_requests
  for each row execute function public.create_follow_request_notification();
-- Its push opens the notices, where the row leads to the answer; the
-- person's profile has no button for it.
do $$
declare v_old text := 'kind_type in (''follow'', ''follow_request'')'; v_def text;
begin
  if to_regprocedure('public.push_claim(text,uuid)') is null then return; end if;
  v_def := pg_get_functiondef('public.push_claim(text,uuid)'::regprocedure);
  if position(v_old in v_def) > 0 then execute replace(v_def, v_old, 'kind_type = ''follow'''); end if;
end $$;

-- ── Chats ──
-- The same answer as before without counting every chat's messages again for
-- each chat. Messages from before a chat was deleted no longer count as
-- unread: the badge used to stay although the chat was gone.
create index if not exists messages_receiver_idx on public.messages(receiver_id, created_at desc);
create or replace function public.dm_conversations()
returns table(partner_id uuid, partner_username text, partner_avatar_url text, partner_last_seen_at timestamptz,
  last_body text, last_at timestamptz, last_sender_id uuid, unread_count bigint)
language sql stable set search_path = public, pg_temp as $$
  with me as materialized (select auth.uid() as id),
  relevant as materialized (
    select case when m.sender_id = me.id then m.receiver_id else m.sender_id end as other,
           m.id, m.body, m.created_at, m.sender_id, (m.receiver_id = me.id and not m.is_read) as fresh
      from messages m, me where m.sender_id = me.id or m.receiver_id = me.id
  ), latest as (
    select distinct on (other) * from relevant order by other, created_at desc, id desc
  ), unread as (
    select r.other, count(*) as n from relevant r left join my_chat_state() s on s.partner_id = r.other
     where r.fresh and (s.hidden_at is null or r.created_at > s.hidden_at) group by r.other
  )
  select l.other, p.username, p.avatar_url, p.last_seen_at, l.body, l.created_at, l.sender_id, coalesce(u.n, 0)
    from latest l join profiles p on p.id = l.other left join unread u on u.other = l.other
   where not coalesce(p.is_banned, false) order by l.created_at desc;
$$;

create or replace function public.unread_dm_count() returns integer
language sql stable set search_path = pg_catalog, public, pg_temp as $$
  select count(*)::integer
    from public.messages m
    join public.profiles p on p.id = m.sender_id
    left join public.my_chat_state() s on s.partner_id = m.sender_id
   where m.receiver_id = (select auth.uid()) and m.is_read = false
     and not coalesce(p.is_banned, false)
     and (s.hidden_at is null or m.created_at > s.hidden_at);
$$;

-- ── Who follows whom, and who is live ──
drop policy if exists follows_of_visible_people on public.follows;
create policy follows_of_visible_people on public.follows as restrictive for select using (
  follower_id = auth.uid() or following_id = auth.uid()
  or (public.can_view_author(follower_id) and public.can_view_author(following_id)) or public.is_admin());
drop policy if exists live_of_visible_people on public.live_streams;
create policy live_of_visible_people on public.live_streams as restrictive for select using (
  user_id = auth.uid() or (public.can_view_author(user_id) and not public.story_hidden_from_me(user_id))
  or public.is_admin());

-- ── Guests only read ──
revoke insert, update, delete, truncate, references, trigger on all tables in schema public from anon;
alter default privileges in schema public revoke insert, update, delete, truncate, references, trigger on tables from anon;

-- ── Old functions: a fixed search path, and nobody calls the unused ones ──
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.prosecdef
       and p.proname in ('bump_comment_likes', 'update_posts_count', 'update_likes_count', 'update_comments_count',
         'update_follow_counts', 'update_checkin_count', 'update_venue_rating', 'is_banned',
         'increment_viewer', 'decrement_viewer') loop
    execute format('alter function %s set search_path = public, pg_temp', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p
     where p.pronamespace = 'public'::regnamespace
       and p.proname in ('increment_viewer', 'decrement_viewer', 'rls_auto_enable') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;

-- ── Indexes for keys that had none: deleting a person, a post or a message
-- looked through these whole tables ──
create index if not exists comment_likes_user_idx on public.comment_likes(user_id);
create index if not exists dm_requests_target_idx on public.dm_requests(target_id);
create index if not exists event_rsvps_user_idx on public.event_rsvps(user_id);
create index if not exists events_organizer_idx on public.events(organizer_id);
create index if not exists follow_requests_target_idx on public.follow_requests(target_id);
create index if not exists group_members_user_idx on public.group_members(user_id);
create index if not exists live_comments_user_idx on public.live_comments(user_id);
create index if not exists messages_reply_idx on public.messages(reply_to) where reply_to is not null;
create index if not exists notifications_post_idx on public.notifications(post_id) where post_id is not null;
create index if not exists notifications_actor_idx on public.notifications(actor_id, user_id, created_at desc);
create index if not exists place_collections_user_idx on public.place_collections(user_id);
create index if not exists saved_posts_post_idx on public.saved_posts(post_id);
create index if not exists story_likes_user_idx on public.story_likes(user_id);
create index if not exists venue_reviews_user_idx on public.venue_reviews(user_id);
create index if not exists message_reactions_user_idx on public.message_reactions(user_id);
create index if not exists instant_views_viewer_idx on public.instant_views(viewer_id);
create index if not exists dm_chat_state_partner_idx on public.dm_chat_state(partner_id);
create index if not exists dm_pinned_messages_message_idx on public.dm_pinned_messages(message_id);
create index if not exists dm_pinned_messages_high_idx on public.dm_pinned_messages(user_high);
create index if not exists dm_message_hides_message_idx on public.dm_message_hides(message_id);
create index if not exists story_hides_viewer_idx on public.story_hides(viewer_id);
create index if not exists user_mutes_muted_idx on public.user_mutes(muted_id);
create index if not exists saved_collection_posts_user_idx on public.saved_collection_posts(user_id);
commit;
