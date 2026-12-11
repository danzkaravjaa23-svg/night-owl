-- Safety controls like Instagram's (owner request 2026-12-11, build 14):
--   1. Report reasons: Instagram's list (older builds' six codes stay valid).
--   2. A reported chat photo or video, and a reported review's photo, reach
--      the moderator (before, only the text did).
--   3. Mute: hide someone's posts and/or stories from your feed without
--      unfollowing; they are not told.
--   4. Hide your story from chosen people.
--   5. Going live needs at least 100 followers (enforced here; the app's
--      live video is not switched on yet).
-- Additive: no data is changed or removed.

-- 1. Report reasons ---------------------------------------------------------
create or replace function public.admin_console_report_guard()
returns trigger language plpgsql security definer
set search_path to 'pg_catalog', 'public', 'pg_temp' as $function$
declare c admin_private.action_context%rowtype;
begin
  if public.admin_console_maintenance() then
    if tg_op='DELETE' then return old; else return new; end if;
  end if;
  if tg_op='INSERT' then
    if not public.social_active() or new.reporter_id is distinct from auth.uid() then
      raise exception 'Active reporter required' using errcode='42501';
    end if;
    if new.status is distinct from 'pending'
       or new.target_type not in ('post','comment','user','venue','story','message','group_message','event','review','note','collection')
       or new.target_id is null or new.reason is null
       or new.reason not in ('spam','harassment','nudity','violence','hate','other',
                             'self_harm','exploitation','restricted_goods','child_safety',
                             'false_info','ip','impersonation','underage')
       or char_length(coalesce(new.details,''))>2000 then
      raise exception 'Invalid report' using errcode='22023';
    end if;
    perform 1 from public.profiles where id=auth.uid() for update;
    if (select count(*) from public.reports where reporter_id=auth.uid() and created_at>clock_timestamp()-interval '1 hour')>=20 then
      raise exception 'Too many reports; try again later' using errcode='54000';
    end if;
    if exists(select 1 from public.reports where reporter_id=auth.uid() and target_type=new.target_type and target_id=new.target_id and status='pending') then
      raise exception 'This target already has a pending report' using errcode='PT409';
    end if;
    new.created_at:=clock_timestamp();
    new.details:=nullif(btrim(new.details),'');
    return new;
  end if;
  if tg_op='DELETE' then
    raise exception 'Reports cannot be deleted by clients' using errcode='42501';
  end if;
  select * into c from admin_private.action_context
   where transaction_id=txid_current() and actor_id=auth.uid() and report_id=old.id;
  if not found or not public.is_admin()
     or (to_jsonb(new)-'status') is distinct from (to_jsonb(old)-'status')
     or not ((old.status='pending' and new.status in ('resolved','reviewed') and c.action<>'reopen_report')
          or (old.status in ('resolved','reviewed') and new.status='pending' and c.action='reopen_report')) then
    raise exception 'Report transitions require a server moderation action' using errcode='42501';
  end if;
  return new;
end $function$;

