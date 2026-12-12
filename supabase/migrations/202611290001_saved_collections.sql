-- Private saved-post collections ("Цуглуулга" inside Хадгалсан), like
-- Instagram's saved collections. saved_posts stays the single source of truth
-- for "Бүх хадгалсан": a collection is a named, private subset of the owner's
-- saved posts. Composite foreign keys keep every membership on the collection
-- owner's own saved_posts row, so unsaving a post removes it from every
-- collection (cascade), while deleting a collection or removing a post from it
-- never unsaves anything. Owner-only RLS, no anon access, narrow column grants.
-- Existing saved_posts rows, policies and grants are not changed; there is no
-- backfill and no default collection. Idempotent: a second run changes nothing.
-- Paste the whole file into the Supabase SQL Editor and Run, then run the read
-- only tools/deployment/tests/saved_collections_postflight.sql (expect PASS).
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- Abort before any change when the live schema is not the reviewed one. The
-- membership foreign key needs a non-partial, non-deferrable unique key on
-- exactly saved_posts(user_id, post_id), like the legacy primary key.
do $$
declare
  t text;
begin
  if to_regprocedure('public.social_active()') is null then
    raise exception 'Saved collections require public.social_active(); apply 202610160001_social_discovery.sql first';
  end if;
  foreach t in array array['profiles', 'posts', 'saved_posts'] loop
    if to_regclass('public.' || t) is null then
      raise exception 'Saved collections require the table public.%', t;
    end if;
  end loop;
  if not exists (
    select 1 from pg_class
    where oid = 'public.saved_posts'::regclass and relrowsecurity
  ) then
    raise exception 'public.saved_posts must have row level security enabled';
  end if;
  if not exists (
    select 1 from pg_index i
    where i.indrelid = 'public.saved_posts'::regclass
      and i.indisunique and i.indisvalid and i.indimmediate
      and i.indpred is null and i.indexprs is null and i.indnkeyatts = 2
      and (select array_agg(a.attname::text order by a.attname)
           from pg_attribute a
           where a.attrelid = i.indrelid
             and a.attnum in (i.indkey[0], i.indkey[1])) = array['post_id', 'user_id']
  ) then
    raise exception 'saved_posts(user_id, post_id) unique key is required';
  end if;
  if exists (
    select 1
    from (values ('profiles', 'id'), ('posts', 'id'),
                 ('saved_posts', 'user_id'), ('saved_posts', 'post_id')) as c(t, col)
    where not exists (
      select 1 from pg_attribute a
      where a.attrelid = ('public.' || c.t)::regclass and a.attname = c.col
        and a.atttypid = 'uuid'::regtype and not a.attisdropped
    )
  ) then
    raise exception 'Saved collections require uuid profiles.id, posts.id and saved_posts(user_id, post_id)';
  end if;
end;
$$;

create table if not exists public.saved_collections (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  name text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint saved_collections_owner_fkey foreign key (user_id)
    references public.profiles (id) on delete cascade,
  -- Flutter limits names to 40 graphemes; PostgreSQL counts code points, so
  -- the stored limit is looser and combined emoji are not rejected.
  constraint saved_collections_name_check
    check (char_length(btrim(name)) between 1 and 120),
  -- Target of the membership foreign key that pins rows to the owner.
  constraint saved_collections_id_owner_key unique (id, user_id)
);

create table if not exists public.saved_collection_posts (
  collection_id uuid not null,
  user_id uuid not null,
  post_id uuid not null,
  created_at timestamptz not null default now(),
  constraint saved_collection_posts_pkey primary key (collection_id, post_id),
  constraint saved_collection_posts_collection_fkey foreign key (collection_id, user_id)
    references public.saved_collections (id, user_id) on delete cascade,
  constraint saved_collection_posts_saved_fkey foreign key (user_id, post_id)
    references public.saved_posts (user_id, post_id) on delete cascade,
  constraint saved_collection_posts_post_fkey foreign key (post_id)
    references public.posts (id) on delete cascade
);

create index if not exists saved_collections_owner_recent
  on public.saved_collections (user_id, updated_at desc, id desc);
-- Exact names, not lower(): the hosted locale may not fold Cyrillic. The
-- client performs the case-insensitive duplicate check before writing.
create unique index if not exists saved_collections_owner_name
  on public.saved_collections (user_id, btrim(name));
create index if not exists saved_collection_posts_recent
  on public.saved_collection_posts (collection_id, created_at desc, post_id desc);
-- Serves both delete cascades (saved_posts and posts) and the
-- "which of my collections hold this post" lookup.
create index if not exists saved_collection_posts_saved
  on public.saved_collection_posts (post_id, user_id);

