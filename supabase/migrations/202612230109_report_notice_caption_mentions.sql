-- 2026-12-23. Safe to run twice.

-- ── The people who run the app hear of a report ──
-- Until now one waited until somebody happened to open the admin page. One
-- unread notice an hour at most, however many reports come.
create or replace function public.tell_admins_of_report() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  insert into public.notifications(user_id, actor_id, actor_name, type, message)
  select a.id, r.id, r.username, 'report', coalesce(r.username, 'Хэн нэгэн') || ' гомдол илгээлээ'
    from public.profiles a join public.profiles r on r.id = new.reporter_id
   where a.is_admin and a.id <> r.id
     and not exists (select 1 from public.notifications n
                      where n.user_id = a.id and n.type = 'report' and not coalesce(n.is_read, false)
                        and n.created_at > now() - interval '1 hour');
  return new;
end $$;
revoke all on function public.tell_admins_of_report() from public, anon, authenticated;
drop trigger if exists tell_admins_of_report on public.reports;
create trigger tell_admins_of_report after insert on public.reports
  for each row execute function public.tell_admins_of_report();

-- ── Somebody named in a caption that was edited later is told too ──
-- create_post_mention_notifications() (202612230103) tells nobody twice.
drop trigger if exists on_post_mention on public.posts;
create trigger on_post_mention
  after insert or update of moderation_status, caption on public.posts
  for each row execute function public.create_post_mention_notifications();
