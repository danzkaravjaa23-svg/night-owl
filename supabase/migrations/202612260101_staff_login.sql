-- Staff of a partner place sign in with a name and a password.
--   * an admin makes one login for each place; the password is made here,
--     shown once, and kept only as a bcrypt hash;
--   * whoever signs in with it shows the code of that place for 12 hours;
--   * a new password, or none, ends every shift at once;
--   * eight wrong tries an hour, counted together with wrong visit codes.
-- People marked as staff by hand (feather_staff) stay as they are.
-- Staging first; production with the other staging migrations.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- Empty: staff until an admin takes them off. Otherwise the end of a shift.
alter table public.feather_staff add column if not exists until timestamptz;

create table if not exists public.feather_logins (
  venue_ref text primary key references public.feather_venues(venue_ref) on delete cascade,
  name text not null unique check (name ~ '^[a-z0-9][a-z0-9._-]{2,29}$'),
  password_hash text not null,
  changed_at timestamptz not null default now()
);
alter table public.feather_logins enable row level security;
revoke all on public.feather_logins from public, anon, authenticated;

create or replace function public.feather_can_show(p_ref text) returns boolean
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select public.social_active() and exists(select 1 from public.feather_venues v
    where v.venue_ref = p_ref and v.active
      and (public.is_admin() or exists(select 1 from public.feather_staff s
             where s.venue_ref = v.venue_ref and s.user_id = auth.uid()
               and (s.until is null or s.until > now()))));
$$;

-- "until": when the shift of whoever signed in ends; null for the others.
create or replace function public.feather_venue_code(p_ref text) returns jsonb
language plpgsql volatile security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_secret uuid; v_now double precision := extract(epoch from clock_timestamp());
begin
  if auth.uid() is null or not public.feather_can_show(p_ref) then
    raise exception 'Staff only' using errcode = '42501'; end if;
  select secret into v_secret from public.feather_venues where venue_ref = p_ref;
  return jsonb_build_object('name', public.feather_venue_name(p_ref),
    'code', public.feather_code(v_secret, floor(v_now / 60)::bigint),
    'seconds', 60 - (floor(v_now)::bigint % 60),
    'until', (select until from public.feather_staff
               where venue_ref = p_ref and user_id = auth.uid() and until > now()));
end $$;

-- What the login and the password are compared as.
create or replace function public.feather_password_key(p_password text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select left(regexp_replace(lower(coalesce(p_password, '')), '[^a-z0-9]', '', 'g'), 64);
$$;

-- {status: ok | wrong | slow, ref, name}
create or replace function public.feather_staff_sign_in(p_name text, p_password text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); v_ref text; v_hash text;
begin
  if me is null or not public.social_active() then
    raise exception 'Not signed in' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('feather:' || me::text, 0));
  delete from public.feather_tries where user_id = me and tried_at < now() - interval '1 hour';
  if (select count(*) from public.feather_tries where user_id = me) >= 8 then
    return jsonb_build_object('status', 'slow'); end if;
  select l.venue_ref, l.password_hash into v_ref, v_hash
    from public.feather_logins l join public.feather_venues v on v.venue_ref = l.venue_ref and v.active
   where l.name = lower(btrim(coalesce(p_name, '')));
  -- As much work for a name that is not there: the time tells nothing.
  if extensions.crypt(public.feather_password_key(p_password),
       coalesce(v_hash, extensions.gen_salt('bf', 8))) is distinct from v_hash then
    insert into public.feather_tries(user_id) values (me);
    return jsonb_build_object('status', 'wrong'); end if;
  insert into public.feather_staff(venue_ref, user_id, until) values (v_ref, me, now() + interval '12 hours')
  on conflict (venue_ref, user_id) do update set until = excluded.until
    where public.feather_staff.until is not null;
  return jsonb_build_object('status', 'ok', 'ref', v_ref, 'name', public.feather_venue_name(v_ref));
end $$;

-- The row stays: who showed the code tonight does not collect with it.
create or replace function public.feather_staff_sign_out(p_ref text) returns void
language sql security definer set search_path = pg_catalog, public, pg_temp as $$
  update public.feather_staff set until = now()
   where venue_ref = p_ref and user_id = auth.uid() and until > now();
$$;