-- The server owns updated_at; any client value is replaced.
create or replace function public.saved_collections_touch()
returns trigger
language plpgsql security invoker
set search_path = ''
as $$
begin
  new.updated_at := pg_catalog.now();
  return new;
end;
$$;
revoke all on function public.saved_collections_touch() from public, anon, authenticated;
drop trigger if exists saved_collections_touch on public.saved_collections;
create trigger saved_collections_touch
  before update on public.saved_collections
  for each row execute function public.saved_collections_touch();

-- Soft cap; the client also checks it. Counts only rows the caller can read.
create or replace function public.saved_collections_limit()
returns trigger
language plpgsql security invoker
set search_path = ''
as $$
begin
  if (select pg_catalog.count(*) from public.saved_collections c
      where c.user_id = new.user_id) >= 100 then
    raise exception 'A user can keep at most 100 saved collections'
      using errcode = '54000', hint = 'saved_collections_limit';
  end if;
  return new;
end;
$$;
revoke all on function public.saved_collections_limit() from public, anon, authenticated;
drop trigger if exists saved_collections_limit on public.saved_collections;
create trigger saved_collections_limit
  before insert on public.saved_collections
  for each row execute function public.saved_collections_limit();

-- A collection that just received a post sorts first. Runs as the caller,
-- so the owner policy and the update(updated_at) grant remain authoritative.
create or replace function public.saved_collection_posts_bump()
returns trigger
language plpgsql security invoker
set search_path = ''
as $$
begin
  update public.saved_collections c
    set updated_at = pg_catalog.now()
    where c.id = new.collection_id and c.user_id = new.user_id;
  return null;
end;
$$;
revoke all on function public.saved_collection_posts_bump() from public, anon, authenticated;
drop trigger if exists saved_collection_posts_bump on public.saved_collection_posts;
create trigger saved_collection_posts_bump
  after insert on public.saved_collection_posts
  for each row execute function public.saved_collection_posts_bump();

-- Private to the owner. Writes also require an active (not banned) account,
-- and a membership requires a post the caller can currently read; the posts
-- subquery runs under the caller's existing post RLS.
alter table public.saved_collections enable row level security;
alter table public.saved_collection_posts enable row level security;
drop policy if exists saved_collections_owner on public.saved_collections;
create policy saved_collections_owner on public.saved_collections
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and public.social_active());
drop policy if exists saved_collection_posts_owner on public.saved_collection_posts;
create policy saved_collection_posts_owner on public.saved_collection_posts
  for all to authenticated
  using (user_id = auth.uid())
  with check (
    user_id = auth.uid() and public.social_active()
    and exists (select 1 from public.posts p where p.id = saved_collection_posts.post_id)
  );

-- Hosted default privileges grant ALL (TRUNCATE included) to API roles.
-- Remove table and column grants, then rebuild the narrow client contract.
revoke all on public.saved_collections, public.saved_collection_posts
  from public, anon, authenticated;
do $$
declare
  t text;
  c record;
begin
  foreach t in array array['saved_collections', 'saved_collection_posts'] loop
    for c in
      select a.attname from pg_attribute a
      where a.attrelid = ('public.' || t)::regclass and a.attnum > 0 and not a.attisdropped
    loop
      execute format(
        'revoke select (%1$I), insert (%1$I), update (%1$I), references (%1$I) on public.%2$I from public, anon, authenticated',
        c.attname, t);
    end loop;
  end loop;
end;
$$;
grant select, delete on public.saved_collections, public.saved_collection_posts to authenticated;
grant insert (user_id, name), update (name, updated_at) on public.saved_collections to authenticated;
grant insert (collection_id, user_id, post_id) on public.saved_collection_posts to authenticated;

comment on table public.saved_collections is
  'Private, named subsets of the owner''s saved posts. Owner-only RLS; at most 100 per user; updated_at is server-set and moves on rename or when a post is added.';
comment on table public.saved_collection_posts is
  'Saved collection membership. Composite foreign keys pin each row to the collection owner and to that owner''s saved_posts row, so unsaving removes the post from every collection.';

-- Fail the whole transaction if the private API boundary is not exactly the
-- reviewed one.
do $$
declare
  t text;
  c record;
  allowed_insert text[];
  allowed_update text[];
