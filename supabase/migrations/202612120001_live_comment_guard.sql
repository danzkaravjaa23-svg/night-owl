-- Live comments get the same protections as other comments (2026-12-12).
-- Before this, any signed-in account could write into any live, including
-- one whose host blocked them or hid their live from them, with any text.
-- Now a comment is accepted only:
--   * from an active account, as itself, into a live that is still on;
--   * from someone who may watch it (privacy, hidden story/live, blocks);
--   * 1..200 characters, at most 20 a minute;
--   * without blocked words, links or phone numbers (ugc_screen_text, the
--     check used for every other comment). Live comments have no review
--     queue, so such a comment is refused rather than held.
-- Reading follows the same rule. Existing rows are untouched.

revoke insert, update, delete on public.live_comments from anon;
revoke update on public.live_comments from authenticated;

create or replace function public.live_comment_guard()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); host uuid;
begin
  if me is null or new.user_id is distinct from me or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  new.text := btrim(coalesce(new.text, ''));
  if char_length(new.text) not between 1 and 200 then
    raise exception 'Invalid comment' using errcode = '22023';
  end if;
  select l.user_id into host from public.live_streams l
   where l.id = new.stream_id and l.is_live;
  if host is null then
    raise exception 'The live has ended' using errcode = 'P0002';
  end if;
  if host <> me and (not public.can_view_author(host)
                     or public.story_hidden_from_me(host)
                     or public.social_pair_blocked(me, host)) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if (select count(*) from public.live_comments
       where user_id = me and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'Slow down' using errcode = '54000';
  end if;
  if public.ugc_screen_text('comment', jsonb_build_object('body', new.text), null) is not null then
    raise exception 'This comment cannot be posted' using errcode = '22023';
  end if;
  new.created_at := now();
  return new;
end $$;
revoke all on function public.live_comment_guard() from public, anon, authenticated;
drop trigger if exists live_comment_guard on public.live_comments;
create trigger live_comment_guard before insert on public.live_comments
  for each row execute function public.live_comment_guard();

drop policy if exists live_comments_viewers_read on public.live_comments;
create policy live_comments_viewers_read on public.live_comments
  as restrictive for select to anon, authenticated
  using (exists (select 1 from public.live_streams l
                  where l.id = stream_id
                    and (l.user_id = auth.uid()
                         or (public.can_view_author(l.user_id)
                             and not public.story_hidden_from_me(l.user_id)))));
