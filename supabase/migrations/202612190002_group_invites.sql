-- Being put into a group needs the person's yes.
-- Until now the maker of a group could put anybody into it, strangers too.
--   * somebody who follows the maker, or already chats with them by an
--     accepted request, is added at once, as before;
--   * everybody else gets an invitation: a notice, a row in their chat list,
--     and they join only when they say yes;
--   * a declined invitation is closed: the same group cannot ask again, and
--     the maker is still only told that it waits (as with message requests).
-- Older builds: create_group answers as before; adding a stranger straight
-- into group_members is now refused by row security.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create table if not exists public.group_invites (
  group_id uuid not null references public.group_chats(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  invited_by uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'declined')),
  created_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
create index if not exists group_invites_user_idx on public.group_invites(user_id) where status = 'pending';
create index if not exists group_invites_invited_by_idx on public.group_invites(invited_by, created_at desc);
-- Read and written only through the functions below.
alter table public.group_invites enable row level security;
revoke all on public.group_invites from public, anon, authenticated;

-- May p_adder put p_user into a group without asking?
create or replace function public.group_add_is_welcome(p_adder uuid, p_user uuid) returns boolean
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select p_adder = p_user
    or exists(select 1 from public.follows f where f.follower_id = p_user and f.following_id = p_adder)
    or exists(select 1 from public.dm_requests r where r.status = 'accepted'
         and ((r.requester_id = p_adder and r.target_id = p_user)
           or (r.requester_id = p_user and r.target_id = p_adder)));
$$;
revoke all on function public.group_add_is_welcome(uuid, uuid) from public, anon, authenticated;

-- Writes the invitations of one call. At most 40 new ones an hour from one
-- person, so nobody can fill strangers' lists with groups.
create or replace function public.group_invite_put(p_group uuid, p_by uuid, p_users uuid[]) returns integer
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_new integer;
begin
  if p_users is null or cardinality(p_users) = 0 then return 0; end if;
  select count(*) into v_new from unnest(p_users) u
   where not exists(select 1 from public.group_invites i where i.group_id = p_group and i.user_id = u);
  if v_new > 0 and v_new + (select count(*) from public.group_invites i
       where i.invited_by = p_by and i.created_at > now() - interval '1 hour') > 40 then
    raise exception 'Slow down' using errcode = '54000';
  end if;
  insert into public.group_invites(group_id, user_id, invited_by)
    select p_group, u, p_by from (select distinct unnest(p_users) as u) x
    on conflict (group_id, user_id) do nothing;
  return v_new;
end $$;
revoke all on function public.group_invite_put(uuid, uuid, uuid[]) from public, anon, authenticated;

-- One notice a day from the same person; the row in the chat list is there
-- either way.
create or replace function public.create_group_invite_notification() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_name text; v_group text;
begin
  if exists (select 1 from public.notifications where user_id = new.user_id
      and actor_id = new.invited_by and type = 'group_invite'
      and created_at > now() - interval '24 hours') then return new; end if;
  select username into v_name from public.profiles where id = new.invited_by;
  select name into v_group from public.group_chats where id = new.group_id;
  insert into public.notifications (user_id, actor_id, actor_name, type, message)
  values (new.user_id, new.invited_by, v_name, 'group_invite',
          coalesce(v_name, 'Хэн нэгэн') || ' таныг «' || left(coalesce(v_group, 'Групп'), 40) || '» группт урьлаа');
  return new;
end $$;
revoke all on function public.create_group_invite_notification() from public, anon, authenticated;
drop trigger if exists on_group_invite_notify on public.group_invites;
create trigger on_group_invite_notify after insert on public.group_invites
  for each row execute function public.create_group_invite_notification();

-- A block between the two takes the invitation away.
create or replace function public.drop_group_invites_on_block() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  delete from public.group_invites
   where (user_id = new.blocker_id and invited_by = new.blocked_id)
      or (user_id = new.blocked_id and invited_by = new.blocker_id);
  return new;
end $$;
revoke all on function public.drop_group_invites_on_block() from public, anon, authenticated;
drop trigger if exists on_block_drop_group_invites on public.blocks;
create trigger on_block_drop_group_invites after insert on public.blocks
  for each row execute function public.drop_group_invites_on_block();

