-- Instagram "Show in main profile grid": the owner can keep a video only in
-- the Reels tab. The post itself and its visibility rules are unchanged; this
-- only records which of the owner's posts skip the main grid.
create table if not exists public.post_grid_hidden (
  post_id uuid primary key references public.posts(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists post_grid_hidden_user_idx on public.post_grid_hidden(user_id);
alter table public.post_grid_hidden enable row level security;
revoke all on public.post_grid_hidden from public, anon, authenticated;

create or replace function public.set_post_grid_hidden(p_post uuid, p_hidden boolean)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if not exists(select 1 from public.posts where id = p_post and user_id = me) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if coalesce(p_hidden, false) then
    insert into public.post_grid_hidden(post_id, user_id) values (p_post, me)
    on conflict (post_id) do nothing;
  else
    delete from public.post_grid_hidden where post_id = p_post and user_id = me;
  end if;
end $$;
revoke all on function public.set_post_grid_hidden(uuid, boolean) from public, anon;
grant execute on function public.set_post_grid_hidden(uuid, boolean) to authenticated;

create or replace function public.grid_hidden_post_ids(p_user uuid)
returns setof uuid language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select post_id from public.post_grid_hidden where user_id = p_user limit 500;
$$;
revoke all on function public.grid_hidden_post_ids(uuid) from public;
grant execute on function public.grid_hidden_post_ids(uuid) to anon, authenticated;
