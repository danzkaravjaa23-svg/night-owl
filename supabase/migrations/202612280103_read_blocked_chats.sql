-- 2026-12-28, asked for by a tester: the one who blocked somebody goes on
-- reading their old chat. For the person who was blocked nothing changes, and
-- neither of them can write, react or call.
-- Builds up to 41 show such a chat in the list and open it empty.
-- It can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- As in 202612230002, with who_blocked_me() (202612230103) for my_blocked().
alter policy social_messages_read on public.messages
  using ((select public.social_active())
         and ((select auth.uid()) = sender_id or (select auth.uid()) = receiver_id)
         and (case when sender_id = (select auth.uid()) then receiver_id else sender_id end)
             not in (select account_private.who_blocked_me()));

-- The hearts under those messages.
create or replace function public.conversation_reactions(p_partner uuid)
returns table(message_id uuid, user_id uuid, emoji text)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select r.message_id, r.user_id, r.emoji
    from public.message_reactions r
    join public.messages m on m.id = r.message_id
   where auth.uid() is not null and public.social_active()
     and p_partner not in (select account_private.who_blocked_me())
     and ((m.sender_id = auth.uid() and m.receiver_id = p_partner)
       or (m.sender_id = p_partner and m.receiver_id = auth.uid()));
$$;
revoke all on function public.conversation_reactions(uuid) from public, anon;
grant execute on function public.conversation_reactions(uuid) to authenticated;

-- As in 202612190001; what a blocked person left unread is not counted, since
-- it cannot be marked as read, and they are never shown as being here.
create or replace function public.dm_conversations()
returns table(partner_id uuid, partner_username text, partner_avatar_url text, partner_last_seen_at timestamptz,
  last_body text, last_at timestamptz, last_sender_id uuid, unread_count bigint)
language sql stable set search_path = public, pg_temp as $$
  with me as materialized (select auth.uid() as id),
  blocked as materialized (select b.blocked_id as id from blocks b, me where b.blocker_id = me.id),
  relevant as materialized (
    select case when m.sender_id = me.id then m.receiver_id else m.sender_id end as other,
           m.id, m.body, m.created_at, m.sender_id, (m.receiver_id = me.id and not m.is_read) as fresh
      from messages m, me where m.sender_id = me.id or m.receiver_id = me.id
  ), latest as (
    select distinct on (other) * from relevant order by other, created_at desc, id desc
  ), unread as (
    select r.other, count(*) as n from relevant r left join my_chat_state() s on s.partner_id = r.other
     where r.fresh and (s.hidden_at is null or r.created_at > s.hidden_at)
       and r.other not in (select id from blocked) group by r.other
  )
  select l.other, p.username, p.avatar_url,
         case when l.other not in (select id from blocked) then p.last_seen_at end,
         l.body, l.created_at, l.sender_id, coalesce(u.n, 0)
    from latest l join profiles p on p.id = l.other left join unread u on u.other = l.other
   where not coalesce(p.is_banned, false) order by l.created_at desc;
$$;

create or replace function public.unread_dm_count() returns integer
language sql stable set search_path = pg_catalog, public, pg_temp as $$
  select count(*)::integer
    from public.messages m
    join public.profiles p on p.id = m.sender_id
    left join public.my_chat_state() s on s.partner_id = m.sender_id
   where m.receiver_id = (select auth.uid()) and m.is_read = false
     and not coalesce(p.is_banned, false)
     and m.sender_id not in (select b.blocked_id from public.blocks b where b.blocker_id = (select auth.uid()))
     and (s.hidden_at is null or m.created_at > s.hidden_at);
$$;
notify pgrst, 'reload schema';
commit;
