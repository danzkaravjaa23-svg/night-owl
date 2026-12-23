-- What the check of 2026-12-23 found about people and comments:
--   * somebody I blocked still found my profile, which told them that THEY
--     had blocked me;
--   * a comment of a person with a private profile was counted and announced,
--     but the author of the post could not read it;
--   * an answer to a comment read "commented on your post", the last answer of
--     a talk and every @name told nobody;
--   * the feed gave no name of its own for people who never chose a username.
-- Works with every build already installed. Runs on a live database and can be
-- run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── A blocked person does not find who blocked them ──
create or replace function public.blocked_me(p_person uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select exists(select 1 from public.blocks b
                 where b.blocker_id = p_person and b.blocked_id = auth.uid());
$$;
revoke all on function public.blocked_me(uuid) from public;
grant execute on function public.blocked_me(uuid) to anon, authenticated;

-- The one who blocked still reads the other profile, to undo it there.
drop policy if exists profiles_not_for_blocked on public.profiles;
create policy profiles_not_for_blocked on public.profiles
  as restrictive for select to anon, authenticated
  using (id = auth.uid() or not public.blocked_me(id) or public.is_admin());

-- ── Comments are read by whoever may read the post ──
-- can_view_author without its rule for private profiles: a private profile
-- hides its own posts, not what its owner writes under the post of another.
create or replace function public.comment_writer_open(p_writer uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select exists(select 1 from public.profiles p
                 where p.id = p_writer
                   and (p.id = auth.uid()
                        or (not coalesce(p.is_banned, false)
                            and not public.social_pair_blocked(auth.uid(), p.id))));
$$;
revoke all on function public.comment_writer_open(uuid) from public;
grant execute on function public.comment_writer_open(uuid) to anon, authenticated;

drop policy if exists social_comments_read on public.comments;
create policy social_comments_read on public.comments
  as restrictive for select to anon, authenticated
  using (public.comment_writer_open(user_id)
         and exists(select 1 from public.posts where id = post_id));

-- ── Notices about comments and @names ──
-- Tells the people named with an @ in p_text, a caption or a comment under
-- p_post: the first ten names, nobody of p_told, and only who can open the
-- post and read what p_actor writes.
create or replace function public.notify_mentioned(
  p_post uuid, p_actor uuid, p_text text, p_what text, p_told uuid[])
returns void language sql security definer
set search_path = pg_catalog, public, pg_temp as $$
  insert into public.notifications(user_id, actor_id, actor_name, type, message, post_id)
  select t.id, p_actor, a.username, 'mention',
         coalesce(a.username, 'Хэн нэгэн') || p_what, p_post
    from (select p.id, min(x.n) as n
            from (select rtrim(m[1], '.') as name, min(f.n) as n
                    from regexp_matches(coalesce(p_text, ''),
                           '(?<!\w)@([A-Za-z0-9_.]+)', 'g') with ordinality as f(m, n)
                   group by 1 order by 2 limit 10) x
            join public.profiles p on p.username in (x.name, lower(x.name))
           where not coalesce(p.is_banned, false)
           group by p.id) t
    join public.profiles a on a.id = p_actor
    join public.posts o on o.id = p_post and o.moderation_status = 'approved'
    join public.profiles w on w.id = o.user_id
   where t.id <> p_actor and t.id <> all(p_told)
     and not public.social_pair_blocked(p_actor, t.id)
     and (t.id = w.id
          or (not coalesce(w.is_banned, false)
              and not public.social_pair_blocked(w.id, t.id)
              and (not coalesce(w.is_private, false)
                   or exists(select 1 from public.follows f
                              where f.follower_id = t.id and f.following_id = w.id))))
   order by t.n;
$$;
revoke all on function public.notify_mentioned(uuid, uuid, text, text, uuid[])
  from public, anon, authenticated;

-- As in 202611070001. An answer now tells the person who wrote the comment it
-- stands under, the author of the post, and the people named in it.
create or replace function public.create_comment_notification() returns trigger
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare owner uuid; answered uuid; name text; parent uuid;
begin
 if new.moderation_status<>'approved' or (tg_op='UPDATE' and old.moderation_status='approved') then return new; end if;
 if tg_op='UPDATE' and exists(select 1 from admin_private.ugc_report_holds h where h.kind='comment' and h.target_id=new.id and h.previously_published) then return new; end if;
 parent:=nullif(to_jsonb(new)->>'parent_id','')::uuid;
 select username into name from public.profiles where id=new.user_id;
 select user_id into owner from public.posts where id=new.post_id;
 select user_id into answered from public.comments where id=parent;
 if answered=owner then owner:=null; end if; -- told once, as the one answered
 insert into public.notifications(user_id,actor_id,actor_name,type,message,post_id)
 select t.id,new.user_id,name,'comment',coalesce(name,'Хэн нэгэн')||t.what,new.post_id
  from (values(answered,' таны сэтгэгдэлд хариуллаа'),(owner,' таны постод сэтгэгдэл бичлээ')) t(id,what)
  where t.id<>new.user_id;
 perform public.notify_mentioned(new.post_id,new.user_id,new.body,' таныг сэтгэгдэлдээ дурдлаа',
  array_remove(array[answered,owner],null));
 return new;
end $$;
revoke all on function public.create_comment_notification() from public,anon,authenticated;

-- A caption tells them when the post can be seen: at once, or after a
-- moderator let it through. Nobody twice for one post.
create or replace function public.create_post_mention_notifications()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  if new.moderation_status = 'approved' then
    perform public.notify_mentioned(new.id, new.user_id, new.caption, ' таныг постдоо дурдлаа',
      array(select n.user_id from public.notifications n
             where n.post_id = new.id and n.actor_id = new.user_id and n.type = 'mention'));
  end if;
  return new;
end $$;
revoke all on function public.create_post_mention_notifications() from public, anon, authenticated;
drop trigger if exists on_post_mention on public.posts;
create trigger on_post_mention
  after insert or update of moderation_status on public.posts
  for each row execute function public.create_post_mention_notifications();

-- ── The feed: also the author's own name ──
-- As in 202612110006, with full_name.
create or replace function public.get_discovery_feed(p_following boolean default false,
  p_before timestamp with time zone default null, p_before_id uuid default null, p_limit integer default 20)
returns setof jsonb language sql stable set search_path to 'public', 'pg_temp' as $function$
  select to_jsonb(p)||jsonb_build_object(
           'profiles',jsonb_build_object('id',pr.id,'username',pr.username,'full_name',pr.full_name,'avatar_url',pr.avatar_url,'is_verified',pr.is_verified),
           'venue_name',coalesce(v.name,p.venue_name),
           'is_liked_by_me',exists(select 1 from likes where post_id=p.id and user_id=auth.uid()))
    from posts p join profiles pr on pr.id=p.user_id
    left join venue_catalog v on v.ref=p.venue_ref
   where (not p_following or exists(select 1 from follows where follower_id=auth.uid() and following_id=p.user_id))
     and not exists(select 1 from user_mutes m where m.user_id=auth.uid() and m.muted_id=p.user_id and m.mute_posts)
     and (p_before is null or (p.created_at,p.id)<(p_before,coalesce(p_before_id,'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
   order by p.created_at desc,p.id desc
   limit greatest(1,least(coalesce(p_limit,20),50));
$function$;
revoke all on function public.get_discovery_feed(boolean, timestamptz, uuid, integer) from public;
grant execute on function public.get_discovery_feed(boolean, timestamptz, uuid, integer) to anon, authenticated;

notify pgrst, 'reload schema';
commit;
