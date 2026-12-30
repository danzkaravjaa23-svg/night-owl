-- An AI that sorts, a person who decides. What somebody reported, and new
-- public posts, stories and comments, are scored by OpenAI's free moderation
-- service; what looks wrong is told in the admins' own Telegram group, with
-- buttons. The Edge Function "moderator" talks to both; this file says what it
-- may take, and does what a button asks for.
--   * nothing happens until moderator_config.enabled is switched on;
--   * only what belongs to people who agreed to it leaves the server: the
--     rules of 2026-12-30 say so. Reports about children never leave it;
--   * new things of closed accounts and for close friends are not sent. When
--     reported, the group hears of them, but not what they say;
--   * the AI deletes nothing. What it is almost sure of waits, unseen, for a
--     person; "remove" hides as the review page does and can be taken back.
-- Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create table if not exists admin_private.moderator_config(
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default false,
  check_new boolean not null default true,
  tell_at numeric not null default 0.6 check (tell_at between 0 and 1),
  hold_at numeric not null default 0.9 check (hold_at between 0 and 1),
  rules_since text not null default '2026-12-30',
  chat_id bigint,                          -- the admins' group; bound by hand
  seen_chat_id bigint, seen_title text);   -- the last group that added the bot
insert into admin_private.moderator_config(singleton) values (true) on conflict do nothing;

create table if not exists admin_private.moderator_checks(
  id uuid primary key default gen_random_uuid(),
  kind text not null,                      -- as reports.target_type
  target_id uuid not null,
  author_id uuid references public.profiles(id) on delete cascade,
  reported boolean not null default false,
  taken_at timestamptz,
  tries integer not null default 0,
  scores jsonb,
  told_at timestamptz,
  message_id bigint,
  decision text check (decision in ('keep', 'remove', 'ban')),
  decided_by text,
  decided_at timestamptz,
  created_at timestamptz not null default now());
create unique index if not exists moderator_checks_open
  on admin_private.moderator_checks(kind, target_id) where decision is null;
create index if not exists moderator_checks_author on admin_private.moderator_checks(author_id);
alter table admin_private.ugc_report_holds add column if not exists ai_label text;
alter table admin_private.moderator_config enable row level security;
alter table admin_private.moderator_checks enable row level security;
revoke all on admin_private.moderator_config, admin_private.moderator_checks from public, anon, authenticated;

