-- Reposts (Instagram-style): share someone else's post to your profile's
-- Reposts tab. A repost never widens who can see a post: every read below
-- applies the normal post rules for the reader (approved, author visible to
-- the reader, no block), so a repost of a private account's post is only
-- visible to people who could already see the original.
create table if not exists public.post_reposts (
  post_id uuid not null references public.posts(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);
create index if not exists post_reposts_user_idx on public.post_reposts(user_id, created_at desc);
alter table public.post_reposts enable row level security;
revoke all on public.post_reposts from public, anon, authenticated;

-- Toggles my repost; returns true when the post is now reposted.
create or replace function public.toggle_repost(p_post uuid)
returns boolean language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); author uuid;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if not public.social_active() then raise exception 'Not allowed' using errcode = '42501'; end if;
  delete from public.post_reposts where post_id = p_post and user_id = me;
  if found then return false; end if;
  select p.user_id into author from public.posts p
   where p.id = p_post and p.moderation_status = 'approved' and public.can_view_author(p.user_id);
  if author is null or author = me or public.social_pair_blocked(me, author) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if (select count(*) from public.post_reposts
       where user_id = me and created_at > now() - interval '1 hour') >= 60 then
    raise exception 'Slow down' using errcode = '54000';
  end if;
  insert into public.post_reposts(post_id, user_id) values (p_post, me);
  return true;
end $$;
revoke all on function public.toggle_repost(uuid) from public, anon;
grant execute on function public.toggle_repost(uuid) to authenticated;

create or replace function public.my_repost_ids()
returns setof uuid language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select post_id from public.post_reposts where user_id = auth.uid()
   order by created_at desc limit 1000;
$$;
revoke all on function public.my_repost_ids() from public, anon;
grant execute on function public.my_repost_ids() to authenticated;

-- Posts p_user reposted that the caller is allowed to see, newest first.
create or replace function public.reposts_of(p_user uuid)
returns table(id uuid, user_id uuid, media_url text, likes_count integer, created_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select p.id, p.user_id, p.media_url, p.likes_count::integer, p.created_at
    from public.post_reposts r
    join public.posts p on p.id = r.post_id
   where r.user_id = p_user
     and public.social_active()
     and public.can_view_author(p_user)
     and p.moderation_status = 'approved'
     and public.can_view_author(p.user_id)
     and (auth.uid() is null or not public.social_pair_blocked(auth.uid(), p.user_id))
   order by r.created_at desc
   limit 90;
$$;
revoke all on function public.reposts_of(uuid) from public;
grant execute on function public.reposts_of(uuid) to anon, authenticated;
