-- The second step of a sign-in (the code of an authenticator app). Whoever has
-- switched it on has admin rights only in a sign-in that passed it: a stolen
-- password alone opens nothing. Without it nothing changes.
--   * the factors and the level of a sign-in ("aal" in its token) are those of
--     Supabase Auth; the app asks for the code right after signing in;
--   * every admin rule of the server goes through is_admin().
-- A lost phone: another phone added before, or the owner removes the factor in
-- the dashboard (Authentication > Users > the person > Remove MFA factors).
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create or replace function account_private.second_step_passed()
returns boolean language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
      or not exists(select 1 from auth.mfa_factors f
                     where f.user_id = auth.uid() and f.status = 'verified');
$$;
revoke all on function account_private.second_step_passed() from public, anon, authenticated;

create or replace function public.is_admin()
returns boolean language sql stable security definer
set search_path = pg_catalog, public, pg_temp as $$
  select public.social_active()
     and exists(select 1 from public.profiles
                 where id = auth.uid() and is_admin is true and is_banned is not true)
     and account_private.second_step_passed();
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

notify pgrst, 'reload schema';
commit;
