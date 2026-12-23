-- One Apple provider token for every running copy of push-dispatch. Apple
-- takes a new one only every 20 minutes and answers 429 to the rest
-- (TooManyProviderTokenUpdates): ten pushes were lost that way on staging in
-- December, five of them calls that never rang. Each copy of the function
-- signed its own; now the first one signs and the others read it here.
-- The signing key stays in the function's secrets; a token is good for an hour.
-- Runs on a live database and can be run again. Before the function. Staging first.
begin;
set local lock_timeout = '5s';

create table if not exists admin_private.push_provider_token (
  one boolean primary key default true check (one),
  key_id text not null,
  jwt text not null,
  issued_at timestamptz not null default now()
);
alter table admin_private.push_provider_token enable row level security;
revoke all on admin_private.push_provider_token from public, anon, authenticated;

-- The token to use now, or null when a new one has to be signed. A new one is
-- offered as p_jwt: the first offer is kept and everybody gets that one.
-- p_refused is a token Apple no longer takes.
create or replace function public.push_provider_token(p_key_id text, p_jwt text default null, p_refused text default null)
returns text language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
begin
  if p_jwt is not null then
    insert into admin_private.push_provider_token as t (key_id, jwt) values (p_key_id, p_jwt)
    on conflict (one) do update set key_id = excluded.key_id, jwt = excluded.jwt, issued_at = now()
     where t.key_id <> excluded.key_id or t.issued_at < now() - interval '50 minutes' or t.jwt = p_refused;
  end if;
  return (select t.jwt from admin_private.push_provider_token t
           where t.key_id = p_key_id and t.issued_at >= now() - interval '50 minutes'
             and t.jwt is distinct from p_refused);
end $$;
revoke all on function public.push_provider_token(text, text, text) from public, anon, authenticated;
grant execute on function public.push_provider_token(text, text, text) to service_role;

notify pgrst, 'reload schema';
commit;
