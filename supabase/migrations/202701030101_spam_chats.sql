-- 2027-01-03, asked for in the testers' group. Safe to run twice.
-- A chat with a person or a group can be put among the spam: it leaves the
-- list, its messages still arrive there without a notice, and no number
-- counts them. The other side is never told. Calls still ring, as in a muted
-- chat; who should not call either is blocked.
begin;
set local lock_timeout = '5s';

alter table public.dm_chat_state add column if not exists spam_at timestamptz;
alter table public.group_chat_state add column if not exists spam_at timestamptz;

-- Spam is muted too, so that everything that keeps a muted chat quiet keeps
-- this one quiet as well. Taken back, the chat is as any other.
create or replace function public.spam_chat(p_partner uuid, p_spam boolean default true)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); on_ boolean := coalesce(p_spam, true);
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  if p_partner is null or p_partner = me then raise exception 'Invalid chat' using errcode = '22023'; end if;
  insert into public.dm_chat_state(user_id, partner_id) values (me, p_partner) on conflict do nothing;
  update public.dm_chat_state set
    spam_at = case when on_ then coalesce(spam_at, now()) end,
    muted_at = case when on_ then coalesce(muted_at, now()) end,
    pinned_at = case when on_ then null else pinned_at end,
    archived_at = null
  where user_id = me and partner_id = p_partner;
end $$;
revoke all on function public.spam_chat(uuid, boolean) from public, anon;
grant execute on function public.spam_chat(uuid, boolean) to authenticated;

create or replace function public.spam_group(p_group uuid, p_spam boolean default true)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare at_ timestamptz := case when coalesce(p_spam, true) then now() end;
begin
  if not public.social_group_member(p_group) then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  insert into public.group_chat_state(group_id, user_id, muted_at, spam_at)
  values (p_group, auth.uid(), at_, at_)
  on conflict (group_id, user_id) do update set muted_at = excluded.muted_at, spam_at = excluded.spam_at;
end $$;
revoke all on function public.spam_group(uuid, boolean) from public, anon;
grant execute on function public.spam_group(uuid, boolean) to authenticated;

-- As in 202612120003 plus spam_at (older builds read the columns they know).
drop function if exists public.my_chat_state();
create function public.my_chat_state()
returns table(partner_id uuid, pinned_at timestamptz, hidden_at timestamptz,
              archived_at timestamptz, muted_at timestamptz, spam_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select s.partner_id, s.pinned_at, s.hidden_at, s.archived_at, s.muted_at, s.spam_at
    from public.dm_chat_state s
   where s.user_id = auth.uid()
     and (s.pinned_at is not null or s.hidden_at is not null or s.archived_at is not null
          or s.muted_at is not null or s.spam_at is not null);
$$;
revoke all on function public.my_chat_state() from public, anon;
grant execute on function public.my_chat_state() to authenticated;

-- The two counts leave spam out, and a name written with @ does not reach a
-- phone from there. The functions were changed in place before: so are they now.
do $patch$
declare
  v_target record; v_def text;
  v_seen constant text := '(s.hidden_at is null or m.created_at > s.hidden_at)';
begin
  for v_target in
    select * from (values
      ('public.unread_dm_count()'::regprocedure, v_seen, v_seen || ' and s.spam_at is null'),
      ('public.push_badge_count(uuid)'::regprocedure, v_seen, v_seen || ' and s.spam_at is null'),
      ('public.push_claim_group(uuid)'::regprocedure, 'and m.user_id <> actor', 'and m.user_id <> actor and s.spam_at is null')
    ) as t(fn, was, becomes)
  loop
    v_def := pg_get_functiondef(v_target.fn);
    continue when strpos(v_def, 's.spam_at is null') > 0; -- done already
    if length(v_def) - length(replace(v_def, v_target.was, '')) <> length(v_target.was) then
      raise exception 'unexpected text of %', v_target.fn; end if;
    execute replace(v_def, v_target.was, v_target.becomes);
  end loop;
end
$patch$;

notify pgrst, 'reload schema';
commit;
