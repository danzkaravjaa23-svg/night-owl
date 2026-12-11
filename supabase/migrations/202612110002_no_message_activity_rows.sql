-- A direct message already has its own inbox row, unread count
-- (unread_dm_count) and push (push_claim skips notification rows of type
-- 'message'). The activity row written for every single message did only
-- harm: it counted the message a second time on the bell, filled the
-- activity list with "sent you a message" (44 of 72 rows on staging on
-- 2026-12-11) and made the app chime inside the open conversation.
--
-- From here on a message writes no activity row. Rows written earlier stay
-- as they are; clients from build 13 on leave them out of the bell.
drop trigger if exists on_message_notify on public.messages;
drop function if exists public.create_message_notification();