-- As before, except for the last two statements: only those who welcome it
-- become members now, the others are invited.
create or replace function public.create_group(p_name text, p_member_ids uuid[]) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_group uuid := pg_catalog.gen_random_uuid();
  v_members uuid[];
  v_count integer;
begin
  if v_user is null or auth.role() is distinct from 'authenticated' then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if pg_catalog.current_setting('transaction_isolation') is distinct from 'read committed' then
    raise exception 'create_group requires READ COMMITTED isolation' using errcode='25000';
  end if;
  if p_name is null or pg_catalog.btrim(p_name)='' or p_member_ids is null or
      pg_catalog.array_ndims(p_member_ids)>1 or pg_catalog.array_position(p_member_ids,null::uuid) is not null then
    raise exception 'A name and valid member IDs are required' using errcode='22023';
  end if;
  select pg_catalog.array_agg(m.member_id order by m.member_id) into v_members
    from (select distinct unnest(p_member_ids||array[v_user]) as member_id) m;
  if pg_catalog.cardinality(v_members)<2 then
    raise exception 'Select at least one other member' using errcode='22023';
  end if;
  -- Match ordinary block writes' lock ordering before locking profile rows.
  lock table public.blocks in share mode;
  perform p.id from public.profiles p where p.id=any(v_members) and not coalesce(p.is_banned,false)
    order by p.id for share;
  get diagnostics v_count = row_count;
  if v_count<>pg_catalog.cardinality(v_members) or exists (
      select 1 from public.blocks b where b.blocker_id=any(v_members) and b.blocked_id=any(v_members)) then
    raise exception 'One or more members unavailable' using errcode='42501';
  end if;
  insert into public.group_chats(id,name,created_by,created_at)
    values(v_group,pg_catalog.btrim(p_name),v_user,pg_catalog.now());
  insert into public.group_members(group_id,user_id,joined_at)
    select v_group,m.member_id,pg_catalog.now() from unnest(v_members) m(member_id)
     where public.group_add_is_welcome(v_user,m.member_id);
  perform public.group_invite_put(v_group,v_user,array(
    select m.member_id from unnest(v_members) m(member_id)
     where not public.group_add_is_welcome(v_user,m.member_id)));
  return v_group;
end $$;
revoke all on function public.create_group(text, uuid[]) from public, anon;
grant execute on function public.create_group(text, uuid[]) to authenticated;

-- The maker adds people later: {"added": n, "invited": m}.
create or replace function public.add_group_members(p_group uuid, p_user_ids uuid[]) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  v_user uuid := auth.uid();
  v_ids uuid[]; v_welcome uuid[]; v_count integer; v_invited integer;
begin
  if v_user is null or not public.social_group_member(p_group) or not exists(
      select 1 from public.group_chats g where g.id = p_group and g.created_by = v_user) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_user_ids is null or array_ndims(p_user_ids) > 1 or array_position(p_user_ids, null::uuid) is not null
      or cardinality(p_user_ids) not between 1 and 50 then
    raise exception 'Valid member IDs are required' using errcode = '22023';
  end if;
  lock table public.blocks in share mode;
  select array_agg(x.u order by x.u) into v_ids from (select distinct unnest(p_user_ids) as u) x
   where x.u <> v_user
     and not exists(select 1 from public.group_members m where m.group_id = p_group and m.user_id = x.u);
  if v_ids is null then return jsonb_build_object('added', 0, 'invited', 0); end if;
  perform p.id from public.profiles p where p.id = any(v_ids) and not coalesce(p.is_banned, false)
    order by p.id for share;
  get diagnostics v_count = row_count;
  -- Nobody new may have a block with a member or with another new one.
  if v_count <> cardinality(v_ids) or exists(
      select 1 from public.blocks b
       where (b.blocker_id = any(v_ids) or b.blocked_id = any(v_ids))
         and (b.blocker_id = any(v_ids) or exists(select 1 from public.group_members m
               where m.group_id = p_group and m.user_id = b.blocker_id))
         and (b.blocked_id = any(v_ids) or exists(select 1 from public.group_members m
               where m.group_id = p_group and m.user_id = b.blocked_id))) then
    raise exception 'One or more members unavailable' using errcode = '42501';
  end if;
  select coalesce(array_agg(u), '{}') into v_welcome from unnest(v_ids) u where public.group_add_is_welcome(v_user, u);
  insert into public.group_members(group_id, user_id, joined_at)
    select p_group, u, now() from unnest(v_welcome) u on conflict do nothing;
  -- Somebody who follows the maker by now no longer waits for an answer.
  delete from public.group_invites where group_id = p_group and user_id = any(v_welcome);
  v_invited := public.group_invite_put(p_group, v_user, array(select u from unnest(v_ids) u where u <> all(v_welcome)));
  return jsonb_build_object('added', cardinality(v_welcome), 'invited', v_invited);
