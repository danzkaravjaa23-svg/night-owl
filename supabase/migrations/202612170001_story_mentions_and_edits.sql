-- Tester requests of 2026-12-16:
--   * someone tagged in a story is told about it and can open that story;
--   * the author can change the words, the place and the tagged people of a
--     story that is already out. (Deleting it: "Own stories deletable".)
-- Additive: older builds keep working as before.
-- Staging first; production with the other staging migrations.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── Which story a notification is about ──
alter table public.notifications
  add column if not exists story_id uuid references public.stories(id) on delete cascade;
create index if not exists notifications_story_idx
  on public.notifications(story_id) where story_id is not null;

-- Whether p_person could open a story of p_author: the read rules of stories,
-- asked for somebody else than the caller.
create or replace function public.story_open_to(p_author uuid, p_person uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select exists(
    select 1 from public.profiles a join public.profiles p on p.id = p_person
     where a.id = p_author and p_person <> p_author
       and not coalesce(a.is_banned, false) and not coalesce(p.is_banned, false)
       and not public.social_pair_blocked(p_author, p_person)
       and not exists(select 1 from public.story_hides h
                       where h.owner_id = p_author and h.viewer_id = p_person)
       and (not coalesce(a.is_private, false)
            or exists(select 1 from public.follows f
                       where f.follower_id = p_person and f.following_id = p_author)));
$$;
revoke all on function public.story_open_to(uuid, uuid) from public, anon, authenticated;

-- Told once per story, when it can be seen: at once, after a moderator let it
-- through, or when the author tags them later. Nobody who could not open the
-- story hears about it, and one story tells at most 20 people.
create or replace function public.create_story_mention_notifications()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare v_name text;
begin
  if coalesce(cardinality(new.mentions), 0) = 0 or new.moderation_status <> 'approved'
     or new.expires_at <= now() then
    return new;
  end if;
  select username into v_name from public.profiles where id = new.user_id;
  insert into public.notifications(user_id, actor_id, actor_name, type, message, story_id)
  select t.id, new.user_id, v_name, 'mention',
         coalesce(v_name, 'Хэн нэгэн') || ' таныг story-доо тэмдэглэлээ', new.id
    from (select m as id, min(n) as n
            from unnest(new.mentions[1:20]) with ordinality as u(m, n)
           where m is not null group by m) t
   where public.story_open_to(new.user_id, t.id)
     and not exists(select 1 from public.notifications x
                     where x.story_id = new.id and x.user_id = t.id and x.type = 'mention')
   order by t.n;
  return new;
end $$;
revoke all on function public.create_story_mention_notifications() from public, anon, authenticated;
drop trigger if exists on_story_mention on public.stories;
create trigger on_story_mention
  after insert or update of mentions, moderation_status on public.stories
  for each row execute function public.create_story_mention_notifications();

-- ── Changing a story that is out ──
-- The picture or video, the music and the 24 hours stay as they are. The
-- words go through the same check as a new story (ugc_content_guard).
-- Gives back the review status: 'approved' or 'pending'.
create or replace function public.edit_story(
  p_story uuid, p_caption text default null, p_venue text default null,
  p_mentions uuid[] default '{}')
returns text language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v_caption text := nullif(btrim(coalesce(p_caption, '')), '');
        v_venue uuid; v_status text;
begin
  if me is null or not public.social_active() then
    raise exception 'Not signed in' using errcode = '42501'; end if;
  if char_length(coalesce(v_caption, '')) > 600 then
    raise exception 'Too long' using errcode = '22023'; end if;
  if coalesce(cardinality(p_mentions), 0) > 20 then
    raise exception 'Too many people' using errcode = '22023'; end if;
  perform 1 from public.stories
    where id = p_story and user_id = me and expires_at > now() for update;
  if not found then
    raise exception 'Story unavailable' using errcode = 'P0002'; end if;
  if p_venue is not null then
    select c.venue_id into v_venue from public.venue_catalog c where c.ref = p_venue;
    if not found then
      raise exception 'Venue unavailable' using errcode = '22023'; end if;
  end if;
  update public.stories s
     set caption = v_caption,
         venue_ref = p_venue,
         venue_id = v_venue,
         mentions = coalesce((
           select array_agg(t.id order by t.n)
             from (select m as id, min(n) as n
                     from unnest(p_mentions) with ordinality as u(m, n)
                    where m <> me group by m) t
             join public.profiles p on p.id = t.id), '{}')
   where s.id = p_story
   returning s.moderation_status into v_status;
  return v_status;
end $$;
revoke all on function public.edit_story(uuid, text, text, uuid[]) from public, anon;
grant execute on function public.edit_story(uuid, text, text, uuid[]) to authenticated;

notify pgrst, 'reload schema';
commit;
