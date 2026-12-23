-- 2026-12-24. Safe to run twice.
-- A question with two answers on a story. Whoever sees the story votes once
-- and then sees how the others did; its author sees that from the start.
begin;
set local lock_timeout = '5s';

-- {"q": question, "o": [answer, answer], "x", "y", "s", "a": where it stands,
-- as the stickers of a story}.
create or replace function public.story_poll_ok(p jsonb)
returns boolean language sql immutable set search_path = pg_catalog, public, pg_temp as $$
  select p is null or coalesce(jsonb_typeof(p) = 'object' and pg_column_size(p) < 2000
    and char_length(btrim(p->>'q')) between 1 and 80
    and jsonb_typeof(p->'o') = 'array' and p->'o'->2 is null
    and char_length(btrim(p->'o'->>0)) between 1 and 24
    and char_length(btrim(p->'o'->>1)) between 1 and 24, false);
$$;
-- The check runs as whoever adds a story.
grant execute on function public.story_poll_ok(jsonb) to anon, authenticated, service_role;
alter table public.stories add column if not exists poll jsonb;
alter table public.stories drop constraint if exists stories_poll_ok;
alter table public.stories add constraint stories_poll_ok check (public.story_poll_ok(poll));

-- Its words are screened as the caption is.
do $do$
declare v_def text; v_old text;
begin
  v_def := pg_get_functiondef('public.ugc_public_fields(text,jsonb)'::regprocedure);
  if position($x$'poll'$x$ in v_def) = 0 then
    v_old := $x$'mentions','music_url','music_title','music_artist']$x$;
    if array_length(string_to_array(v_def, v_old), 1) <> 2 then
      raise exception 'ugc_public_fields is not as expected'; end if;
    execute replace(v_def, v_old, $x$'mentions','music_url','music_title','music_artist','poll']$x$);
  end if;
  v_def := pg_get_functiondef('public.ugc_screen_text(text,jsonb,jsonb)'::regprocedure);
  if position($x$'poll'$x$ in v_def) = 0 then
    v_old := $x$array['caption','music_title','music_artist']$x$;
    if array_length(string_to_array(v_def, v_old), 1) <> 2
       or array_length(string_to_array(v_def, 'v:=p_candidate->>k;'), 1) <> 2 then
      raise exception 'ugc_screen_text is not as expected'; end if;
    v_def := replace(v_def, v_old, $x$array['caption','music_title','music_artist','poll']$x$);
    execute replace(v_def, 'v:=p_candidate->>k;', $x$v:=case when k='poll' then concat_ws(' ',p_candidate->k->>'q',p_candidate->k->'o'->>0,p_candidate->k->'o'->>1) else p_candidate->>k end;$x$);
  end if;
end $do$;

create table if not exists public.story_poll_votes (
  story_id uuid not null references public.stories(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  choice smallint not null check (choice in (0, 1)),
  created_at timestamptz not null default now(),
  primary key (story_id, user_id)
);
create index if not exists story_poll_votes_user_idx on public.story_poll_votes(user_id);
alter table public.story_poll_votes enable row level security;
revoke all on public.story_poll_votes from public, anon, authenticated;

-- Votes with p_choice, or only reads. "counts" is null until I have voted.
create or replace function public.story_poll(p_story uuid, p_choice integer default null)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); s public.stories%rowtype; v_mine integer;
begin
  if me is null or not public.social_active() then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  select * into s from public.stories where id = p_story and poll is not null;
  if not found or not public.story_open_to_me(s) then
    raise exception 'Not allowed' using errcode = '42501'; end if;
  if p_choice is not null then
    if p_choice not in (0, 1) then raise exception 'Invalid choice' using errcode = '22023'; end if;
    if s.expires_at <= now() then raise exception 'Poll closed' using errcode = '22023'; end if;
    insert into public.story_poll_votes(story_id, user_id, choice) values (p_story, me, p_choice)
      on conflict do nothing; -- The first answer stays.
  end if;
  select choice into v_mine from public.story_poll_votes where story_id = p_story and user_id = me;
  return jsonb_build_object('mine', v_mine, 'counts',
    case when v_mine is not null or s.user_id = me or s.expires_at <= now() then
      (select jsonb_build_array(count(*) filter (where choice = 0), count(*) filter (where choice = 1))
         from public.story_poll_votes where story_id = p_story) end);
end $$;
revoke all on function public.story_poll(uuid, integer) from public, anon;
grant execute on function public.story_poll(uuid, integer) to authenticated;

notify pgrst, 'reload schema';
commit;
