-- "Өд" (feathers): the points people collect in Night Owl.
--   * a friend who names you when joining and then keeps using the app;
--   * being at a partner place (a code on the staff's phone, new every minute);
--   * a story or post from that place on the same night.
-- A feather is not money and cannot be spent yet. Everything is decided here,
-- on the server: the app can only ask. Tables are closed to the app.
-- Staging first; production with the other staging migrations.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ── The rules, changed without a new build ──
create table if not exists public.feather_rules (
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default true,
  invite_amount integer not null default 1000 check (invite_amount between 0 and 100000),
  visit_amount integer not null default 500 check (visit_amount between 0 and 100000),
  content_amount integer not null default 200 check (content_amount between 0 and 100000),
  -- A friend counts after using the app on this many different days...
  friend_days integer not null default 3 check (friend_days between 1 and 30),
  -- ...within this many days after naming who invited them.
  friend_window integer not null default 30 check (friend_window between 1 and 90),
  -- A new account can name who invited it for this many days.
  claim_days integer not null default 14 check (claim_days between 1 and 60),
  invites_per_month integer not null default 10 check (invites_per_month between 0 and 1000),
  -- Feathers wait this long before they count, so fakes can be taken back.
  hold_days integer not null default 14 check (hold_days between 0 and 90),
  -- No more than this many feathers for everybody together in one month.
  month_budget integer not null default 1000000 check (month_budget between 0 and 1000000000),
  updated_at timestamptz not null default now()
);
insert into public.feather_rules(singleton) values (true) on conflict do nothing;

-- ── Who invited whom: once per friend ──
create table if not exists public.feather_invites (
  id uuid primary key default gen_random_uuid(),
  inviter_id uuid not null references public.profiles(id) on delete cascade,
  friend_id uuid not null unique references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  rewarded_at timestamptz,
  check (inviter_id <> friend_id)
);
create index if not exists feather_invites_inviter_idx on public.feather_invites(inviter_id, created_at desc);

-- The days a friend used the app; kept only until the invite is settled.
create table if not exists public.feather_days (
  user_id uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  primary key (user_id, day)
);

-- ── Partner places and the staff who can show the code ──
create table if not exists public.feather_venues (
  venue_ref text primary key references public.venue_catalog(ref) on delete cascade,
  secret uuid not null default gen_random_uuid(),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.feather_staff (
  venue_ref text not null references public.feather_venues(venue_ref) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (venue_ref, user_id)
);
create index if not exists feather_staff_user_idx on public.feather_staff(user_id);
create table if not exists public.feather_tries (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  tried_at timestamptz not null default now()
);
create index if not exists feather_tries_user_idx on public.feather_tries(user_id, tried_at);

-- ── The book: every feather is one line, nothing is overwritten ──
create table if not exists public.feather_entries (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('invite', 'visit', 'content')),
  amount integer not null check (amount > 0),
  -- What it was for: the invite, or the night. Counted once.
  ref text not null,
  venue_ref text references public.venue_catalog(ref) on delete set null,
  source text,
  day date not null,
  created_at timestamptz not null default now(),
  available_at timestamptz not null,
  voided_at timestamptz,
  void_reason text
);
create unique index if not exists feather_entries_once
  on public.feather_entries(user_id, kind, ref) where voided_at is null;
create index if not exists feather_entries_user_idx on public.feather_entries(user_id, created_at desc);
create index if not exists feather_entries_day_idx on public.feather_entries(day) where voided_at is null;
create index if not exists feather_entries_source_idx on public.feather_entries(source) where source is not null;

alter table public.feather_rules enable row level security;
alter table public.feather_invites enable row level security;
alter table public.feather_days enable row level security;
alter table public.feather_venues enable row level security;
alter table public.feather_staff enable row level security;
alter table public.feather_tries enable row level security;
alter table public.feather_entries enable row level security;
revoke all on public.feather_rules, public.feather_invites, public.feather_days, public.feather_venues,
  public.feather_staff, public.feather_tries, public.feather_entries from public, anon, authenticated;

-- ── Helpers ──
-- A night out belongs to one day: it ends at six in the morning in Ulaanbaatar.
create or replace function public.feather_night() returns date
language sql stable set search_path = pg_catalog, pg_temp as $$
  select ((now() at time zone 'Asia/Ulaanbaatar') - interval '6 hours')::date;
$$;

create or replace function public.feather_code(p_secret uuid, p_step bigint) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select lpad(((((get_byte(h, 0) & 127) << 24) + (get_byte(h, 1) << 16) + (get_byte(h, 2) << 8) + get_byte(h, 3))
               % 1000000)::text, 6, '0')
    from (select sha256(convert_to(p_secret::text || ':' || p_step::text, 'UTF8')) as h) x;
$$;

create or replace function public.feather_venue_name(p_ref text) returns text
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select coalesce(v.name, c.name) from public.venue_catalog c
    left join public.venues v on v.id = c.venue_id where c.ref = p_ref;
$$;

-- The one way feathers are given. Returns how many; 0 when not this time.
create or replace function public.feather_award(
  p_user uuid, p_kind text, p_ref text, p_venue text default null, p_source text default null)
returns integer language plpgsql security definer
set search_path = pg_catalog, public, pg_temp as $$
declare r public.feather_rules%rowtype; v_amount integer; v_day date := public.feather_night();
        v_month date := date_trunc('month', public.feather_night())::date; v_spent bigint;
begin
  select * into r from public.feather_rules where singleton;
  if not found or not r.enabled then return 0; end if;
  v_amount := case p_kind when 'invite' then r.invite_amount when 'visit' then r.visit_amount
                          when 'content' then r.content_amount else 0 end;
  if v_amount <= 0 or exists(select 1 from public.profiles where id = p_user and coalesce(is_banned, false)) then
    return 0; end if;
  -- One at a time, so that nobody slips past a limit.
  perform pg_advisory_xact_lock(7305126018);
  select coalesce(sum(amount), 0) into v_spent from public.feather_entries
   where voided_at is null and day >= v_month;
  if v_spent + v_amount > r.month_budget then return 0; end if;
  if p_kind = 'invite' and (select count(*) from public.feather_entries
       where user_id = p_user and kind = 'invite' and voided_at is null and day >= v_month) >= r.invites_per_month then
    return 0; end if;
  insert into public.feather_entries(user_id, kind, amount, ref, venue_ref, source, day, available_at)
  values (p_user, p_kind, v_amount, p_ref, p_venue, p_source, v_day, now() + make_interval(days => r.hold_days))
  on conflict (user_id, kind, ref) where voided_at is null do nothing;
  return case when found then v_amount else 0 end;
end $$;

-- ── A friend names who invited them ──
-- 'ok', 'already', 'late', 'not_found', 'self', 'newer' or 'off'.
create or replace function public.name_my_inviter(p_username text) returns text
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); r public.feather_rules%rowtype; v_name text; v_since timestamptz;
        v_inviter uuid; v_inviter_since timestamptz; v_my_name text;
