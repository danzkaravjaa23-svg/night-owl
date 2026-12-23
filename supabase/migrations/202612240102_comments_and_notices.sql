-- 2026-12-24. Safe to run twice.
-- A post's author closes its comments or keeps one on top; a comment can be
-- corrected for a while; push notices are switched off by their kind.
begin;
set local lock_timeout = '5s';

-- ── A post's comments ──
-- pinned_comment has no foreign key: a second link between the two tables
-- would make "comments of a post" ambiguous for PostgREST. An id that is gone
-- pins nothing.
alter table public.posts
  add column if not exists comments_off boolean not null default false,
  add column if not exists pinned_comment uuid;
alter table public.comments add column if not exists edited_at timestamptz;

drop policy if exists social_comments_write on public.comments;
create policy social_comments_write on public.comments as restrictive for insert to authenticated
  with check ((select public.social_active())
              and exists(select 1 from public.posts p where p.id = post_id and not p.comments_off));

-- As edit_chat_message: my own words, for 15 minutes. The content guard on
-- the table screens the new words as it did the first.
create or replace function public.edit_comment(p_comment uuid, p_body text)
returns text language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v_body text := btrim(coalesce(p_body, '')); c public.comments%rowtype;
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  select * into c from public.comments where id = p_comment and user_id = me for update;
  if not found then raise exception 'Not allowed' using errcode = '42501'; end if;
  if c.created_at < now() - interval '15 minutes' then
    raise exception 'Edit window closed' using errcode = '22023'; end if;
  if char_length(v_body) not between 1 and 500 then
    raise exception 'Invalid comment' using errcode = '22023'; end if;
  if v_body <> c.body then
    update public.comments set body = v_body, edited_at = now() where id = p_comment
      returning * into c;
  end if;
  return c.moderation_status;
end $$;
revoke all on function public.edit_comment(uuid, text) from public, anon;
grant execute on function public.edit_comment(uuid, text) to authenticated;

-- ── Push notices by kind ──
-- What a person does not want on the phone. The notice still stands in the
-- app; calls and Night Owl's own notices are not among them.
create table if not exists public.notice_settings (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  off text[] not null default '{}' check (off <@ array[
    'like', 'comment', 'mention', 'follow', 'follow_request', 'live', 'message', 'group'])
);
alter table public.notice_settings enable row level security;
revoke all on public.notice_settings from public, anon, authenticated;
grant select, insert, update on public.notice_settings to authenticated;
drop policy if exists own_notice_settings on public.notice_settings;
create policy own_notice_settings on public.notice_settings for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

do $do$
declare v_def text; v_old text;
begin
  v_def := pg_get_functiondef('public.push_claim(text,uuid)'::regprocedure);
  if position('notice_settings' in v_def) = 0 then
    v_old := $x$if skip is not null then$x$;
    if array_length(string_to_array(v_def, v_old), 1) <> 2 then
      raise exception 'push_claim is not as expected'; end if;
    execute replace(v_def, v_old, $x$if skip is null and exists(select 1 from public.notice_settings s
      where s.user_id = recipient and coalesce(kind_type, p_kind) = any(s.off)) then skip := 'switched_off'; end if;
  $x$ || v_old);
  end if;
  v_def := pg_get_functiondef('public.push_claim_group(uuid)'::regprocedure);
  if position('notice_settings' in v_def) = 0 then
    v_old := $x$and m.user_id <> actor$x$;
    if array_length(string_to_array(v_def, v_old), 1) <> 2 then
      raise exception 'push_claim_group is not as expected'; end if;
    execute replace(v_def, v_old, v_old || $x$
             and not exists(select 1 from public.notice_settings n where n.user_id = m.user_id and 'group' = any(n.off))$x$);
  end if;
end $do$;

notify pgrst, 'reload schema';
commit;
