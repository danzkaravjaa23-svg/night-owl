-- Reviews for every place on the map (owner request 2026-12-11: "tap a
-- place on the map, write a review, with or without a photo, and see it
-- when tapped").
--
-- venue_reviews only knew the registered venues (venue_id). The map's
-- places come from OpenStreetMap and are named by a reference such as
-- 'osm:node:123'. A review now names one or the other, and may carry up
-- to four photos. Everything else stays as it was: one review per person
-- per place, the content guard (blocked terms, holds, reports with target
-- 'review'), the approved-only read rule and the venue rating triggers
-- (which skip a row without venue_id).
--
-- Photos live in the private 'posts' bucket under the author's folder; the
-- guard already checks that every entry of `photos` is our own Storage
-- object of the submitting author. social_media_readable lets a viewer
-- read a photo exactly when the viewer may read its review.

alter table public.venue_reviews alter column venue_id drop not null;
alter table public.venue_reviews
  add column if not exists place_ref text,
  add column if not exists photos text[] not null default '{}'::text[];

alter table public.venue_reviews drop constraint if exists venue_reviews_one_place;
alter table public.venue_reviews add constraint venue_reviews_one_place
  check ((venue_id is null) <> (place_ref is null));
alter table public.venue_reviews drop constraint if exists venue_reviews_place_ref_format;
alter table public.venue_reviews add constraint venue_reviews_place_ref_format
  check (place_ref is null or place_ref ~ '^osm:(node|way|relation):[1-9][0-9]{0,18}$');
alter table public.venue_reviews drop constraint if exists venue_reviews_photo_count;
alter table public.venue_reviews add constraint venue_reviews_photo_count
  check (cardinality(photos) <= 4);
alter table public.venue_reviews drop constraint if exists venue_reviews_comment_length;
alter table public.venue_reviews add constraint venue_reviews_comment_length
  check (comment is null or char_length(comment) <= 1000);

-- The table grants columns one by one: the new ones must be named too. A
-- review's place is set once; its photos may change with an edit.
grant select (place_ref, photos) on public.venue_reviews to anon, authenticated;
grant insert (place_ref, photos) on public.venue_reviews to authenticated;
grant update (photos) on public.venue_reviews to authenticated;

create unique index if not exists venue_reviews_place_ref_user_id_key
  on public.venue_reviews (place_ref, user_id) where place_ref is not null;
create index if not exists venue_reviews_place_ref_created
  on public.venue_reviews (place_ref, created_at desc) where place_ref is not null;

-- The content guard screens a review's words only, so the photos are
-- checked here: each must be an upload of the review's author in the
-- 'posts' bucket, named review_<id>_<n>.jpg (no external or signed URL).
create or replace function public.venue_review_photos_guard() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare origin text; photo text;
begin
  if cardinality(new.photos) = 0 then return new; end if;
  if tg_op = 'UPDATE' and new.photos is not distinct from old.photos then return new; end if;
  select storage_origin into strict origin from admin_private.ugc_media_config where singleton;
  foreach photo in array new.photos loop
    if photo is null
       or not starts_with(photo, origin || '/storage/v1/object/public/posts/' || new.user_id::text || '/review_')
       or substring(photo from char_length(origin) + 1)
          !~ '^/storage/v1/object/public/posts/[0-9a-fA-F-]{36}/review_[A-Za-z0-9_-]{1,80}\.jpg$' then
      raise exception 'Review photos must be the author''s own uploads' using errcode = '42501';
    end if;
  end loop;
  return new;
end $$;
revoke all on function public.venue_review_photos_guard() from public, anon, authenticated;
drop trigger if exists venue_review_photos_guard on public.venue_reviews;
create trigger venue_review_photos_guard before insert or update of photos on public.venue_reviews
  for each row execute function public.venue_review_photos_guard();

-- A review cannot be moved to another place.
drop trigger if exists interaction_identity_guard on public.venue_reviews;
create trigger interaction_identity_guard before update on public.venue_reviews
  for each row execute function interaction_identity_guard('id', 'venue_id', 'place_ref', 'user_id');

-- Unchanged from the deployed definition except the last clause (review photos).
CREATE OR REPLACE FUNCTION public.social_media_readable(p_bucket text, p_name text) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'pg_catalog', 'public', 'pg_temp' AS $function$ select (split_part(p_name,'/',1)=auth.uid()::text and public.social_active()) or (p_bucket='posts' and exists(select 1 from public.posts p where p.user_id::text=split_part(p_name,'/',1) and ((p.moderation_status='approved' and public.can_view_author(p.user_id)) or public.social_admin()) and (public.ugc_owned_media_path(p.media_url,'posts')=p_name or exists(select 1 from unnest(p.media_urls) u where public.ugc_owned_media_path(u,'posts')=p_name)))) or (p_bucket='posts' and exists(select 1 from public.events e where e.organizer_id::text=split_part(p_name,'/',1) and (e.moderation_status='approved' or public.social_admin()) and public.ugc_owned_media_path(e.cover_url,'posts')=p_name)) or (p_bucket='stories' and exists(select 1 from public.stories s where s.user_id::text=split_part(p_name,'/',1) and ((s.moderation_status='approved' and s.expires_at>now() and public.can_view_author(s.user_id)) or (s.moderation_status='pending' and public.social_admin())) and public.ugc_owned_media_path(s.media_url,'stories')=p_name)) or (p_bucket in ('posts','stories','avatars','venues') and exists(select 1 from public.stories s where s.user_id::text=split_part(p_name,'/',1) and ((s.moderation_status='approved' and s.expires_at>now() and public.can_view_author(s.user_id)) or (s.moderation_status='pending' and public.social_admin())) and public.ugc_owned_media_path(to_jsonb(s)->>'music_url',p_bucket)=p_name)) or (p_bucket='avatars' and exists(select 1 from public.profiles p where p.id::text=split_part(p_name,'/',1) and p.moderation_public_ready and public.can_view_author(p.id) and (public.ugc_owned_media_path(p.avatar_url,'avatars')=p_name or public.ugc_owned_media_path(to_jsonb(p)->>'cover_url','avatars')=p_name))) or (p_bucket='avatars' and public.social_admin() and exists(select 1 from admin_private.ugc_profile_drafts d where d.profile_id::text=split_part(p_name,'/',1) and (public.ugc_owned_media_path(d.candidate->>'avatar_url','avatars')=p_name or public.ugc_owned_media_path(d.candidate->>'cover_url','avatars')=p_name))) or (p_bucket='avatars' and public.social_admin() and exists(select 1 from public.profiles p where p.id::text=split_part(p_name,'/',1) and p.moderation_status='pending' and (public.ugc_owned_media_path(p.avatar_url,'avatars')=p_name or public.ugc_owned_media_path(to_jsonb(p)->>'cover_url','avatars')=p_name))) or (p_bucket='venues' and exists(select 1 from public.venues v where (v.moderation_status='approved' or public.social_admin()) and (public.ugc_owned_media_path(v.cover_url,'venues')=p_name or exists(select 1 from jsonb_array_elements_text(case when jsonb_typeof(to_jsonb(v)->'photos')='array' then to_jsonb(v)->'photos' else '[]'::jsonb end) u where public.ugc_owned_media_path(u,'venues')=p_name)))) or (p_bucket='venues' and exists(select 1 from public.venue_catalog v where v.moderation_status='approved' and public.ugc_owned_media_path(v.cover_url,'venues')=p_name)) or (p_bucket in ('posts','stories','avatars','venues') and public.social_admin() and exists(select 1 from public.reports r where r.status='pending' and r.target_type in ('post','story','message','event','venue','user') and coalesce(r.target_snapshot->>'media_owner',r.target_author_id::text)=split_part(p_name,'/',1) and public.ugc_owned_media_path(r.target_snapshot->>'media_url',p_bucket)=p_name)) or (p_bucket='posts' and exists(select 1 from public.venue_reviews r where r.user_id::text=split_part(p_name,'/',1) and ((r.moderation_status='approved' and public.can_view_author(r.user_id)) or public.social_admin()) and exists(select 1 from unnest(r.photos) u where public.ugc_owned_media_path(u,'posts')=p_name))); $function$;