begin
  if me is null or not public.social_active() then
    raise exception 'Not signed in' using errcode = '42501'; end if;
  select * into r from public.feather_rules where singleton;
  if not found or not r.enabled then return 'off'; end if;
  if exists(select 1 from public.feather_invites where friend_id = me) then return 'already'; end if;
  select created_at into v_since from auth.users where id = me;
  if v_since is null or v_since < now() - make_interval(days => r.claim_days) then return 'late'; end if;
  v_name := lower(ltrim(btrim(coalesce(p_username, '')), '@'));
  if v_name = '' then return 'not_found'; end if;
  select p.id, u.created_at into v_inviter, v_inviter_since
    from public.profiles p join auth.users u on u.id = p.id
   where lower(p.username) = v_name and not coalesce(p.is_banned, false)
     and not public.social_pair_blocked(me, p.id)
   limit 1;
  if v_inviter is null then return 'not_found'; end if;
  if v_inviter = me then return 'self'; end if;
  -- Two new accounts cannot invite each other.
  if v_inviter_since >= v_since then return 'newer'; end if;
  insert into public.feather_invites(inviter_id, friend_id) values (v_inviter, me)
  on conflict (friend_id) do nothing;
  if not found then return 'already'; end if;
  select coalesce(nullif(username, ''), 'Хэн нэгэн') into v_my_name from public.profiles where id = me;
  insert into public.notifications(user_id, actor_id, actor_name, type, message)
  values (v_inviter, me, v_my_name, 'feather', v_my_name || ' таны урилгаар нэгдлээ');
  perform public.feathers_seen();
  return 'ok';
