-- READ ONLY. Run after 202611290001_saved_collections.sql. Catalog checks only;
-- no user rows are read. Prints PASS, or stops at the first FAIL message.
begin read only;
do $$
declare
  t text;
  r text;
  c record;
  allowed_insert text[];
  allowed_update text[];
begin
  foreach t in array array['saved_collections', 'saved_collection_posts'] loop
    if to_regclass('public.' || t) is null then
      raise exception 'FAIL: public.% is missing; run 202611290001_saved_collections.sql', t;
    end if;
    if not exists (select 1 from pg_class where oid = to_regclass('public.' || t) and relrowsecurity) then
      raise exception 'FAIL: row level security is off on %', t;
    end if;
    if not exists (
      select 1 from pg_policy p
      where p.polrelid = to_regclass('public.' || t) and p.polname = t || '_owner'
        and p.polpermissive and p.polcmd = '*'
        and p.polroles = array[(select oid from pg_roles where rolname = 'authenticated')]
        and pg_get_expr(p.polqual, p.polrelid) ~ '^\(user_id = (auth\.)?uid\(\)\)$'
        and pg_get_expr(p.polwithcheck, p.polrelid) like '%social_active()%'
    ) then
      raise exception 'FAIL: owner-only policy %_owner is missing or changed', t;
    end if;
    if exists (
      select 1 from pg_policy p
      where p.polrelid = to_regclass('public.' || t) and p.polpermissive
        and p.polname <> t || '_owner'
    ) then
      raise exception 'FAIL: another permissive policy can expose %', t;
    end if;
    if has_table_privilege('anon', 'public.' || t, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_any_column_privilege('anon', 'public.' || t, 'SELECT,INSERT,UPDATE,REFERENCES') then
      raise exception 'FAIL: anonymous access remains on %', t;
    end if;
    if has_table_privilege('authenticated', 'public.' || t, 'INSERT,UPDATE,TRUNCATE,REFERENCES,TRIGGER')
       or not has_table_privilege('authenticated', 'public.' || t, 'SELECT')
       or not has_table_privilege('authenticated', 'public.' || t, 'DELETE') then
      raise exception 'FAIL: signed-in table grants on % differ from select, delete and column writes', t;
    end if;
    allowed_insert := case t when 'saved_collections' then array['user_id', 'name']
                      else array['collection_id', 'user_id', 'post_id'] end;
    allowed_update := case t when 'saved_collections' then array['name', 'updated_at']
                      else array[]::text[] end;
    for c in
      select a.attname from pg_attribute a
      where a.attrelid = to_regclass('public.' || t) and a.attnum > 0 and not a.attisdropped
    loop
      if has_column_privilege('authenticated', 'public.' || t, c.attname, 'INSERT')
           is distinct from (c.attname::text = any (allowed_insert))
         or has_column_privilege('authenticated', 'public.' || t, c.attname, 'UPDATE')
           is distinct from (c.attname::text = any (allowed_update))
         or has_column_privilege('authenticated', 'public.' || t, c.attname, 'REFERENCES') then
        raise exception 'FAIL: column grant mismatch on %.%', t, c.attname;
      end if;
    end loop;
  end loop;
  for c in
    select * from (values
      ('saved_collections', 'saved_collections_pkey', 'p', null),
      ('saved_collections', 'saved_collections_id_owner_key', 'u', null),
      ('saved_collections', 'saved_collections_name_check', 'c', null),
      ('saved_collections', 'saved_collections_owner_fkey', 'f', 'profiles'),
      ('saved_collection_posts', 'saved_collection_posts_pkey', 'p', null),
      ('saved_collection_posts', 'saved_collection_posts_collection_fkey', 'f', 'saved_collections'),
      ('saved_collection_posts', 'saved_collection_posts_saved_fkey', 'f', 'saved_posts'),
      ('saved_collection_posts', 'saved_collection_posts_post_fkey', 'f', 'posts')) as x(t, con, kind, target)
  loop
    if not exists (
      select 1 from pg_constraint k
      where k.conrelid = to_regclass('public.' || c.t) and k.conname = c.con
        and k.contype = c.kind::"char" and k.convalidated
        and (c.target is null or (k.confdeltype = 'c'
          and k.confrelid = to_regclass('public.' || c.target)))
    ) then
      raise exception 'FAIL: constraint % is missing or does not cascade', c.con;
    end if;
  end loop;
  for c in
    select * from (values
      ('saved_collections_owner_recent', 'saved_collections', false),
      ('saved_collections_owner_name', 'saved_collections', true),
      ('saved_collection_posts_recent', 'saved_collection_posts', false),
      ('saved_collection_posts_saved', 'saved_collection_posts', false)) as x(idx, t, uniq)
  loop
    if not exists (
      select 1 from pg_index i
      where i.indexrelid = to_regclass('public.' || c.idx)
        and i.indrelid = to_regclass('public.' || c.t)
        and i.indisvalid and i.indisunique = c.uniq
    ) then
      raise exception 'FAIL: index % is missing or invalid', c.idx;
    end if;
  end loop;
  for c in
    select * from (values
      ('saved_collections', 'saved_collections_touch', 'saved_collections_touch()', 19),
      ('saved_collections', 'saved_collections_limit', 'saved_collections_limit()', 7),
      ('saved_collection_posts', 'saved_collection_posts_bump', 'saved_collection_posts_bump()', 5)) as x(t, trg, fn, kind)
  loop
    if to_regprocedure('public.' || c.fn) is null or not exists (
      select 1 from pg_trigger g
      where g.tgrelid = to_regclass('public.' || c.t) and g.tgname = c.trg
        and g.tgfoid = to_regprocedure('public.' || c.fn)
        and g.tgenabled in ('O', 'A') and g.tgtype = c.kind
    ) then
      raise exception 'FAIL: trigger % is missing or disabled', c.trg;
    end if;
    if not exists (
      select 1 from pg_proc p
      where p.oid = to_regprocedure('public.' || c.fn)
        and not p.prosecdef and p.proconfig @> array['search_path=""']
    ) or has_function_privilege('anon', 'public.' || c.fn, 'EXECUTE')
      or has_function_privilege('authenticated', 'public.' || c.fn, 'EXECUTE') then
      raise exception 'FAIL: trigger helper % is exposed or its search_path is not pinned', c.fn;
    end if;
  end loop;
  -- Repository invariant since 202611030004: no API role may TRUNCATE any
  -- public table (RLS does not cover TRUNCATE).
  foreach r in array array['anon', 'authenticated'] loop
    if exists (
      select 1 from pg_class cls join pg_namespace n on n.oid = cls.relnamespace
      where n.nspname = 'public' and cls.relkind in ('r', 'p')
        and has_table_privilege(r, cls.oid, 'TRUNCATE')
    ) then
      raise exception 'FAIL: a public table still allows TRUNCATE for %', r;
    end if;
  end loop;
end;
$$;
select 'PASS: saved collections tables, owner-only RLS, grants, keys and triggers' as result;
commit;
