-- What the audit of 2026-12-23 found about places, closed on the server.
--   * an owner saw 0 guests: a check-in is private and only its row was asked
--     for; the owner now gets the number, never a name;
--   * the moderator was asked to confirm the photos of a place review without
--     being told that it has any;
--   * what an admin corrected in the place list (address, photo) was lost at
--     the next check-in or review;
--   * blocking or banning somebody left their place reviews and events public;
--   * an organizer taking back an event of their own was allowed only by a
--     script in the root folder.
-- Runs on a live database and can be run again. Staging first. The app also
-- works on a server without it.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── How many people are at my places now ──
-- venues.checkin_count is no answer: it goes down only when a row is deleted.
create or replace function public.my_venue_guests() returns integer
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select count(*)::integer from public.checkins c join public.venues v on v.id = c.venue_id
   where v.owner_id = auth.uid() and c.expires_at > now();
$$;
revoke all on function public.my_venue_guests() from public, anon;
grant execute on function public.my_venue_guests() to authenticated;

-- ── A place review is judged with its photos ──
-- As in 202611030009, plus the photos that reviews have since 202612110004. A
-- clean review stays public: new pictures wait only on posts, stories and
-- collections (202611070001).
create or replace function public.ugc_public_fields(p_table text,p_row jsonb) returns jsonb
language sql immutable set search_path=pg_catalog,public,pg_temp as $$
 select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) from jsonb_each(p_row)
 where key=any(case p_table
 when 'posts' then array['caption','media_url','media_urls','media_type','venue_id','venue_ref','venue_name']
 when 'stories' then array['caption','media_url','media_type','duration','venue_id','venue_ref','mentions','music_url','music_title','music_artist']
 when 'comments' then array['body']
 when 'events' then array['title','description','cover_url','venue_id','starts_at','ends_at','price','capacity']
 when 'venue_reviews' then array['rating','comment','photos']
 when 'profiles' then array['username','full_name','bio','avatar_url','cover_url','interests']
 when 'notes' then array['text','venue_id']
 when 'place_collections' then array['title','name','description','cover_url','is_public']
 when 'venues' then array['name','venue_type','description','district','address','lat','lng','cover_url','photos','phone','website_url','open_time','close_time','opening_hours']
 else array[]::text[] end);
$$;
revoke all on function public.ugc_public_fields(text,jsonb) from public,anon,authenticated;

-- ── The place list follows the owner's words, not the counters ──
create or replace function public.sync_venue_catalog() returns trigger
language plpgsql security definer set search_path=public,pg_temp as $$
begin
  -- A check-in or a review only moved a number.
  if tg_op='UPDATE' and (old.name,old.venue_type,old.address,old.district,old.lat,old.lng,old.cover_url,old.phone)
      is not distinct from (new.name,new.venue_type,new.address,new.district,new.lat,new.lng,new.cover_url,new.phone) then
    return new;
  end if;
  insert into venue_catalog(ref,venue_id,name,venue_type,address,district,lat,lng,cover_url,phone)
    values(new.id::text,new.id,new.name,new.venue_type,new.address,new.district,new.lat,new.lng,new.cover_url,new.phone)
    on conflict(ref) do update set name=excluded.name,venue_type=excluded.venue_type,address=excluded.address,
      district=excluded.district,lat=excluded.lat,lng=excluded.lng,cover_url=excluded.cover_url,phone=excluded.phone;
  if tg_op='UPDATE' then
    update venue_catalog set reviewed_at=null,reviewed_by=null where ref=new.id::text;
    delete from pilot_venues where venue_ref=new.id::text;
  end if;
  return new;
end $$;
revoke all on function public.sync_venue_catalog() from public,anon,authenticated;

-- ── Reviews and events of people who are blocked or banned ──
-- Whose words and events I do not read: banned people, and those between whom
-- and me one blocked the other. Asked once for a question, not once for a row,
-- and in a schema the API does not serve (as in 202612230002).
create or replace function account_private.hidden_people()
returns setof uuid language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select id from public.profiles where is_banned
  union all
  select blocked_id from public.blocks where blocker_id = auth.uid()
  union all
  select blocker_id from public.blocks where blocked_id = auth.uid();
$$;
revoke all on function account_private.hidden_people() from public;
grant execute on function account_private.hidden_people() to anon, authenticated;
-- A person with a private profile still reviews and invites in public.
drop policy if exists reviews_of_visible_people on public.venue_reviews;
create policy reviews_of_visible_people on public.venue_reviews as restrictive for select to anon, authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin())
         or user_id not in (select account_private.hidden_people()));
drop policy if exists events_of_visible_people on public.events;
create policy events_of_visible_people on public.events as restrictive for select to anon, authenticated
  using (organizer_id is null or organizer_id = (select auth.uid()) or (select public.is_admin())
         or organizer_id not in (select account_private.hidden_people()));

-- ── Taking back an event of one's own ──
-- The rule of supabase_admin_events.sql, so that every server has it.
drop policy if exists "Admin events delete" on public.events;
create policy "Admin events delete" on public.events
  for delete using ((select auth.uid()) = organizer_id or (select public.is_admin()));

notify pgrst, 'reload schema';
commit;