end $$;

-- The app says "opened today". Kept only for somebody whose inviter waits.
create or replace function public.feathers_seen() returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); r public.feather_rules%rowtype; i public.feather_invites%rowtype;
        v_amount integer; v_my_name text;
begin
  if me is null or not public.social_active() then return; end if;
  select * into r from public.feather_rules where singleton;
  if not found or not r.enabled then return; end if;
  select * into i from public.feather_invites
   where friend_id = me and rewarded_at is null
     and created_at > now() - make_interval(days => r.friend_window) for update;
  if not found then
    delete from public.feather_days where user_id = me;
    return;
  end if;
  insert into public.feather_days(user_id, day) values (me, public.feather_night()) on conflict do nothing;
  if (select count(*) from public.feather_days where user_id = me) < r.friend_days then return; end if;
  v_amount := public.feather_award(i.inviter_id, 'invite', i.id::text);
  -- Over a monthly limit: asked again the next time the friend opens the app.
  if v_amount = 0 then return; end if;
  update public.feather_invites set rewarded_at = now() where id = i.id;
  delete from public.feather_days where user_id = me;
  if not public.social_pair_blocked(i.inviter_id, me) then
    select coalesce(nullif(username, ''), 'Хэн нэгэн') into v_my_name from public.profiles where id = me;
    insert into public.notifications(user_id, actor_id, actor_name, type, message)
    values (i.inviter_id, me, v_my_name, 'feather',
            v_my_name || ' идэвхтэй боллоо. Танд ' || to_char(v_amount, 'FM999,999,999') || ' өд нэмэгдлээ');
  end if;
end $$;

-- An account deleted while its feathers still wait was not a real friend.
create or replace function public.feather_invite_gone() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  update public.feather_entries set voided_at = now(), void_reason = 'friend_left'
   where user_id = old.inviter_id and kind = 'invite' and ref = old.id::text
     and voided_at is null and available_at > now();
  return null;
end $$;
drop trigger if exists feather_invite_gone on public.feather_invites;
create trigger feather_invite_gone after delete on public.feather_invites
  for each row execute function public.feather_invite_gone();

-- ── A story or post from a partner place, on a night the person was there ──
create or replace function public.feather_content(p_user uuid, p_venue text, p_source text) returns integer
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if not exists(select 1 from public.feather_entries where user_id = p_user and kind = 'visit'
                  and venue_ref = p_venue and day = public.feather_night() and voided_at is null) then
    return 0; end if;
  return public.feather_award(p_user, 'content', public.feather_night()::text, p_venue, p_source);
end $$;

-- Feathers must never stand in the way of a story or post.
create or replace function public.feather_content_changed() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v jsonb; v_source text; v_counts boolean;
begin
  v := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  v_source := tg_argv[0] || ':' || (v->>'id');
  v_counts := tg_op <> 'DELETE' and v->>'moderation_status' = 'approved'
    and nullif(v->>'media_url', '') is not null
    and exists(select 1 from public.feather_venues where venue_ref = v->>'venue_ref' and active);
  if v_counts then
    perform public.feather_content((v->>'user_id')::uuid, v->>'venue_ref', v_source);
  elsif tg_op <> 'INSERT'
     -- A story that ran its 24 hours may go.
     and not (tg_op = 'DELETE' and coalesce((v->>'expires_at')::timestamptz <= now(), false)) then
    update public.feather_entries set voided_at = now(), void_reason = 'content_gone'
     where source = v_source and voided_at is null and available_at > now();
  end if;
  return null;
exception when others then
  raise warning 'feather_content_changed: %', sqlerrm;
  return null;