-- ── What there is to look at ──
create or replace function admin_private.moderator_knock() returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare hook text;
begin
  select regexp_replace(p.dispatch_url, '[^/]+$', 'moderator') into hook
    from admin_private.push_config p, admin_private.moderator_config c where p.singleton and c.enabled;
  if hook is null or not exists(select 1 from admin_private.moderator_checks
                                 where told_at is null and decision is null and tries < 5) then return; end if;
  perform net.http_post(url := hook, body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json'), timeout_milliseconds := 30000);
end $$;

-- One open check for each thing. A first report, or an edit, asks anew.
create or replace function admin_private.moderator_note(p_kind text, p_id uuid, p_author uuid, p_reported boolean)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  insert into admin_private.moderator_checks as m(kind, target_id, author_id, reported)
  values (p_kind, p_id, p_author, p_reported)
  on conflict (kind, target_id) where decision is null do update
     set reported = m.reported or excluded.reported, told_at = null, taken_at = null, tries = 0
   where not (m.reported and excluded.reported);
  if found then perform admin_private.moderator_knock(); end if;
end $$;

create or replace function admin_private.moderator_agreed(p_user uuid) returns boolean
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select exists(select 1 from auth.users u, admin_private.moderator_config c
                 where u.id = p_user and u.raw_user_meta_data ->> 'community_rules_version' ~ '^\d{4}-\d\d-\d\d$'
                   and u.raw_user_meta_data ->> 'community_rules_version' >= c.rules_since);
$$;

-- A report or a post is kept whatever happens here.
create or replace function public.moderator_on_report() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if exists(select 1 from admin_private.moderator_config where enabled) then
    perform admin_private.moderator_note(new.target_type, new.target_id, new.target_author_id, true);
  end if;
  return null;
exception when others then
  raise warning 'moderator skipped a report (%)', sqlstate;
  return null;
end $$;

create or replace function public.moderator_on_new() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if exists(select 1 from admin_private.moderator_config where enabled and check_new)
     and admin_private.moderator_agreed(new.user_id)
     and not coalesce((to_jsonb(new) ->> 'close_friends')::boolean, false)
     and not exists(select 1 from public.profiles p where p.is_private and p.id in (
           new.user_id, (select o.user_id from public.posts o where o.id::text = to_jsonb(new) ->> 'post_id'))) then
    perform admin_private.moderator_note(tg_argv[0], new.id, new.user_id, false);
  end if;
  return null;
exception when others then
  raise warning 'moderator skipped a % (%)', tg_argv[0], sqlstate;
  return null;
end $$;
revoke all on function admin_private.moderator_knock(), admin_private.moderator_note(text, uuid, uuid, boolean),
  admin_private.moderator_agreed(uuid), public.moderator_on_report(), public.moderator_on_new() from public, anon, authenticated;

drop trigger if exists zz_moderator_report on public.reports;
create trigger zz_moderator_report after insert on public.reports
  for each row execute function public.moderator_on_report();
do $$ declare t record; begin
  for t in select * from (values ('posts', 'post'), ('stories', 'story'), ('comments', 'comment')) v(tbl, kind) loop
    execute format('drop trigger if exists zz_moderator_new on public.%I', t.tbl);
    execute format('create trigger zz_moderator_new after insert on public.%I for each row
      when (new.moderation_status = ''approved'') execute function public.moderator_on_new(%L)', t.tbl, t.kind);
    execute format('drop trigger if exists zz_moderator_edited on public.%I', t.tbl);
    execute format('create trigger zz_moderator_edited after update on public.%I for each row
      when (new.moderation_status = ''approved'' and new.moderation_version is distinct from old.moderation_version)
      execute function public.moderator_on_new(%L)', t.tbl, t.kind);
  end loop;
end $$;

-- ── For the function only ──
create or replace function admin_private.moderator_table(p_kind text) returns text
language sql immutable set search_path = pg_catalog as $$
  select case p_kind when 'post' then 'posts' when 'story' then 'stories' when 'comment' then 'comments'
    when 'review' then 'venue_reviews' when 'note' then 'notes' when 'collection' then 'place_collections' end;
$$;

-- Takes up to twenty. "ask": the AI may see it. "show": the group may, too.
create or replace function public.moderator_wanted() returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  c record; r jsonb; said jsonb; why text[]; people integer; child boolean; agreed boolean; author record;
  bucket text; files jsonb; result jsonb := '[]';
begin
  for c in
    update admin_private.moderator_checks m set taken_at = now(), tries = m.tries + 1
     where m.id in (select id from admin_private.moderator_checks
                     where told_at is null and decision is null and tries < 5
                       and (taken_at is null or taken_at < now() - interval '2 minutes')
                     order by reported desc, created_at limit 20 for update skip locked)
    returning m.*
  loop
    r := null;
    if admin_private.moderator_table(c.kind) is not null then
      execute format('select to_jsonb(t) from public.%I t where id = $1', admin_private.moderator_table(c.kind))
        into r using c.target_id;
    end if;
    select array_agg(distinct q.reason), count(distinct q.reporter_id), (array_agg(q.target_snapshot order by q.created_at desc))[1]
      into why, people, said from public.reports q
     where q.target_type = c.kind and q.target_id = c.target_id and q.status = 'pending';
    -- Deleted, or decided in the admin panel, meanwhile.
    if (r is null and said is null) or (c.reported and why is null)
       or (r is null and admin_private.moderator_table(c.kind) is not null) then
      delete from admin_private.moderator_checks where id = c.id;
      continue;
    end if;
    select p.username, coalesce(p.is_private, false) closed into author from public.profiles p where p.id = c.author_id;
    child := coalesce(why && array['child_safety', 'underage', 'exploitation'], false);
    agreed := not child and admin_private.moderator_agreed(c.author_id);
    bucket := case c.kind when 'post' then 'posts' when 'story' then 'stories' end;
    -- A video is judged by its small picture, where it has one.
    select coalesce(jsonb_agg(jsonb_build_object('bucket', bucket, 'name',
             case when path ~* '\.(mp4|mov|m4v|webm)$' then path || '.thumb.jpg' else path end)), '[]') into files
      from (select public.ugc_owned_media_path(u.url, bucket) path
              from (select distinct url from jsonb_array_elements_text(
                      jsonb_build_array(r -> 'media_url')
                      || case when jsonb_typeof(r -> 'media_urls') = 'array' then r -> 'media_urls' else '[]' end) url) u) f
     where bucket is not null and path is not null;
    result := result || jsonb_build_object('id', c.id, 'kind', c.kind, 'tries', c.tries, 'reported', c.reported,
      'reasons', coalesce(to_jsonb(why), '[]'), 'people', people, 'child', child, 'ask', agreed,
      'show', agreed and not author.closed and c.kind not in ('message', 'group_message')
              and not coalesce((r ->> 'close_friends')::boolean, false),
      'author', author.username,
      'text', left(coalesce(r ->> 'caption', r ->> 'body', r ->> 'text', r ->> 'comment',
        nullif(concat_ws(E'\n', r ->> 'title', r ->> 'name', r ->> 'description'), ''), said ->> 'body', ''), 2000),
      'files', files);
  end loop;
  return result;
end $$;

-- What the AI thinks of it (null: it was not asked). Says whether to tell.
create or replace function public.moderator_found(p_id uuid, p_flagged boolean, p_scores jsonb, p_label text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  c admin_private.moderator_checks%rowtype; cfg admin_private.moderator_config%rowtype;
  worst numeric; grave numeric; changed uuid;
begin
  select * into cfg from admin_private.moderator_config where singleton;
  select * into c from admin_private.moderator_checks where id = p_id and decision is null for update;
  if not found then return jsonb_build_object('tell', false, 'held', false); end if;
  select coalesce(max(s.value::numeric), 0),
         coalesce(max(s.value::numeric) filter (where s.key in ('sexual', 'sexual/minors', 'violence/graphic',
           'hate/threatening', 'harassment/threatening') or s.key like 'self-harm%'), 0)
    into worst, grave from jsonb_each_text(coalesce(p_scores, '{}')) s;
  if not (c.reported or coalesce(p_flagged, false) or worst >= cfg.tell_at) then
    delete from admin_private.moderator_checks where id = p_id; -- nothing wrong: nothing is kept
    return jsonb_build_object('tell', false, 'held', false);
  end if;
  update admin_private.moderator_checks set scores = p_scores where id = p_id;
  if grave >= cfg.hold_at and admin_private.moderator_table(c.kind) is not null then
    execute format('update public.%I set moderation_status = ''pending'', moderation_submitted_at = clock_timestamp()
      where id = $1 and moderation_status = ''approved'' returning id', admin_private.moderator_table(c.kind))
      into changed using c.target_id;
    if changed is not null then
      insert into admin_private.ugc_report_holds as h(kind, target_id, report_held_at, previously_published, ai_label)
      values (c.kind, c.target_id, clock_timestamp(), true, p_label)
      on conflict (kind, target_id) do update set report_held_at = excluded.report_held_at,
        previously_published = true, ai_label = excluded.ai_label, updated_at = clock_timestamp();
    end if;
  end if;
  return jsonb_build_object('tell', true, 'held', changed is not null or exists(
    select 1 from admin_private.ugc_report_holds h where h.kind = c.kind and h.target_id = c.target_id and h.report_held_at is not null));
end $$;

create or replace function public.moderator_told(p_id uuid, p_message bigint) returns void
language sql security definer set search_path = pg_catalog, pg_temp as $$
  update admin_private.moderator_checks set told_at = now(), message_id = p_message where id = p_id;
$$;

-- A button of the newest message about it. Somebody's word stands once.
create or replace function public.moderator_decide(p_id uuid, p_message bigint, p_decision text, p_by text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  c admin_private.moderator_checks%rowtype; tbl text; was text; becomes text; held boolean;
begin
  if p_decision is null or p_decision not in ('keep', 'remove', 'ban') then
    raise exception 'Unknown decision' using errcode = '22023';
  end if;
  select * into c from admin_private.moderator_checks where id = p_id for update;
  if not found then return jsonb_build_object('state', 'gone'); end if;
  if c.decision is not null then return jsonb_build_object('state', 'decided', 'decision', c.decision, 'by', c.decided_by); end if;
  if c.message_id is distinct from p_message then return jsonb_build_object('state', 'changed'); end if;
  if p_decision = 'ban' and (c.author_id is null or exists(select 1 from public.profiles where id = c.author_id and is_admin)) then
    return jsonb_build_object('state', 'admin');
  end if;
  tbl := admin_private.moderator_table(c.kind);
  if p_decision = 'remove' and tbl is null then raise exception 'Nothing to remove' using errcode = '22023'; end if;

  if tbl is not null then
    execute format('select moderation_status from public.%I where id = $1 for update', tbl) into was using c.target_id;
    if was is null and p_decision <> 'ban' then
      delete from admin_private.moderator_checks where id = p_id;
      return jsonb_build_object('state', 'gone');
    end if;
    select h.report_held_at is not null into held from admin_private.ugc_report_holds h
     where h.kind = c.kind and h.target_id = c.target_id;
    becomes := case when p_decision <> 'keep' then 'rejected' when was = 'pending' and held then 'approved' else was end;
    if was is not null then
      insert into admin_private.ugc_report_holds as h(kind, target_id, reports_cleared_at, rejected_at)
      values (c.kind, c.target_id, clock_timestamp(), case when becomes = 'rejected' then clock_timestamp() end)
      on conflict (kind, target_id) do update set report_held_at = null, report_count = 0, ai_label = null,
        reports_cleared_at = excluded.reports_cleared_at, rejected_at = excluded.rejected_at, updated_at = clock_timestamp();
      execute format('update public.%I set moderation_status = $1 where id = $2 and moderation_status <> $1', tbl)
        using becomes, c.target_id;
    end if;
  end if;
  if p_decision = 'ban' then update public.profiles set is_banned = true where id = c.author_id; end if;

  update public.reports set status = case when p_decision = 'keep' then 'reviewed' else 'resolved' end
   where target_type = c.kind and target_id = c.target_id and status = 'pending';
  insert into public.admin_audit_log(actor_username, action, target_type, target_id, reason)
  values ('Telegram: ' || left(coalesce(p_by, '?'), 60),
    case p_decision when 'keep' then 'approved_content' when 'remove' then 'rejected_content' else 'ban_user' end,
    case p_decision when 'ban' then 'user' else c.kind end,
    case p_decision when 'ban' then c.author_id else c.target_id end::text, 'AI модератор: группээс шийдсэн');
  update admin_private.moderator_checks set decision = p_decision, decided_by = left(p_by, 60), decided_at = now() where id = p_id;
  return jsonb_build_object('state', 'done', 'decision', p_decision, 'by', p_by);
end $$;

create or replace function public.moderator_chat() returns bigint
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select chat_id from admin_private.moderator_config where singleton;
$$;
-- A group is only noted here; whose it is, a person checks before binding it.
-- Telegram gives a growing group a new number: that one follows by itself.
create or replace function public.moderator_seen_chat(p_chat bigint, p_title text, p_was bigint default null) returns void
language sql security definer set search_path = pg_catalog, pg_temp as $$
  update admin_private.moderator_config set seen_chat_id = p_chat, seen_title = left(p_title, 200),
    chat_id = case when chat_id = p_was then p_chat else chat_id end where singleton;
$$;

do $$ declare f regprocedure; begin
  foreach f in array array['public.moderator_wanted()', 'public.moderator_found(uuid,boolean,jsonb,text)',
    'public.moderator_told(uuid,bigint)', 'public.moderator_decide(uuid,bigint,text,text)',
    'public.moderator_chat()', 'public.moderator_seen_chat(bigint,text,bigint)']::regprocedure[] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
revoke all on function admin_private.moderator_table(text) from public, anon, authenticated;

-- The review page says what the AI saw instead of "0 people reported it".
do $$ declare was text; line text := $l$case when h.report_held_at is not null then 'Хэрэглэгчид$l$; begin
  was := pg_get_functiondef('public.admin_console_review_queue(text,text,integer,integer)'::regprocedure);
  if strpos(was, 'h.ai_label') = 0 then
    if strpos(was, line) = 0 then raise exception 'unexpected text of admin_console_review_queue'; end if;
    execute replace(was, line, $l$case when h.report_held_at is not null and h.ai_label is not null then h.ai_label when h.report_held_at is not null then 'Хэрэглэгчид$l$);
  end if;
end $$;

-- What did not get through is tried again; old decisions go.
select cron.schedule('night-owl-moderator', '*/5 * * * *', $$
  delete from admin_private.moderator_checks where decided_at < now() - interval '90 days'
     or (decision is null and told_at is null and not reported and created_at < now() - interval '1 day');
  select admin_private.moderator_knock();$$);

notify pgrst, 'reload schema';
commit;
