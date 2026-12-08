-- Emoji reactions on direct messages (Instagram-style: double tap for a
-- heart, long press to choose). One reaction per person per message.
-- Only the two people in the conversation can react or see reactions, and
-- not while one has blocked the other. Clients use the two RPCs only.
create table if not exists public.message_reactions (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null check (emoji in ('❤️', '😂', '😮', '😢', '😡', '👍')),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id)
);
alter table public.message_reactions enable row level security;
revoke all on public.message_reactions from public, anon, authenticated;

-- p_emoji null removes my reaction.
create or replace function public.react_to_message(p_message uuid, p_emoji text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); other uuid;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select case when m.sender_id = me then m.receiver_id else m.sender_id end into other
    from public.messages m where m.id = p_message and me in (m.sender_id, m.receiver_id);
  if other is null or not public.social_active() or public.social_pair_blocked(me, other) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_emoji is null then
    delete from public.message_reactions where message_id = p_message and user_id = me;
    return;
  end if;
  if p_emoji not in ('❤️', '😂', '😮', '😢', '😡', '👍') then
    raise exception 'Invalid reaction' using errcode = '22023';
  end if;
  insert into public.message_reactions(message_id, user_id, emoji) values (p_message, me, p_emoji)
  on conflict (message_id, user_id) do update set emoji = excluded.emoji, created_at = now();
end $$;
revoke all on function public.react_to_message(uuid, text) from public, anon;
grant execute on function public.react_to_message(uuid, text) to authenticated;

-- Reactions in my conversation with p_partner.
create or replace function public.conversation_reactions(p_partner uuid)
returns table(message_id uuid, user_id uuid, emoji text)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select r.message_id, r.user_id, r.emoji
    from public.message_reactions r
    join public.messages m on m.id = r.message_id
   where auth.uid() is not null and public.social_active()
     and not public.social_pair_blocked(auth.uid(), p_partner)
     and ((m.sender_id = auth.uid() and m.receiver_id = p_partner)
       or (m.sender_id = p_partner and m.receiver_id = auth.uid()));
$$;
revoke all on function public.conversation_reactions(uuid) from public, anon;
grant execute on function public.conversation_reactions(uuid) to authenticated;
