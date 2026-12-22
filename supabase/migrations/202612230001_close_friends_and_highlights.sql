-- Tester requests of 2026-12-21:
--   * a story for close friends only: a list the author keeps, nobody is told
--     they are (or are not) on it;
--   * highlights: past stories the author keeps on the profile under a name,
--     and the author's own past stories to choose them from.
-- Additive: no data is changed. Older builds show a close-friends story to
-- the people who may see it, without its green mark, and no highlights.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── Close friends ──
create table if not exists public.close_friends (
  owner_id uuid not null references public.profiles(id) on delete cascade,
  friend_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (owner_id, friend_id),
  constraint close_friends_not_self check (owner_id <> friend_id)
);
create index if not exists close_friends_friend_idx on public.close_friends(friend_id);
alter table public.close_friends enable row level security;
revoke all on public.close_friends from public, anon, authenticated;
grant select on public.close_friends to authenticated;
drop policy if exists close_friends_own_read on public.close_friends;
create policy close_friends_own_read on public.close_friends for select to authenticated
  using (owner_id = auth.uid());

create or replace function public.set_close_friend(p_friend uuid, p_on boolean)
returns void language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if not coalesce(p_on, false) then
    delete from public.close_friends where owner_id = me and friend_id = p_friend;
    return;
  end if;
  if p_friend is null or p_friend = me or not exists(select 1 from public.profiles where id = p_friend)
     or public.social_pair_blocked(me, p_friend) then
    raise exception 'Invalid account' using errcode = '22023';
  end if;
  if (select count(*) from public.close_friends where owner_id = me) >= 2000 then
    raise exception 'Too many close friends' using errcode = '54000';
  end if;
  insert into public.close_friends(owner_id, friend_id) values (me, p_friend)
  on conflict do nothing;
end $$;
revoke all on function public.set_close_friend(uuid, boolean) from public, anon;
grant execute on function public.set_close_friend(uuid, boolean) to authenticated;

alter table public.stories
  add column if not exists close_friends boolean not null default false;

