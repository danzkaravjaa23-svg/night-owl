-- Pin up to three of your own posts to the top of your profile grid
-- (Instagram-style). Visibility of the posts themselves is unchanged: the
-- client still loads post rows under the normal post rules; this only stores
-- which ids come first.
create table if not exists public.post_pins (
  post_id uuid primary key references public.posts(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  pinned_at timestamptz not null default now()
);
create index if not exists post_pins_user_idx on public.post_pins(user_id, pinned_at desc);
alter table public.post_pins enable row level security;
revoke all on public.post_pins from public, anon, authenticated;

create or replace function public.set_post_pin(p_post uuid, p_pinned boolean)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if not exists(select 1 from public.posts where id = p_post and user_id = me) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if not coalesce(p_pinned, false) then
    delete from public.post_pins where post_id = p_post and user_id = me;
    return;
  end if;
  perform 1 from public.profiles where id = me for update;
  if (select count(*) from public.post_pins where user_id = me and post_id <> p_post) >= 3 then
    raise exception 'Pin limit' using errcode = '54000';
  end if;
  insert into public.post_pins(post_id, user_id) values (p_post, me)
  on conflict (post_id) do update set pinned_at = now();
end $$;
revoke all on function public.set_post_pin(uuid, boolean) from public, anon;
grant execute on function public.set_post_pin(uuid, boolean) to authenticated;

create or replace function public.pinned_post_ids(p_user uuid)
returns setof uuid language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select post_id from public.post_pins where user_id = p_user order by pinned_at desc limit 3;
$$;
revoke all on function public.pinned_post_ids(uuid) from public;
grant execute on function public.pinned_post_ids(uuid) to anon, authenticated;