end $$;
do $$ declare t record; begin
  for t in select * from (values ('posts', 'post'), ('stories', 'story')) x(tbl, label) loop
    execute format('drop trigger if exists feather_content_new on public.%I', t.tbl);
    execute format('create trigger feather_content_new after insert on public.%I for each row
      when (new.venue_ref is not null) execute function public.feather_content_changed(%L)', t.tbl, t.label);
    execute format('drop trigger if exists feather_content_edit on public.%I', t.tbl);
    execute format('create trigger feather_content_edit after update of moderation_status, venue_ref on public.%I for each row
      when (old.moderation_status is distinct from new.moderation_status or old.venue_ref is distinct from new.venue_ref)
      execute function public.feather_content_changed(%L)', t.tbl, t.label);
    execute format('drop trigger if exists feather_content_gone on public.%I', t.tbl);
    execute format('create trigger feather_content_gone after delete on public.%I for each row
      when (old.venue_ref is not null) execute function public.feather_content_changed(%L)', t.tbl, t.label);
  end loop;
end $$;

-- ── The code at the place ──
create or replace function public.feather_can_show(p_ref text) returns boolean
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select public.social_active() and exists(select 1 from public.feather_venues v
    where v.venue_ref = p_ref and v.active
      and (public.is_admin() or exists(select 1 from public.feather_staff s
             where s.venue_ref = v.venue_ref and s.user_id = auth.uid())));
$$;

create or replace function public.feather_venue_code(p_ref text) returns jsonb
language plpgsql volatile security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_secret uuid; v_now double precision := extract(epoch from clock_timestamp());
begin
  if auth.uid() is null or not public.feather_can_show(p_ref) then
    raise exception 'Staff only' using errcode = '42501'; end if;
  select secret into v_secret from public.feather_venues where venue_ref = p_ref;
  return jsonb_build_object('name', public.feather_venue_name(p_ref),
    'code', public.feather_code(v_secret, floor(v_now / 60)::bigint),
    'seconds', 60 - (floor(v_now)::bigint % 60));
end $$;

-- {status: ok | wrong | slow | already | staff | full | off, amount, content, venue}
create or replace function public.enter_feather_code(p_code text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v_code text := regexp_replace(coalesce(p_code, ''), '[^0-9]', '', 'g');
        v_step bigint := floor(extract(epoch from clock_timestamp()) / 60)::bigint;
        v_night date := public.feather_night(); v_ref text; v_amount integer; v_source text;
begin
  if me is null or not public.social_active() then
    raise exception 'Not signed in' using errcode = '42501'; end if;
  if not coalesce((select enabled from public.feather_rules where singleton), false) then
    return jsonb_build_object('status', 'off'); end if;
  perform pg_advisory_xact_lock(hashtextextended('feather:' || me::text, 0));
  delete from public.feather_tries where user_id = me and tried_at < now() - interval '1 hour';
  if (select count(*) from public.feather_tries where user_id = me) >= 8 then
    return jsonb_build_object('status', 'slow'); end if;
  -- This minute's code or the one before, so nobody loses it while typing.
  select venue_ref into v_ref from public.feather_venues
   where active and length(v_code) = 6
     and v_code in (public.feather_code(secret, v_step), public.feather_code(secret, v_step - 1))
   limit 1;
  if v_ref is null then
    insert into public.feather_tries(user_id) values (me);
    return jsonb_build_object('status', 'wrong'); end if;
  -- People who work there are there every night.
  if exists(select 1 from public.feather_staff where venue_ref = v_ref and user_id = me) then
    return jsonb_build_object('status', 'staff'); end if;
  if exists(select 1 from public.feather_entries
             where user_id = me and kind = 'visit' and ref = v_night::text and voided_at is null) then
    return jsonb_build_object('status', 'already'); end if;
  v_amount := public.feather_award(me, 'visit', v_night::text, v_ref);
  if v_amount = 0 then return jsonb_build_object('status', 'full'); end if;
  -- A story or post they already put up tonight counts too.
  select x.source into v_source from (
    select 'post:' || p.id as source, p.created_at from public.posts p
     where p.user_id = me and p.venue_ref = v_ref and p.moderation_status = 'approved'
       and nullif(p.media_url, '') is not null and p.created_at > now() - interval '12 hours'
    union all
    select 'story:' || s.id, s.created_at from public.stories s
     where s.user_id = me and s.venue_ref = v_ref and s.moderation_status = 'approved'
       and nullif(s.media_url, '') is not null and s.created_at > now() - interval '12 hours') x
   order by x.created_at desc limit 1;
  return jsonb_build_object('status', 'ok', 'amount', v_amount, 'venue', public.feather_venue_name(v_ref),
    'content', case when v_source is null then 0 else public.feather_content(me, v_ref, v_source) end);
end $$;

-- ── My feathers: everything the screen shows, in one answer ──
create or replace function public.my_feathers() returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); r public.feather_rules%rowtype; v_since timestamptz;
begin
  if me is null or not public.social_active() then
    raise exception 'Not signed in' using errcode = '42501'; end if;
  select * into r from public.feather_rules where singleton;
  select created_at into v_since from auth.users where id = me;
  return jsonb_build_object(
    'enabled', coalesce(r.enabled, false),
    'rules', jsonb_build_object('invite', r.invite_amount, 'visit', r.visit_amount, 'content', r.content_amount,
      'friend_days', r.friend_days, 'friend_window', r.friend_window, 'claim_days', r.claim_days,
      'invites_per_month', r.invites_per_month, 'hold_days', r.hold_days),
    'total', (select coalesce(sum(amount), 0) from public.feather_entries where user_id = me and voided_at is null),
    'waiting', (select coalesce(sum(amount), 0) from public.feather_entries
                 where user_id = me and voided_at is null and available_at > now()),
    'visited', exists(select 1 from public.feather_entries where user_id = me and kind = 'visit'
                       and day = public.feather_night() and voided_at is null),
    'can_name_inviter', coalesce(r.enabled, false) and v_since > now() - make_interval(days => r.claim_days)
      and not exists(select 1 from public.feather_invites where friend_id = me),
    'partners', (select coalesce(jsonb_agg(jsonb_build_object('ref', v.venue_ref,
        'name', public.feather_venue_name(v.venue_ref), 'staff', public.feather_can_show(v.venue_ref))
        order by v.created_at), '[]'::jsonb) from public.feather_venues v where v.active),
    'friends', (select coalesce(jsonb_agg(to_jsonb(f) - 'at' order by f.at desc), '[]'::jsonb) from (
        select p.id, p.username, p.avatar_url, i.rewarded_at is not null as done, i.created_at as at,
               i.rewarded_at is null and i.created_at <= now() - make_interval(days => r.friend_window) as missed
          from public.feather_invites i join public.profiles p on p.id = i.friend_id
         where i.inviter_id = me and not coalesce(p.is_banned, false) and not public.social_pair_blocked(me, p.id)
         order by i.created_at desc limit 50) f),
    'entries', (select coalesce(jsonb_agg(to_jsonb(e) order by e.created_at desc), '[]'::jsonb) from (
        select x.id, x.kind, x.amount, x.created_at, x.available_at, x.voided_at is not null as voided,
               public.feather_venue_name(x.venue_ref) as venue,
               case when x.kind = 'invite' then (select p.username from public.feather_invites i
                  join public.profiles p on p.id = i.friend_id
                 where i.id::text = x.ref and not public.social_pair_blocked(me, p.id)) end as friend
          from public.feather_entries x where x.user_id = me order by x.created_at desc limit 60) e));
end $$;

-- ── Admins: the overview, taking feathers back, places, staff, the switch ──
create or replace function public.admin_feathers() returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
declare r public.feather_rules%rowtype; v_month date := date_trunc('month', public.feather_night())::date;
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501'; end if;
  select * into r from public.feather_rules where singleton;
  return jsonb_build_object('enabled', r.enabled, 'month_budget', r.month_budget,
    'month_given', (select coalesce(sum(amount), 0) from public.feather_entries where voided_at is null and day >= v_month),
    'people', (select count(distinct user_id) from public.feather_entries where voided_at is null),
    'venues', (select coalesce(jsonb_agg(jsonb_build_object('ref', v.venue_ref, 'active', v.active,
        'name', public.feather_venue_name(v.venue_ref),
        'tonight', (select count(*) from public.feather_entries e where e.venue_ref = v.venue_ref
                     and e.kind = 'visit' and e.voided_at is null and e.day = public.feather_night()),
        'month', (select count(*) from public.feather_entries e where e.venue_ref = v.venue_ref
                     and e.kind = 'visit' and e.voided_at is null and e.day >= v_month),
        'staff', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'username', p.username) order by s.created_at), '[]'::jsonb)
                    from public.feather_staff s join public.profiles p on p.id = s.user_id where s.venue_ref = v.venue_ref))
        order by v.active desc, v.created_at), '[]'::jsonb) from public.feather_venues v),
    'entries', (select coalesce(jsonb_agg(to_jsonb(e) order by e.created_at desc), '[]'::jsonb) from (
        select x.id, x.kind, x.amount, x.created_at, x.voided_at is not null as voided, x.void_reason,
               p.username, public.feather_venue_name(x.venue_ref) as venue
          from public.feather_entries x join public.profiles p on p.id = x.user_id
         order by x.created_at desc limit 100) e));
