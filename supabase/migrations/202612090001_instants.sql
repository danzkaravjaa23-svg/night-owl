-- Instants (Instagram-style): a quick camera photo sent to mutual followers.
-- Each recipient can open it once; it disappears for everyone after 24 hours.
--
-- The photo is kept in the database row itself (bytea, at most ~700 KB), not
-- in Storage, so access is decided by one rule in one place, the row is
-- removed together with the account (FK cascade), and nothing is left behind
-- in a bucket. Clients never read the tables: only the four RPCs below.
--
-- Who can see an instant: the sender, and accounts that follow the sender and
-- are followed back, while neither side is banned or blocked, the social
-- features are active, the instant has not expired, and (for recipients) it
-- has not been opened yet.

create table if not exists public.instants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  image bytea not null check (octet_length(image) between 1000 and 700000),
  mime text not null check (mime in ('image/jpeg', 'image/png', 'image/webp', 'image/heic')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '24 hours'
);
create index if not exists instants_user_idx on public.instants(user_id, created_at desc);
create index if not exists instants_expiry_idx on public.instants(expires_at);
alter table public.instants enable row level security;
revoke all on public.instants from public, anon, authenticated;

create table if not exists public.instant_views (
  instant_id uuid not null references public.instants(id) on delete cascade,
  viewer_id uuid not null references public.profiles(id) on delete cascade,
  seen_at timestamptz not null default now(),
  primary key (instant_id, viewer_id)
);
alter table public.instant_views enable row level security;
revoke all on public.instant_views from public, anon, authenticated;

-- Mutual follow and no block or ban between the two accounts.
create or replace function public.instant_pair_allowed(p_sender uuid, p_viewer uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select p_sender is not null and p_viewer is not null and p_sender <> p_viewer
     and exists(select 1 from public.follows f where f.follower_id = p_viewer and f.following_id = p_sender)
     and exists(select 1 from public.follows f where f.follower_id = p_sender and f.following_id = p_viewer)
     and not public.social_pair_blocked(p_sender, p_viewer)
     and not exists(select 1 from public.profiles p
                     where p.id in (p_sender, p_viewer) and coalesce(p.is_banned, false));
$$;
revoke all on function public.instant_pair_allowed(uuid, uuid) from public, anon, authenticated;

-- Send one instant. Returns its id. At most 30 a day per account.
create or replace function public.send_instant(p_image text, p_mime text)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid();
  bytes bytea;
  new_id uuid;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if not public.social_active() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if exists(select 1 from public.profiles where id = me and coalesce(is_banned, false))
     or not exists(select 1 from public.profiles where id = me) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_mime is null or p_mime not in ('image/jpeg', 'image/png', 'image/webp', 'image/heic')
     or p_image is null or length(p_image) > 950000 then
    raise exception 'Invalid instant' using errcode = '22023';
  end if;
  begin
    bytes := decode(p_image, 'base64');
  exception when others then
    raise exception 'Invalid instant' using errcode = '22023';
  end;
  if octet_length(bytes) not between 1000 and 700000 then
    raise exception 'Invalid instant' using errcode = '22023';
  end if;
  perform 1 from public.profiles where id = me for update;
  if (select count(*) from public.instants
       where user_id = me and created_at > now() - interval '24 hours') >= 30 then
    raise exception 'Slow down' using errcode = '54000';
  end if;
  delete from public.instants where expires_at < now();
  insert into public.instants(user_id, image, mime) values (me, bytes, p_mime)
  returning id into new_id;
  return new_id;
end $$;
revoke all on function public.send_instant(text, text) from public, anon;
grant execute on function public.send_instant(text, text) to authenticated;

-- Unopened instants waiting for me, newest sender first, one row per instant.
create or replace function public.instant_inbox()
returns table(id uuid, user_id uuid, username text, avatar_url text, created_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select i.id, i.user_id, p.username, p.avatar_url, i.created_at
    from public.instants i
    join public.profiles p on p.id = i.user_id
   where auth.uid() is not null
     and public.social_active()
     and i.expires_at > now()
     and i.user_id <> auth.uid()
     and public.instant_pair_allowed(i.user_id, auth.uid())
     and not exists(select 1 from public.instant_views v
                     where v.instant_id = i.id and v.viewer_id = auth.uid())
   order by i.created_at desc
   limit 50;
$$;
revoke all on function public.instant_inbox() from public, anon;
grant execute on function public.instant_inbox() to authenticated;

-- Open an instant once: returns the photo and records the view. A second
-- open, an expired instant or someone who is not allowed gets nothing.
create or replace function public.open_instant(p_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid();
  row public.instants;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select * into row from public.instants where id = p_id and expires_at > now();
  if not found or not public.social_active() then return null; end if;
  if row.user_id <> me then
    if not public.instant_pair_allowed(row.user_id, me) then return null; end if;
    insert into public.instant_views(instant_id, viewer_id) values (row.id, me)
    on conflict do nothing;
    if not found then return null; end if; -- already opened once
  end if;
  return jsonb_build_object(
    'id', row.id,
    'user_id', row.user_id,
    'mime', row.mime,
    'image', translate(encode(row.image, 'base64'), E'\n', ''),
    'created_at', row.created_at,
    'expires_at', row.expires_at);
end $$;
revoke all on function public.open_instant(uuid) from public, anon;
grant execute on function public.open_instant(uuid) to authenticated;

-- My own live instants with how many friends opened each.
create or replace function public.my_instants()
returns table(id uuid, created_at timestamptz, expires_at timestamptz, views integer)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select i.id, i.created_at, i.expires_at,
         (select count(*)::integer from public.instant_views v where v.instant_id = i.id)
    from public.instants i
   where i.user_id = auth.uid() and i.expires_at > now()
   order by i.created_at desc;
$$;
revoke all on function public.my_instants() from public, anon;
grant execute on function public.my_instants() to authenticated;
