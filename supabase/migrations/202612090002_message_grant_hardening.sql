-- Defence in depth for chat tables (audit 2026-12-09).
-- Row-level rules already limit reads to the two participants (or group
-- members) and writes to the RPCs. These revokes remove table privileges the
-- app never uses, so a future policy mistake cannot expose or alter messages:
--   * signed-out clients (anon) get no access at all;
--   * signed-in clients cannot insert or delete direct messages directly
--     (sending goes through send_direct_message; nothing deletes rows), and
--     cannot update or delete group messages.
revoke all on public.messages from anon;
revoke all on public.group_messages from anon;
revoke insert, delete, truncate, references, trigger on public.messages from authenticated;
revoke update, delete, truncate, references, trigger on public.group_messages from authenticated;
