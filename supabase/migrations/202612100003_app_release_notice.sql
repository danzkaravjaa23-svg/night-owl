-- "A newer build is available" notice. The app compares its own build number
-- with latest_build and offers to open url (TestFlight during the beta, the
-- App Store page later). Rows are edited by the project owner in SQL only;
-- clients can read, never write. The TestFlight join link is never stored
-- here: itms-beta:// just opens the TestFlight app.
create table if not exists public.app_release (
  platform text primary key check (platform in ('ios', 'android')),
  latest_build integer not null check (latest_build between 1 and 999999),
  url text not null check (url ~ '^(https://[A-Za-z0-9./?=&_%-]{4,250}|itms-beta://)$'),
  updated_at timestamptz not null default now()
);
alter table public.app_release enable row level security;
revoke all on public.app_release from public, anon, authenticated;
grant select on public.app_release to authenticated;
drop policy if exists app_release_read on public.app_release;
create policy app_release_read on public.app_release for select to authenticated using (true);
insert into public.app_release(platform, latest_build, url) values ('ios', 11, 'itms-beta://')
on conflict (platform) do nothing;
