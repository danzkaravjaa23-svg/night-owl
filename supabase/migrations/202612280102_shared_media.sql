-- One address of a picture for everyone who may see it. Until now every viewer
-- got a signed address of their own, so the CDN fetched the same picture anew
-- for each of them (measured on staging: 0.3 s and the dear traffic, against
-- 0.06 s and the cheap one for an address asked for a second time).
--   * shared_media() gives an address only after the check the file itself has
--     (social_media_readable), so nobody sees more than before;
--   * an address lives an hour instead of five minutes. Closed accounts,
--     stories and chats therefore keep addresses made for one viewer;
--   * a picture without a shared address is noted, and the Edge Function
--     shared-media makes one. Meanwhile the app signs its own, as before.
-- Runs on a live database and can be run again. Staging first; the function
-- shared-media has to be there before anyone gains from it.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create table if not exists account_private.shared_media(
  bucket text not null,
  name text not null,
  address text,            -- null: there is no such file
  expires_at timestamptz,
  asked_at timestamptz,    -- waits for the function since then
  primary key (bucket, name));
alter table account_private.shared_media enable row level security;
revoke all on account_private.shared_media from public, anon, authenticated;
create index if not exists shared_media_asked on account_private.shared_media(asked_at) where asked_at is not null;

-- The app holds an address for five minutes, so one with less than six left
-- counts as gone.
create or replace function public.shared_media(p_bucket text, p_names text[])
returns table(name text, address text) language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
#variable_conflict use_column
declare
  seen text[];
  hook text;
begin
  if auth.uid() is null or p_bucket is null or p_bucket not in ('posts', 'avatars', 'venues') then return; end if;
  select array_agg(q.n) into seen
    from (select distinct n from unnest(p_names[1:100]) n) q
   where not exists(select 1 from public.profiles p
                     where p.is_private and p.id::text = split_part(q.n, '/', 1))
     and (public.social_media_readable(p_bucket, q.n)
          or (p_bucket = 'posts' and right(q.n, 10) = '.thumb.jpg'
              and public.social_media_readable(p_bucket, left(q.n, -10))));
  if seen is null then return; end if;

  insert into account_private.shared_media as m(bucket, name, asked_at)
  select p_bucket, n, now() from unnest(seen) n
   where not exists(select 1 from account_private.shared_media k
                     where k.bucket = p_bucket and k.name = n
                       and (k.expires_at > now() + interval '6 minutes'
                            or k.asked_at > now() - interval '1 minute'))
  on conflict (bucket, name) do update set asked_at = excluded.asked_at;
  if found then
    begin
      select regexp_replace(c.dispatch_url, '[^/]+$', 'shared-media') into hook
        from admin_private.push_config c where c.singleton;
      if hook is not null then
        perform net.http_post(url := hook, body := '{}'::jsonb,
          headers := jsonb_build_object('Content-Type', 'application/json'),
          timeout_milliseconds := 10000);
      end if;
    exception when others then null; -- pictures must open without it
    end;
  end if;

  return query select m.name, m.address from account_private.shared_media m
    where m.bucket = p_bucket and m.name = any(seen) and m.address is not null
      and m.expires_at > now() + interval '6 minutes';
end $$;
revoke all on function public.shared_media(text, text[]) from public, anon;
grant execute on function public.shared_media(text, text[]) to authenticated;

-- For the function only: what waits, and what it made of it.
create or replace function public.shared_media_wanted()
returns table(bucket text, name text) language sql security definer
set search_path = pg_catalog, pg_temp as $$
  delete from account_private.shared_media where asked_at is null and expires_at < now();
  select bucket, name from account_private.shared_media
   where asked_at is not null order by asked_at limit 500;
$$;

create or replace function public.shared_media_made(p_bucket text, p_made jsonb, p_expires timestamptz)
returns void language sql security definer
set search_path = pg_catalog, pg_temp as $$
  update account_private.shared_media m
     set address = made.value, expires_at = p_expires, asked_at = null
    from jsonb_each_text(p_made) made
   where m.bucket = p_bucket and m.name = made.key;
$$;
revoke all on function public.shared_media_wanted() from public, anon, authenticated;
revoke all on function public.shared_media_made(text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function public.shared_media_wanted() to service_role;
grant execute on function public.shared_media_made(text, jsonb, timestamptz) to service_role;

notify pgrst, 'reload schema';
commit;
