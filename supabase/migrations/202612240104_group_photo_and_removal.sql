-- 2026-12-24. Safe to run twice.
-- Who made a group can take a person out of it, and give it a picture.
begin;
set local lock_timeout = '5s';

create or replace function public.remove_group_member(p_group uuid, p_user uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if not public.social_active() or p_user is not distinct from auth.uid()
     or not exists(select 1 from public.group_chats g
                    where g.id = p_group and g.created_by = auth.uid() and public.social_group_member(g.id)) then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  delete from public.group_members where group_id = p_group and user_id = p_user;
  -- Or somebody who was asked and has not answered.
  delete from public.group_invites where group_id = p_group and user_id = p_user;
end $$;
revoke all on function public.remove_group_member(uuid, uuid) from public, anon;
grant execute on function public.remove_group_member(uuid, uuid) to authenticated;

-- A file in its maker's folder of the private chat bucket.
alter table public.group_chats add column if not exists photo_path text;
create index if not exists group_chats_photo_idx on public.group_chats(photo_path) where photo_path is not null;

create or replace function public.set_group_photo(p_group uuid, p_path text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if p_path is not null and p_path !~ ('^' || auth.uid()::text || '/[0-9]{1,20}\.(jpg|jpeg|png|webp)$') then
    raise exception 'Invalid photo' using errcode = '22023'; end if;
  update public.group_chats g set photo_path = p_path
   where g.id = p_group and public.social_active() and public.social_group_member(g.id)
     and coalesce(g.created_by, auth.uid()) = auth.uid();
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
end $$;
revoke all on function public.set_group_photo(uuid, text) from public, anon;
grant execute on function public.set_group_photo(uuid, text) to authenticated;

-- Members see it; it is in no message, so the rule of the chats' files
-- (chat_media_readable) does not know it.
create or replace function public.group_photo_readable(p_name text)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select exists(select 1 from public.group_chats g
                 where g.photo_path = p_name and public.social_group_member(g.id));
$$;
revoke all on function public.group_photo_readable(text) from public, anon;
grant execute on function public.group_photo_readable(text) to authenticated;
drop policy if exists group_photo_read on storage.objects;
create policy group_photo_read on storage.objects for select to authenticated
  using (bucket_id = 'chat' and public.group_photo_readable(name));

notify pgrst, 'reload schema';
commit;