-- 2. Reported media reach the moderator --------------------------------------
create or replace function public.ugc_report_capture()
returns trigger language plpgsql
set search_path to 'pg_catalog', 'public', 'pg_temp' as $function$
declare tbl text; owner_col text; r jsonb; body text; media text; media_parts text[]; chat_media text;
begin
  if current_setting('role',true)='service_role'
     or (auth.uid() is null and coalesce(current_setting('role',true),'none') not in ('anon','authenticated')
         and session_user not in ('anon','authenticated')) then
    return new;
  end if;
  tbl:=case new.target_type when 'post' then 'posts' when 'comment' then 'comments' when 'user' then 'profiles'
    when 'venue' then 'venues' when 'story' then 'stories' when 'message' then 'messages'
    when 'group_message' then 'group_messages' when 'event' then 'events' when 'review' then 'venue_reviews'
    when 'note' then 'notes' when 'collection' then 'place_collections' end;
  owner_col:=case new.target_type when 'user' then 'id' when 'venue' then 'owner_id' when 'event' then 'organizer_id'
    when 'message' then 'sender_id' when 'group_message' then 'sender_id' else 'user_id' end;
  if tbl is null then raise exception 'Invalid report type' using errcode='22023'; end if;
  execute format('select to_jsonb(t) from public.%I t where id=$1',tbl) into r using new.target_id;
  if r is null then raise exception 'Report target unavailable' using errcode='42501'; end if;
  new.target_author_id:=(r->>owner_col)::uuid;
  body:=left(coalesce(r->>'text',r->>'body',r->>'caption',r->>'comment',r->>'description',r->>'bio',
                      r->>'title',r->>'name',r->>'username',''),2000);
  media:=case when new.target_type in ('post','story') then r->>'media_url'
    when new.target_type='message' then r->>'story_media_url'
    when new.target_type='review' then r->'photos'->>0
    when new.target_type in ('event','venue','user') then coalesce(r->>'cover_url',r->>'avatar_url')
    else null end;
  media_parts:=regexp_match(coalesce(media,''),'/storage/v1/object/public/(posts|stories|avatars|venues)/([^/?#]+)/([^?#]+)$');
  if media_parts is not null and not public.social_media_readable(media_parts[1],media_parts[2]||'/'||media_parts[3]) then
    media:=null; media_parts:=null;
  end if;
  -- A photo or video sent in the chat: the reporter is in that chat, so the
  -- file is theirs to show; the moderator reads it through chat_media_readable.
  if new.target_type='message' then
    chat_media:=nullif(r->>'media_path','');
  end if;
  new.target_snapshot:=jsonb_build_object('body',body,'media_url',media,
    'media_owner',case when media_parts is not null then media_parts[2] else null end,
    'note_text',case when new.target_type='message' then left(r->>'note_text',300) else null end,
    'chat_media_path',chat_media);
  return new;
end $function$;

create or replace function public.admin_console_reports(p_status text default 'pending', p_offset integer default 0, p_limit integer default 30)
returns jsonb language plpgsql stable security definer
set search_path to 'pg_catalog', 'public', 'pg_temp' as $function$
declare result jsonb;
begin
  perform public.admin_console_require_admin();
  perform public.admin_console_validate_page(p_offset,p_limit);
  if p_status is null or p_status not in ('pending','resolved','reviewed','all') then
    raise exception 'Invalid status' using errcode='22023';
  end if;
  with page as(
    select r.*,p.username reporter_username,row_number() over(order by r.created_at desc,r.id desc) n
      from public.reports r left join public.profiles p on p.id=r.reporter_id
     where p_status='all' or r.status=p_status
     order by r.created_at desc,r.id desc offset p_offset limit p_limit+1)
  select jsonb_build_object('items',coalesce(jsonb_agg((to_jsonb(page)-array['n','target_snapshot'])
           ||jsonb_build_object('target_excerpt',target_snapshot->>'body',
                                'target_media_url',target_snapshot->>'media_url',
                                'target_chat_media',target_snapshot->>'chat_media_path') order by n)
           filter(where n<=p_offset+p_limit),'[]'::jsonb),'has_more',count(*)>p_limit)
    into result from page;
  return result;
end $function$;

-- The two people in the chat, and a moderator for a file someone reported.
create or replace function public.chat_media_readable(p_name text)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and (
    split_part(p_name, '/', 1) = auth.uid()::text
    or exists(select 1 from public.messages m
               where m.media_path in (p_name,
                       case when char_length(p_name) > 10 and right(p_name, 10) = '.thumb.jpg'
                            then left(p_name, char_length(p_name) - 10) end)
                 and auth.uid() in (m.sender_id, m.receiver_id))
    or (public.is_admin() and exists(select 1 from public.reports r
               where r.target_type = 'message'
                 and r.target_snapshot->>'chat_media_path' in (p_name,
                       case when char_length(p_name) > 10 and right(p_name, 10) = '.thumb.jpg'
                            then left(p_name, char_length(p_name) - 10) end))));
$$;
revoke all on function public.chat_media_readable(text) from public, anon;
grant execute on function public.chat_media_readable(text) to authenticated;

-- 3. Mute ---------------------------------------------------------------------
create table if not exists public.user_mutes (
  user_id uuid not null references public.profiles(id) on delete cascade,
  muted_id uuid not null references public.profiles(id) on delete cascade,
  mute_posts boolean not null default false,
  mute_stories boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (user_id, muted_id),
  constraint user_mutes_not_self check (user_id <> muted_id)
);
alter table public.user_mutes enable row level security;
revoke all on public.user_mutes from public, anon, authenticated;
grant select on public.user_mutes to authenticated;
drop policy if exists user_mutes_own_read on public.user_mutes;
create policy user_mutes_own_read on public.user_mutes for select to authenticated
  using (user_id = auth.uid());