-- Whether p_owner has the caller on their list.
create or replace function public.close_friend_of(p_owner uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and exists(
    select 1 from public.close_friends c where c.owner_id = p_owner and c.friend_id = auth.uid());
$$;
revoke all on function public.close_friend_of(uuid) from public;
grant execute on function public.close_friend_of(uuid) to anon, authenticated;

drop policy if exists stories_close_friends_read on public.stories;
create policy stories_close_friends_read on public.stories
  as restrictive for select to anon, authenticated
  using (not close_friends or user_id = auth.uid() or public.close_friend_of(user_id));

-- ── Highlights ──
create table if not exists public.story_highlights (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null constraint story_highlights_title check (char_length(btrim(title)) between 1 and 30),
  created_at timestamptz not null default now()
);
create index if not exists story_highlights_user_idx on public.story_highlights(user_id, created_at desc);
create table if not exists public.story_highlight_items (
  highlight_id uuid not null references public.story_highlights(id) on delete cascade,
  story_id uuid not null references public.stories(id) on delete cascade,
  primary key (highlight_id, story_id)
);
create index if not exists story_highlight_items_story_idx on public.story_highlight_items(story_id);
alter table public.story_highlights enable row level security;
alter table public.story_highlight_items enable row level security;
revoke all on public.story_highlights, public.story_highlight_items from public, anon, authenticated;
grant select on public.story_highlights, public.story_highlight_items to authenticated;

-- Read by whoever may see the author's stories.
drop policy if exists story_highlights_read on public.story_highlights;
create policy story_highlights_read on public.story_highlights for select to authenticated
  using (user_id = auth.uid()
         or (public.can_view_author(user_id) and not public.story_hidden_from_me(user_id)));
drop policy if exists story_highlight_items_read on public.story_highlight_items;
create policy story_highlight_items_read on public.story_highlight_items for select to authenticated
  using (exists(select 1 from public.story_highlights h where h.id = highlight_id));

-- Whether a story is kept in a highlight: then it is read after its 24 hours.
create or replace function public.story_highlighted(p_story uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select exists(select 1 from public.story_highlight_items i where i.story_id = p_story);
$$;
revoke all on function public.story_highlighted(uuid) from public;
grant execute on function public.story_highlighted(uuid) to anon, authenticated;

-- My highlight p_highlight (null: a new one) becomes p_title with exactly
-- p_stories, all of them mine. Gives back its id.
create or replace function public.save_highlight(p_highlight uuid, p_title text, p_stories uuid[])
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v uuid := p_highlight; v_title text := btrim(coalesce(p_title, ''));
        v_ids uuid[] := array(select distinct s from unnest(coalesce(p_stories, '{}')) s where s is not null);
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  if char_length(v_title) not between 1 and 30 or cardinality(v_ids) not between 1 and 100 then
    raise exception 'Invalid highlight' using errcode = '22023'; end if;
  -- Shown on the profile at once, so checked like other public words.
  if public.ugc_screen_text('collection', jsonb_build_object('title', v_title)) is not null then
    raise exception 'Title not allowed' using errcode = '23514'; end if;
  if (select count(*) from public.stories where id = any(v_ids) and user_id = me) <> cardinality(v_ids) then
    raise exception 'Story unavailable' using errcode = '42501'; end if;
  perform 1 from public.profiles where id = me for update;
  if v is null then
    if (select count(*) from public.story_highlights where user_id = me) >= 50 then
      raise exception 'Too many highlights' using errcode = '54000'; end if;
    insert into public.story_highlights(user_id, title) values (me, v_title) returning id into v;
  else
    update public.story_highlights set title = v_title where id = v and user_id = me;
    if not found then
      raise exception 'Highlight unavailable' using errcode = 'P0002'; end if;
    delete from public.story_highlight_items where highlight_id = v and story_id <> all(v_ids);
  end if;
  insert into public.story_highlight_items(highlight_id, story_id)
  select v, s from unnest(v_ids) s on conflict do nothing;
  return v;
end $$;
revoke all on function public.save_highlight(uuid, text, uuid[]) from public, anon;
grant execute on function public.save_highlight(uuid, text, uuid[]) to authenticated;

-- Takes the highlight away; its stories stay in the author's past stories.
create or replace function public.delete_highlight(p_highlight uuid)
returns void language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  delete from public.story_highlights where id = p_highlight and user_id = auth.uid();
end $$;
revoke all on function public.delete_highlight(uuid) from public, anon;
grant execute on function public.delete_highlight(uuid) to authenticated;

-- ── Who reads a story ──
-- After its 24 hours: the author (to choose from) and, once it is kept in a
-- highlight, everyone who could see it. The other restrictive rules (blocked,
-- private, hidden, reported, not approved) hold for these too.
drop policy if exists stories_own_read on public.stories;
create policy stories_own_read on public.stories for select to authenticated
  using (user_id = auth.uid());
drop policy if exists stories_highlighted_read on public.stories;
create policy stories_highlighted_read on public.stories for select to authenticated
  using (public.story_highlighted(id));
drop policy if exists social_stories_read on public.stories;
create policy social_stories_read on public.stories as restrictive for select to anon, authenticated
  using (public.can_view_author(user_id)
         and (user_id = auth.uid() or expires_at > now() or public.story_highlighted(id)));

-- The same rule for the functions that read stories past the policies.
create or replace function public.story_open_to_me(s public.stories)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select s.moderation_status = 'approved' and public.can_view_author(s.user_id)
     and (s.expires_at > now() or public.story_highlighted(s.id))
     and (s.user_id is not distinct from auth.uid()
          or (not public.story_hidden_from_me(s.user_id)
              and (not s.close_friends or public.close_friend_of(s.user_id))));
$$;
revoke all on function public.story_open_to_me(public.stories) from public, anon, authenticated;

-- Two functions change one condition each; everything else in them stays as
-- this server has it, so they are changed in place and the change is counted.
do $patch$
declare def text; was text; now_is text;
begin
  -- A story's picture, video or music file.
  def := pg_get_functiondef('public.social_media_readable(text,text)'::regprocedure);
  if strpos(def, 'story_open_to_me') = 0 then
    was := '(s.moderation_status=''approved'' and s.expires_at>now() and public.can_view_author(s.user_id))';
    now_is := replace(def, was, 'public.story_open_to_me(s)');
    if (length(def) - length(replace(def, was, ''))) / length(was) <> 2 then
      raise exception 'social_media_readable is not as expected';
    end if;
    execute now_is;
  end if;
  -- A reply to a story.
  def := pg_get_functiondef('public.send_direct_message(uuid,text,text,uuid,text)'::regprocedure);
  if strpos(def, 'story_open_to_me') = 0 then
    was := 'from stories where moderation_status=''approved'' and id=p_story and expires_at>now() and can_view_author(user_id)';
    now_is := replace(def, was, 'from stories where id=p_story and public.story_open_to_me(stories)');
    if (length(def) - length(replace(def, was, ''))) / length(was) <> 1 then
      raise exception 'send_direct_message is not as expected';
    end if;
    execute now_is;
  end if;
end $patch$;

-- Tagged people hear about a close-friends story only when they are on the
-- list. (Otherwise as in 202612170001.)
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
     and (not new.close_friends
          or exists(select 1 from public.close_friends c
                     where c.owner_id = new.user_id and c.friend_id = t.id))
     and not exists(select 1 from public.notifications x
                     where x.story_id = new.id and x.user_id = t.id and x.type = 'mention')
   order by t.n;
  return new;
end $$;
revoke all on function public.create_story_mention_notifications() from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
