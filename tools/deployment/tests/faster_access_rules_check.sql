-- Proves on a real database that 202612230002_faster_access_rules.sql changes
-- no answer: every account and a signed-out visitor read every table and every
-- file before and after it, and the two versions of social_media_readable()
-- are asked about every file. Everything is rolled back.
-- Put the body of the migration (without begin/commit/notify) in place of the
-- line below that says MIGRATION, then run it as one script.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '110s';
create temp table res(phase text, u text, tbl text, h text) on commit drop;
create temp table tb on commit drop as select tablename t from pg_tables where schemaname = 'public';
create temp table us on commit drop as select id::text u from public.profiles union all select null;
grant all on res, tb, us to anon, authenticated;
do $old$ begin
  execute replace(pg_get_functiondef('public.social_media_readable(text,text)'::regprocedure),
    'FUNCTION public.social_media_readable', 'FUNCTION account_private.old_readable');
end $old$;
create function pg_temp.act_as(who text) returns void language sql as $$
  select set_config('request.jwt.claims', case when who is null then '{"role":"anon"}'
           else json_build_object('sub', who, 'role', 'authenticated')::text end, true),
         set_config('role', case when who is null then 'anon' else 'authenticated' end, true);
$$;
create function pg_temp.snap(ph text) returns void language plpgsql as $$
declare r record; t record; h text;
begin
  for r in select * from us loop
    perform pg_temp.act_as(r.u);
    for t in select * from tb loop
      begin
        execute format('select count(*) || ''-'' || md5(coalesce(string_agg(x::text, '','' order by x::text), '''')) from public.%I x', t.t) into h;
      exception when insufficient_privilege then h := 'denied';
      end;
      insert into res values (ph, coalesce(r.u, 'anon'), t.t, h);
    end loop;
    select count(*) || '-' || md5(coalesce(string_agg(bucket_id || '/' || name, ',' order by bucket_id, name), ''))
      into h from storage.objects;
    insert into res values (ph, coalesce(r.u, 'anon'), 'storage.objects', h);
    perform set_config('role', 'postgres', true);
  end loop;
end $$;
select pg_temp.snap('old');
-- MIGRATION
select pg_temp.snap('new');
create temp table fn(asked int, different int, readable int) on commit drop;
do $$
declare r record; o record; a boolean; b boolean; n int := 0; bad int := 0; yes int := 0;
begin
  create temp table names on commit drop as
    select b.b, x.nm from unnest(array['posts','stories','avatars','venues','chat']) b(b),
      (select name nm from storage.objects union select unnest(array['', 'x', 'a/b.jpg', 'no uuid/нэр.jpg',
        'ABCDEF00-0000-0000-0000-000000000000/1.jpg'])) x;
  for r in select * from us loop
    perform set_config('request.jwt.claims', case when r.u is null then '{"role":"anon"}'
      else json_build_object('sub', r.u, 'role', 'authenticated')::text end, true);
    for o in select * from names loop
      a := coalesce(account_private.old_readable(o.b, o.nm), false);
      b := coalesce(public.social_media_readable(o.b, o.nm), false);
      n := n + 1; bad := bad + (a <> b)::int; yes := yes + b::int;
    end loop;
  end loop;
  insert into fn values (n, bad, yes);
end $$;
select '$MARK$' || json_build_object(
  'compared', (select count(*) from res where phase = 'old'),
  'rows_read', (select sum(split_part(h, '-', 1)::int) from res where phase = 'new' and h <> 'denied'),
  'differ', (select json_agg(o.tbl || ': ' || o.h || ' -> ' || n.h) from res o join res n using (u, tbl)
              where o.phase = 'old' and n.phase = 'new' and o.h is distinct from n.h),
  'function', (select row_to_json(fn) from fn))::text as r;
