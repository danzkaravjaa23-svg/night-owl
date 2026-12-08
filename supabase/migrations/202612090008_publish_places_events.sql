-- Events and venues follow the same post-moderation path as posts (the model
-- used by the large social apps, and enough for App Store Guideline 1.2):
-- a clean submission is public at once; text that trips the filter (blocked
-- term, link, phone number) waits for a moderator; enough distinct reports
-- hide it until a moderator decides. Owner switch to go back to review-first:
--   update admin_private.ugc_publish_config set publish_places_events=false;
-- The three functions are patched in place so every other rule stays exactly
-- as reviewed. Re-running is a no-op.
begin;
set local lock_timeout='5s';
set local statement_timeout='60s';
alter table admin_private.ugc_publish_config
  add column if not exists publish_places_events boolean not null default true;

do $$
declare def text; r record;
begin
 for r in select * from (values
  ('public.ugc_screen_text(text,jsonb,jsonb)',
   $a$when 'profile' then array['username','full_name','bio','interests'] else$a$,
   $b$when 'profile' then array['username','full_name','bio','interests'] when 'event' then array['title','description'] when 'venue' then array['name','description','address','district'] else$b$),
  ('public.ugc_content_guard()',
   $a$and tg_argv[1] not in ('event','venue') then$a$,
   $b$and (tg_argv[1] not in ('event','venue') or coalesce(cfg.publish_places_events,false)) then$b$),
  ('public.ugc_report_threshold()',
   $a$when 'collection' then 'collection' when 'user' then 'profile' end;$a$,
   $b$when 'collection' then 'collection' when 'user' then 'profile' when 'event' then 'event' when 'venue' then 'venue' end;$b$),
  ('public.ugc_report_threshold()',
   $a$when 'collection' then 'place_collections' else 'profiles' end;$a$,
   $b$when 'collection' then 'place_collections' when 'event' then 'events' when 'venue' then 'venues' else 'profiles' end;$b$),
  ('public.ugc_report_threshold()',
   $a$owner_col:=case k when 'profile' then 'id' else 'user_id' end;$a$,
   $b$owner_col:=case k when 'profile' then 'id' when 'event' then 'organizer_id' when 'venue' then 'owner_id' else 'user_id' end;$b$)
 ) t(fn,old_text,new_text) loop
  def:=pg_get_functiondef(r.fn::regprocedure);
  if position(r.new_text in def)>0 then continue; end if;
  if position(r.old_text in def)=0 then
   raise exception 'Unexpected body of %, refusing to patch', r.fn;
  end if;
  execute replace(def,r.old_text,r.new_text);
 end loop;
end $$;
commit;
