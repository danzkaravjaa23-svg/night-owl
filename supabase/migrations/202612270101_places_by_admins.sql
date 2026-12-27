-- Only an admin puts a new place on the map (a wish of the testers' group,
-- 2026-12-26). Until now anybody could add one as its owner. Whoever has a
-- place already goes on editing it: the rule for updates stays as it is.
-- Staging first; production with the other staging migrations.
begin;
set local lock_timeout = '5s';
drop policy if exists "Venue owner insert" on public.venues;
drop policy if exists "Venue admin insert" on public.venues;
create policy "Venue admin insert" on public.venues for insert to authenticated
  with check ((select public.is_admin()));
do $$ begin
  -- Rules that allow are added to each other: another one would undo this.
  if (select count(*) from pg_policies where schemaname = 'public' and tablename = 'venues'
       and permissive = 'PERMISSIVE' and cmd in ('INSERT', 'ALL')) <> 1 then
    raise exception 'Another rule lets people add places'; end if;
end $$;
commit;
