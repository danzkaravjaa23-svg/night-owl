-- start_live() names no title, and the hosted live_streams wants one (title is
-- not null, from the time when the old app asked for it): without a default no
-- live can start. A title that is not named is 'Live' now.
-- Only where the column exists and has no default of its own; no row changes.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

do $$ begin
  if exists(select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'live_streams'
               and column_name = 'title' and column_default is null) then
    alter table public.live_streams alter column title set default 'Live';
  end if;
end $$;
commit;