end $$;

create or replace function public.feather_audit(p_action text, p_type text, p_target text, p_reason text) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  insert into public.admin_audit_log(actor_id, actor_username, action, target_type, target_id, reason)
  values (auth.uid(), (select username from public.profiles where id = auth.uid()), p_action, p_type, p_target, p_reason);
end $$;

create or replace function public.admin_void_feathers(p_entry uuid, p_reason text) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_reason text := btrim(coalesce(p_reason, ''));
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501'; end if;
  if char_length(v_reason) not between 3 and 1000 then
    raise exception 'Reason needed' using errcode = '22023'; end if;
  update public.feather_entries set voided_at = now(), void_reason = 'admin' where id = p_entry and voided_at is null;
  if not found then raise exception 'Entry unavailable' using errcode = 'P0002'; end if;
  perform public.feather_audit('void_feathers', 'feather', p_entry::text, v_reason);
end $$;

create or replace function public.admin_set_feather_venue(p_ref text, p_active boolean) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501'; end if;
  if not exists(select 1 from public.venue_catalog where ref = p_ref) then
    raise exception 'Venue unavailable' using errcode = '22023'; end if;
  insert into public.feather_venues(venue_ref, active) values (p_ref, coalesce(p_active, true))
  on conflict (venue_ref) do update set active = excluded.active;
  perform public.feather_audit(case when coalesce(p_active, true) then 'feather_venue_on' else 'feather_venue_off' end,
    'venue_catalog', p_ref, 'Өд: түнш газар');
