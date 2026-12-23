-- From the audit of 2026-12-23. Safe to run twice.

-- ── What a signed-out visitor reads of a person ──
-- Not when they were last here, nor who runs the app. is_banned stays: the
-- lists of people leave banned ones out by it. Column by column, so a new
-- column is closed to guests until it is granted here.
revoke select on public.profiles from anon;
do $$ begin
  execute (select format('grant select (%s) on public.profiles to anon', string_agg(quote_ident(attname), ', ' order by attnum))
             from pg_attribute where attrelid = 'public.profiles'::regclass and attnum > 0 and not attisdropped
              and attname not in ('last_seen_at', 'is_admin', 'fcm_token'));
end $$;

-- ── Banned people ──
-- account_private.hidden_people() asks for them at every read of comments,
-- reviews and events; without this it reads every profile.
create index if not exists profiles_banned_idx on public.profiles(id) where is_banned;

-- ── Pace of comments ──
-- As for group messages: every comment can now tell up to twelve people.
create index if not exists comments_user_time_idx on public.comments(user_id, created_at desc);
create or replace function public.guard_comment_pace() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is not null and (select count(*) from public.comments
       where user_id = new.user_id and created_at > now() - interval '1 minute') >= 30 then
    raise exception 'Slow down' using errcode = '54000'; end if;
  return new;
end $$;
revoke all on function public.guard_comment_pace() from public, anon, authenticated;
drop trigger if exists guard_comment_pace on public.comments;
create trigger guard_comment_pace before insert on public.comments
  for each row execute function public.guard_comment_pace();

-- ── "Яг Одоо" photos are gone after their day ──
-- Until now only the next person who sent one cleaned up.
create extension if not exists pg_cron;
select cron.schedule('night-owl-instants-expire', '7 * * * *', 'delete from public.instants where expires_at < now()');

-- ── A person blocked during a live leaves it ──
-- The room of my own live, once I have blocked p_user; the livekit-token
-- function then takes them out of it. Not livekit_grant('live_host'): a
-- block can bring the host under the 100 followers that one asks for.
create or replace function public.live_room_to_clear(p_id uuid, p_user uuid) returns text
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select l.room_name from public.live_streams l
   where l.id = p_id and l.user_id = auth.uid() and l.is_live and public.social_pair_blocked(auth.uid(), p_user);
$$;
revoke all on function public.live_room_to_clear(uuid, uuid) from public, anon;
grant execute on function public.live_room_to_clear(uuid, uuid) to authenticated;