create or replace function public.feather_end_shifts(p_ref text) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  update public.feather_staff set until = now() where venue_ref = p_ref and until > now();
  -- Somebody who left must not have seen a code that still works later.
  update public.feather_venues set secret = gen_random_uuid() where venue_ref = p_ref;
end $$;

-- A login for the place, or a new password for the one it has. The answer is
-- the only time the password is seen.
create or replace function public.admin_make_feather_login(p_ref text, p_name text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_name text := lower(btrim(coalesce(p_name, ''))); v_password text := ''; v_bytes bytea;
        c_letters constant text := 'abcdefghjkmnpqrstuvwxyz23456789';
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501'; end if;
  if not exists(select 1 from public.feather_venues where venue_ref = p_ref)
     or v_name !~ '^[a-z0-9][a-z0-9._-]{2,29}$' then
    raise exception 'Unavailable' using errcode = '22023'; end if;
  v_bytes := sha256(convert_to(gen_random_uuid()::text || gen_random_uuid()::text, 'UTF8'));
  for i in 0..9 loop
    v_password := v_password || substr(c_letters, get_byte(v_bytes, i) % length(c_letters) + 1, 1);
  end loop;
  insert into public.feather_logins(venue_ref, name, password_hash)
  values (p_ref, v_name, extensions.crypt(v_password, extensions.gen_salt('bf', 8)))
  on conflict (venue_ref) do update
    set name = excluded.name, password_hash = excluded.password_hash, changed_at = now();
  perform public.feather_end_shifts(p_ref);
  perform public.feather_audit('feather_login_new', 'venue_catalog', p_ref, 'Өд: ажилтны нэвтрэлт ' || v_name);
  return jsonb_build_object('name', v_name, 'password', left(v_password, 5) || '-' || right(v_password, 5));
end $$;

create or replace function public.admin_drop_feather_login(p_ref text) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Admins only' using errcode = '42501'; end if;
  delete from public.feather_logins where venue_ref = p_ref;
  if not found then return; end if;
  perform public.feather_end_shifts(p_ref);
  perform public.feather_audit('feather_login_off', 'venue_catalog', p_ref, 'Өд: ажилтны нэвтрэлт хаагдлаа');
end $$;

-- Three functions that are right but for one line each.
do $$
declare v_fn text; v_old text; v_new text; v_sql text;
begin
  for v_fn, v_old, v_new in values
    ('public.enter_feather_code(text)',
     'exists(select 1 from public.feather_staff where venue_ref = v_ref and user_id = me)',
     'exists(select 1 from public.feather_staff where venue_ref = v_ref and user_id = me'
       || ' and (until is null or until > now() - interval ''12 hours''))'),
    ('public.admin_feathers()',
     'join public.profiles p on p.id = s.user_id where s.venue_ref = v.venue_ref))',
     'join public.profiles p on p.id = s.user_id where s.venue_ref = v.venue_ref and s.until is null),'
       || ' ''login'', (select l.name from public.feather_logins l where l.venue_ref = v.venue_ref),'
       || ' ''on_shift'', (select count(*) from public.feather_staff s where s.venue_ref = v.venue_ref and s.until > now()))'),
    -- Marked by hand in the middle of a shift: staff for good.
    ('public.admin_set_feather_staff(text, uuid, boolean)',
     'values (p_ref, p_user) on conflict do nothing',
     'values (p_ref, p_user) on conflict (venue_ref, user_id) do update set until = null')
  loop
    v_sql := pg_get_functiondef(v_fn::regprocedure);
    if position(v_new in v_sql) > 0 then continue; end if; -- run again
    if (length(v_sql) - length(replace(v_sql, v_old, ''))) / length(v_old) <> 1 then
      raise exception '% is not as expected', v_fn; end if;
    execute replace(v_sql, v_old, v_new);
  end loop;
end $$;

revoke all on function public.feather_password_key(text), public.feather_end_shifts(text)
  from public, anon, authenticated;
revoke all on function public.feather_staff_sign_in(text, text), public.feather_staff_sign_out(text),
  public.admin_make_feather_login(text, text), public.admin_drop_feather_login(text) from public, anon;
grant execute on function public.feather_staff_sign_in(text, text), public.feather_staff_sign_out(text),
  public.admin_make_feather_login(text, text), public.admin_drop_feather_login(text) to authenticated;

notify pgrst, 'reload schema';
commit;
