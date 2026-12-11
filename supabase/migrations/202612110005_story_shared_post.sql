-- Share a post to your story (Instagram "Add post to your story").
--
-- The app draws the post as an ordinary story picture, so every build shows
-- it, and keeps the post's id in stories.shared_post_id so newer builds can
-- open the post from the story. Because the picture carries the post to the
-- sharer's whole audience, only these posts can be shared:
--   * the sharer's own approved posts, or
--   * approved posts of a public, unbanned account the sharer has not
--     blocked and is not blocked by.
-- A story whose post later stops being visible to a reader (the post is
-- hidden, its author turns private or blocks the reader) is hidden from that
-- reader too; deleting the post deletes the story. Additive only.

alter table public.stories
  add column if not exists shared_post_id uuid
    references public.posts(id) on delete cascade;
create index if not exists stories_shared_post_idx
  on public.stories(shared_post_id) where shared_post_id is not null;

create or replace function public.story_share_allowed(p_post uuid, p_user uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select p_user is not null and exists (
    select 1
      from public.posts p
      join public.profiles a on a.id = p.user_id
     where p.id = p_post
       and p.moderation_status = 'approved'
       and (p.user_id = p_user
            or (not coalesce(a.is_private, true)
                and not coalesce(a.is_banned, false)
                and not public.social_pair_blocked(p_user, p.user_id))));
$$;
revoke all on function public.story_share_allowed(uuid, uuid) from public, anon, authenticated;

-- Asked by the app before it draws the story, so a refusal comes first.
create or replace function public.can_share_post_to_story(p_post uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select public.social_active() and public.story_share_allowed(p_post, auth.uid());
$$;
revoke all on function public.can_share_post_to_story(uuid) from public, anon;
grant execute on function public.can_share_post_to_story(uuid) to authenticated;

create or replace function public.story_shared_post_guard()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  if new.shared_post_id is null then return new; end if;
  if tg_op = 'UPDATE' and new.shared_post_id is not distinct from old.shared_post_id then
    return new;
  end if;
  if not public.story_share_allowed(new.shared_post_id, new.user_id) then
    raise exception 'This post cannot be shared to a story' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function public.story_shared_post_guard() from public, anon, authenticated;
drop trigger if exists story_shared_post_guard on public.stories;
create trigger story_shared_post_guard
  before insert or update of shared_post_id on public.stories
  for each row execute function public.story_shared_post_guard();

-- Readers see a shared-post story only while they could see the post itself
-- (the posts table's own read rules decide). The sharer always sees theirs.
drop policy if exists stories_shared_post_read on public.stories;
create policy stories_shared_post_read on public.stories
  as restrictive for select to anon, authenticated
  using (shared_post_id is null
         or user_id = auth.uid()
         or exists (select 1 from public.posts p where p.id = shared_post_id));