begin
  foreach t in array array['saved_collections', 'saved_collection_posts'] loop
    if not exists (
      select 1 from pg_class where oid = ('public.' || t)::regclass and relrowsecurity
    ) then
      raise exception 'Row level security is not enabled on %', t;
    end if;
    if not exists (
      select 1 from pg_policy p
      where p.polrelid = ('public.' || t)::regclass and p.polname = t || '_owner'
        and p.polpermissive and p.polcmd = '*'
        and p.polroles = array[(select oid from pg_roles where rolname = 'authenticated')]
    ) then
      raise exception 'Owner policy is missing on %', t;
    end if;
    -- Restrictive policies could only narrow access; another permissive one
    -- could expose private rows.
    if exists (
      select 1 from pg_policy p
      where p.polrelid = ('public.' || t)::regclass and p.polpermissive
        and p.polname <> t || '_owner'
    ) then
      raise exception 'Unexpected permissive policy on %', t;
    end if;
    if has_table_privilege('anon', 'public.' || t, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_any_column_privilege('anon', 'public.' || t, 'SELECT,INSERT,UPDATE,REFERENCES') then
      raise exception 'Anonymous privileges remain on %', t;
    end if;
    if has_table_privilege('authenticated', 'public.' || t, 'INSERT,UPDATE,TRUNCATE,REFERENCES,TRIGGER')
       or not has_table_privilege('authenticated', 'public.' || t, 'SELECT')
       or not has_table_privilege('authenticated', 'public.' || t, 'DELETE') then
      raise exception 'Signed-in table privileges on % are not the reviewed contract', t;
    end if;
    allowed_insert := case t when 'saved_collections' then array['user_id', 'name']
                      else array['collection_id', 'user_id', 'post_id'] end;
    allowed_update := case t when 'saved_collections' then array['name', 'updated_at']
                      else array[]::text[] end;
    for c in
      select a.attname from pg_attribute a
      where a.attrelid = ('public.' || t)::regclass and a.attnum > 0 and not a.attisdropped
    loop
      if has_column_privilege('authenticated', 'public.' || t, c.attname, 'INSERT')
           is distinct from (c.attname::text = any (allowed_insert))
         or has_column_privilege('authenticated', 'public.' || t, c.attname, 'UPDATE')
           is distinct from (c.attname::text = any (allowed_update))
         or has_column_privilege('authenticated', 'public.' || t, c.attname, 'REFERENCES') then
        raise exception 'Column privilege mismatch on %.%', t, c.attname;
      end if;
    end loop;
  end loop;
  for c in
    select * from (values
      ('saved_collections', 'saved_collections_owner_fkey', 'profiles'),
      ('saved_collection_posts', 'saved_collection_posts_collection_fkey', 'saved_collections'),
      ('saved_collection_posts', 'saved_collection_posts_saved_fkey', 'saved_posts'),
      ('saved_collection_posts', 'saved_collection_posts_post_fkey', 'posts')) as x(t, con, target)
  loop
    if not exists (
      select 1 from pg_constraint k
      where k.conrelid = ('public.' || c.t)::regclass and k.conname = c.con
        and k.contype = 'f' and k.confdeltype = 'c' and k.convalidated
        and k.confrelid = ('public.' || c.target)::regclass
    ) then
      raise exception 'Cascading foreign key % is missing', c.con;
    end if;
  end loop;
  if not exists (
    select 1 from pg_index
    where indexrelid = to_regclass('public.saved_collections_owner_name')
      and indrelid = 'public.saved_collections'::regclass and indisunique and indisvalid
  ) then
    raise exception 'Unique collection name index is missing';
  end if;
  for c in
    select * from (values
      ('saved_collections', 'saved_collections_touch', 'saved_collections_touch()', 19),
      ('saved_collections', 'saved_collections_limit', 'saved_collections_limit()', 7),
      ('saved_collection_posts', 'saved_collection_posts_bump', 'saved_collection_posts_bump()', 5)) as x(t, trg, fn, kind)
  loop
    if not exists (
      select 1 from pg_trigger g
      where g.tgrelid = ('public.' || c.t)::regclass and g.tgname = c.trg
        and g.tgfoid = ('public.' || c.fn)::regprocedure
        and g.tgenabled in ('O', 'A') and g.tgtype = c.kind
    ) then
      raise exception 'Trigger % is missing', c.trg;
    end if;
    if not exists (
      select 1 from pg_proc p
      where p.oid = ('public.' || c.fn)::regprocedure
        and not p.prosecdef and p.proconfig @> array['search_path=""']
    ) or has_function_privilege('anon', 'public.' || c.fn, 'EXECUTE')
      or has_function_privilege('authenticated', 'public.' || c.fn, 'EXECUTE') then
      raise exception 'Trigger helper % is exposed or not pinned', c.fn;
    end if;
  end loop;
end;
$$;

notify pgrst, 'reload schema';
commit;