end $$;
revoke all on function public.add_group_members(uuid, uuid[]) from public, anon;
grant execute on function public.add_group_members(uuid, uuid[]) to authenticated;

-- Older builds write group_members themselves: that still works for people
-- who welcome it and is refused for everybody else.
create or replace function public.social_group_can_add(p_group uuid, p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.social_group_member(p_group)
    and exists(select 1 from public.group_chats g where g.id=p_group and g.created_by=auth.uid())
    and exists(select 1 from public.profiles p where p.id=p_user and not coalesce(p.is_banned,false))
    and not exists(select 1 from public.group_members m
      where m.group_id=p_group and public.social_pair_blocked(m.user_id,p_user))
    and public.group_add_is_welcome(auth.uid(),p_user);
$$;

-- My open invitations, newest first.
create or replace function public.my_group_invites()
returns table(group_id uuid, group_name text, inviter_id uuid, inviter_username text, inviter_full_name text,
  inviter_avatar_url text, member_count integer, created_at timestamptz)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select i.group_id, g.name, p.id, p.username, p.full_name, p.avatar_url,
         (select count(*) from public.group_members m where m.group_id = i.group_id)::integer, i.created_at
    from public.group_invites i
    join public.group_chats g on g.id = i.group_id
    join public.profiles p on p.id = i.invited_by
   where i.user_id = auth.uid() and i.status = 'pending' and public.social_active()
     and not coalesce(p.is_banned, false) and not public.social_pair_blocked(i.user_id, i.invited_by)
   order by i.created_at desc limit 50;
$$;
revoke all on function public.my_group_invites() from public, anon;
grant execute on function public.my_group_invites() to authenticated;

-- 'joined', 'declined', or 'unavailable' when somebody in the group and I
-- have blocked each other (the invitation is then taken away).
create or replace function public.respond_group_invite(p_group uuid, p_accept boolean) returns text
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_me uuid := auth.uid();
begin
  if v_me is null or not public.social_active() or p_accept is null then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  perform 1 from public.group_invites i
    where i.group_id = p_group and i.user_id = v_me and i.status = 'pending' for update;
  if not found then raise exception 'Invite not found' using errcode = '22023'; end if;
  if not p_accept then
    update public.group_invites set status = 'declined' where group_id = p_group and user_id = v_me;
    return 'declined';
  end if;
  delete from public.group_invites where group_id = p_group and user_id = v_me;
  if exists(select 1 from public.group_members m
      where m.group_id = p_group and public.social_pair_blocked(m.user_id, v_me)) then
    return 'unavailable';
  end if;
  insert into public.group_members(group_id, user_id, joined_at) values (p_group, v_me, now())
    on conflict do nothing;
  return 'joined';
end $$;
revoke all on function public.respond_group_invite(uuid, boolean) from public, anon;
grant execute on function public.respond_group_invite(uuid, boolean) to authenticated;

-- Whom I invited to this group and who has not joined. A declined one is
-- listed too: the one who asked is not told about a no.
create or replace function public.group_invited(p_group uuid)
returns table(user_id uuid, username text, full_name text, avatar_url text)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select p.id, p.username, p.full_name, p.avatar_url
    from public.group_invites i join public.profiles p on p.id = i.user_id
   where i.group_id = p_group and i.invited_by = auth.uid() and public.social_group_member(p_group)
   order by i.created_at;
$$;
revoke all on function public.group_invited(uuid) from public, anon;
grant execute on function public.group_invited(uuid) to authenticated;

commit;
