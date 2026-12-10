-- One pinned message per direct chat, shared by both people (Telegram-style).
-- Either participant may pin or unpin. Unsending the message removes the pin.
-- No direct table access: everything goes through the two functions below.
create table if not exists public.dm_pinned_messages (
  user_low uuid not null references public.profiles(id) on delete cascade,
  user_high uuid not null references public.profiles(id) on delete cascade,
  message_id uuid not null references public.messages(id) on delete cascade,
  pinned_by uuid not null references public.profiles(id) on delete cascade,
  pinned_at timestamptz not null default now(),
  primary key (user_low, user_high),
  check (user_low < user_high)
);
alter table public.dm_pinned_messages enable row level security;
revoke all on public.dm_pinned_messages from public, anon, authenticated;

create or replace function public.pin_chat_message(p_message uuid, p_pinned boolean default true)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); a uuid; b uuid;
begin
  if me is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  select m.sender_id, m.receiver_id into a, b from public.messages m
   where m.id = p_message and me in (m.sender_id, m.receiver_id);
  if not found or a = b then raise exception 'Message unavailable' using errcode = '42501'; end if;
  if coalesce(p_pinned, true) then
    insert into public.dm_pinned_messages(user_low, user_high, message_id, pinned_by)
    values (least(a, b), greatest(a, b), p_message, me)
    on conflict (user_low, user_high) do update
      set message_id = excluded.message_id, pinned_by = excluded.pinned_by, pinned_at = now();
  else
    delete from public.dm_pinned_messages
     where user_low = least(a, b) and user_high = greatest(a, b) and message_id = p_message;
  end if;
end $$;
revoke all on function public.pin_chat_message(uuid, boolean) from public, anon;
grant execute on function public.pin_chat_message(uuid, boolean) to authenticated;

-- The pinned message of my chat with p_partner, or null. A chat I deleted
-- for myself hides a pin older than that, like its other messages.
create or replace function public.chat_pinned_message(p_partner uuid)
returns jsonb language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select jsonb_build_object('id', m.id, 'body', m.body, 'sender_id', m.sender_id,
                            'has_photo', m.media_path is not null, 'created_at', m.created_at)
    from public.dm_pinned_messages p join public.messages m on m.id = p.message_id
   where auth.uid() is not null and p_partner <> auth.uid()
     and p.user_low = least(auth.uid(), p_partner) and p.user_high = greatest(auth.uid(), p_partner)
     and not exists(select 1 from public.dm_chat_state s
                     where s.user_id = auth.uid() and s.partner_id = p_partner
                       and s.hidden_at is not null and m.created_at <= s.hidden_at);
$$;
revoke all on function public.chat_pinned_message(uuid) from public, anon;
grant execute on function public.chat_pinned_message(uuid) to authenticated;
