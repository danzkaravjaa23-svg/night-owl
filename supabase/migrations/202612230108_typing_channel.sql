-- "Бичиж байна…" in a chat (2026-12-23). The two phones tell each other over
-- a private live channel, 'typing:<one person>_<the other>': only somebody
-- whose own id is in the name may join it, so nobody else can see who writes
-- to whom. Nothing is stored in the app's tables. Safe to run twice.
drop policy if exists chat_typing_listen on realtime.messages;
create policy chat_typing_listen on realtime.messages for select to authenticated
  using (extension = 'broadcast' and (select realtime.topic()) like 'typing:%'
         and strpos((select realtime.topic()), (select auth.uid())::text) > 0);
drop policy if exists chat_typing_tell on realtime.messages;
create policy chat_typing_tell on realtime.messages for insert to authenticated
  with check (extension = 'broadcast' and (select realtime.topic()) like 'typing:%'
              and strpos((select realtime.topic()), (select auth.uid())::text) > 0);