end $$;

create or replace function public.admin_set_feather_staff(p_ref text, p_user uuid, p_on boolean) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501'; end if;
  if coalesce(p_on, false) then
    if not exists(select 1 from public.feather_venues where venue_ref = p_ref)
       or not exists(select 1 from public.profiles where id = p_user and not coalesce(is_banned, false)) then
      raise exception 'Unavailable' using errcode = '22023'; end if;
    insert into public.feather_staff(venue_ref, user_id) values (p_ref, p_user) on conflict do nothing;
  else
    delete from public.feather_staff where venue_ref = p_ref and user_id = p_user;
    -- Somebody who left must not have seen a code that still works later.
    update public.feather_venues set secret = gen_random_uuid() where venue_ref = p_ref;
  end if;
  perform public.feather_audit(case when coalesce(p_on, false) then 'feather_staff_on' else 'feather_staff_off' end,
    'user', p_user::text, 'Өд: ' || p_ref);
end $$;

create or replace function public.admin_set_feathers_enabled(p_enabled boolean) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501'; end if;
  if p_enabled is null then raise exception 'Missing' using errcode = '22023'; end if;
  update public.feather_rules set enabled = p_enabled, updated_at = now() where singleton;
  perform public.feather_audit(case when p_enabled then 'feathers_on' else 'feathers_off' end,
    'feather', 'rules', 'Өд: асаах, унтраах');
end $$;

-- ── Who may call what ──
revoke all on function public.feather_night(), public.feather_code(uuid, bigint), public.feather_venue_name(text),
  public.feather_award(uuid, text, text, text, text), public.feather_invite_gone(),
  public.feather_content(uuid, text, text), public.feather_content_changed(), public.feather_can_show(text),
  public.feather_audit(text, text, text, text) from public, anon, authenticated;
revoke all on function public.name_my_inviter(text), public.feathers_seen(), public.feather_venue_code(text),
  public.enter_feather_code(text), public.my_feathers(), public.admin_feathers(),
  public.admin_void_feathers(uuid, text), public.admin_set_feather_venue(text, boolean),
  public.admin_set_feather_staff(text, uuid, boolean), public.admin_set_feathers_enabled(boolean) from public, anon;
grant execute on function public.name_my_inviter(text), public.feathers_seen(), public.feather_venue_code(text),
  public.enter_feather_code(text), public.my_feathers(), public.admin_feathers(),
  public.admin_void_feathers(uuid, text), public.admin_set_feather_venue(text, boolean),
  public.admin_set_feather_staff(text, uuid, boolean), public.admin_set_feathers_enabled(boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
