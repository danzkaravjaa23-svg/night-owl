-- Unsend (Instagram-style): the sender removes their own direct message for
-- both sides. Clients have no delete privilege on messages; this is the only
-- path. Reports keep their own captured copy of reported content.
create or replace function public.unsend_message(p_message uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  delete from public.messages where id = p_message and sender_id = me;
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
end $$;
revoke all on function public.unsend_message(uuid) from public, anon;
grant execute on function public.unsend_message(uuid) to authenticated;
