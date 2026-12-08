-- "Онцлох газрууд": places the Night Owl team highlights. Only admins choose
-- them; everyone can read the list. A place must be an approved venue, so it
-- has passed the same moderation as every other listing.
create table if not exists public.featured_venues (
  venue_id uuid primary key references public.venues(id) on delete cascade,
  rank integer not null default 0,
  tagline text check (tagline is null or char_length(tagline) <= 80),
  added_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.featured_venues enable row level security;
revoke all on public.featured_venues from public, anon, authenticated;

create or replace function public.set_featured_venue(
  p_venue uuid, p_featured boolean, p_tagline text default null, p_rank integer default 0)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501';
  end if;
  if not coalesce(p_featured, false) then
    delete from public.featured_venues where venue_id = p_venue;
    return;
  end if;
  if not exists(select 1 from public.venues where id = p_venue and moderation_status = 'approved') then
    raise exception 'Venue must be approved' using errcode = '22023';
  end if;
  insert into public.featured_venues(venue_id, rank, tagline, added_by)
  values (p_venue, coalesce(p_rank, 0), nullif(btrim(coalesce(p_tagline, '')), ''), auth.uid())
  on conflict (venue_id) do update set rank = excluded.rank, tagline = excluded.tagline;
end $$;
revoke all on function public.set_featured_venue(uuid, boolean, text, integer) from public, anon;
grant execute on function public.set_featured_venue(uuid, boolean, text, integer) to authenticated;

create or replace function public.featured_venues_list()
returns table(venue_id uuid, name text, venue_type text, description text, address text,
  district text, phone text, cover_url text, open_time text, close_time text, tagline text)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select v.id, v.name, v.venue_type, v.description, v.address, v.district, v.phone, v.cover_url,
         v.open_time, v.close_time, f.tagline
  from public.featured_venues f join public.venues v on v.id = f.venue_id
  where v.moderation_status = 'approved'
  order by f.rank, f.created_at
  limit 20;
$$;
revoke all on function public.featured_venues_list() from public;
grant execute on function public.featured_venues_list() to anon, authenticated;

-- Admin screen: every venue with its review state and whether it is featured.
create or replace function public.admin_venues_for_featuring()
returns table(venue_id uuid, name text, venue_type text, moderation_status text,
  has_location boolean, featured boolean, tagline text, mine boolean)
language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501';
  end if;
  return query
    select v.id, v.name, v.venue_type, v.moderation_status,
           v.lat is not null and v.lng is not null, f.venue_id is not null, f.tagline,
           v.owner_id is not distinct from auth.uid()
    from public.venues v left join public.featured_venues f on f.venue_id = v.id
    order by (f.venue_id is not null) desc, v.created_at desc
    limit 300;
end $$;
revoke all on function public.admin_venues_for_featuring() from public, anon;
grant execute on function public.admin_venues_for_featuring() to authenticated;