-- Sets what of p_user I see; nothing muted removes the row.
create or replace function public.set_mute(p_user uuid, p_posts boolean, p_stories boolean)
returns void language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_user is null or p_user = me or not exists(select 1 from public.profiles where id = p_user) then
    raise exception 'Invalid account' using errcode = '22023';
  end if;
  if not coalesce(p_posts, false) and not coalesce(p_stories, false) then
    delete from public.user_mutes where user_id = me and muted_id = p_user;
    return;
  end if;
  if not exists(select 1 from public.user_mutes where user_id = me and muted_id = p_user)
     and (select count(*) from public.user_mutes where user_id = me) >= 2000 then
    raise exception 'Too many muted accounts' using errcode = '54000';
  end if;
  insert into public.user_mutes(user_id, muted_id, mute_posts, mute_stories)
  values (me, p_user, coalesce(p_posts, false), coalesce(p_stories, false))
  on conflict (user_id, muted_id) do update
    set mute_posts = excluded.mute_posts, mute_stories = excluded.mute_stories;
end $$;
revoke all on function public.set_mute(uuid, boolean, boolean) from public, anon;
grant execute on function public.set_mute(uuid, boolean, boolean) to authenticated;

-- The feed leaves out posts of people whose posts I muted. Their profile
-- still shows everything.
create or replace function public.get_discovery_feed(p_following boolean default false,
  p_before timestamp with time zone default null, p_before_id uuid default null, p_limit integer default 20)
returns setof jsonb language sql stable set search_path to 'public', 'pg_temp' as $function$
  select to_jsonb(p)||jsonb_build_object(
           'profiles',jsonb_build_object('id',pr.id,'username',pr.username,'avatar_url',pr.avatar_url,'is_verified',pr.is_verified),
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

-- 4. Hide my story from chosen people ----------------------------------------
create table if not exists public.story_hides (
  owner_id uuid not null references public.profiles(id) on delete cascade,
  viewer_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (owner_id, viewer_id),
  constraint story_hides_not_self check (owner_id <> viewer_id)
);
alter table public.story_hides enable row level security;
revoke all on public.story_hides from public, anon, authenticated;
grant select on public.story_hides to authenticated;
drop policy if exists story_hides_own_read on public.story_hides;
create policy story_hides_own_read on public.story_hides for select to authenticated
  using (owner_id = auth.uid());

create or replace function public.set_story_hidden(p_viewer uuid, p_hidden boolean)
returns void language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_viewer is null or p_viewer = me or not exists(select 1 from public.profiles where id = p_viewer) then
    raise exception 'Invalid account' using errcode = '22023';
  end if;
  if coalesce(p_hidden, false) then
    if (select count(*) from public.story_hides where owner_id = me) >= 2000 then
      raise exception 'Too many hidden accounts' using errcode = '54000';
    end if;
    insert into public.story_hides(owner_id, viewer_id) values (me, p_viewer)
    on conflict do nothing;
  else
    delete from public.story_hides where owner_id = me and viewer_id = p_viewer;
  end if;
end $$;
revoke all on function public.set_story_hidden(uuid, boolean) from public, anon;
grant execute on function public.set_story_hidden(uuid, boolean) to authenticated;

create or replace function public.story_hidden_from_me(p_owner uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and exists(
    select 1 from public.story_hides h where h.owner_id = p_owner and h.viewer_id = auth.uid());
$$;
revoke all on function public.story_hidden_from_me(uuid) from public;
grant execute on function public.story_hidden_from_me(uuid) to anon, authenticated;

drop policy if exists stories_hidden_from_viewer on public.stories;
create policy stories_hidden_from_viewer on public.stories
  as restrictive for select to anon, authenticated
  using (user_id = auth.uid() or not public.story_hidden_from_me(user_id));

-- 5. Live needs 100 followers -------------------------------------------------
create or replace function public.can_go_live()
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and public.social_active()
     and (select count(*) from public.follows f where f.following_id = auth.uid()) >= 100;
$$;
revoke all on function public.can_go_live() from public, anon;
grant execute on function public.can_go_live() to authenticated;

drop policy if exists live_streams_hundred_followers on public.live_streams;
create policy live_streams_hundred_followers on public.live_streams
  as restrictive for insert to authenticated
  with check (public.can_go_live());
