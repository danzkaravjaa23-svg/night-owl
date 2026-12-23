-- "Яг Одоо": a photo that did not arrive can be asked for once more.
--   * open_instant() writes the view and sends the photo in one step, so an
--     answer lost on a slow connection could never be seen: the same person
--     now gets it again for two minutes after it was first opened;
--   * it still leaves their inbox at once, and everything else in the
--     function is as in 202612090001.
-- Additive: no data is changed, and older builds need nothing.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create or replace function public.open_instant(p_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid();
  row public.instants;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select * into row from public.instants where id = p_id and expires_at > now();
  if not found or not public.social_active() then return null; end if;
  if row.user_id <> me then
    if not public.instant_pair_allowed(row.user_id, me) then return null; end if;
    insert into public.instant_views(instant_id, viewer_id) values (row.id, me)
    on conflict do nothing;
    if not found and not exists(
        select 1 from public.instant_views v
         where v.instant_id = row.id and v.viewer_id = me
           and v.seen_at > now() - interval '2 minutes') then
      return null; -- already opened once
    end if;
  end if;
  return jsonb_build_object(
    'id', row.id,
    'user_id', row.user_id,
    'mime', row.mime,
    'image', translate(encode(row.image, 'base64'), E'\n', ''),
    'created_at', row.created_at,
    'expires_at', row.expires_at);
end $$;
revoke all on function public.open_instant(uuid) from public, anon;
grant execute on function public.open_instant(uuid) to authenticated;

commit;
