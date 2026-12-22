-- Checks 202612230001 with real staging accounts. Run it after the migration
-- inside one transaction that is rolled back (replace the migration's final
-- "commit;" with this file). It always ends in an error: the text after
-- CHECK_RESULT is the outcome, and nothing is kept.
do $check$
declare a uuid; b uuid; c uuid; old_story uuid; new_story uuid; hl uuid; media text; path text; r jsonb := '{}'; n int;
begin
  -- An author with a past approved story, and two active people around them.
  select s.user_id, s.id, s.media_url into a, old_story, media
    from public.stories s join public.profiles p on p.id = s.user_id
   where s.moderation_status = 'approved' and s.expires_at < now() and s.shared_post_id is null
     and not coalesce(p.is_private, false) and not coalesce(p.is_banned, false)
   order by s.created_at desc limit 1;
  select id into b from public.profiles p where id <> a and not coalesce(is_banned, false)
     and not public.social_pair_blocked(a, id) and not exists(select 1 from public.story_hides h where h.owner_id = a and h.viewer_id = p.id)
     and not exists(select 1 from public.reports x where x.reporter_id = p.id) order by created_at limit 1;
  select id into c from public.profiles p where id not in (a, b) and not coalesce(is_banned, false)
     and not public.social_pair_blocked(a, id) and not exists(select 1 from public.story_hides h where h.owner_id = a and h.viewer_id = p.id)
     and not exists(select 1 from public.reports x where x.reporter_id = p.id) order by created_at limit 1;
  path := split_part(media, '/public/stories/', 2);

  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', a::text, true);
  execute 'set local role authenticated';
  perform public.set_close_friend(b, true);
  insert into public.stories(user_id, media_url, media_type, close_friends, mentions)
    values (a, media, 'image', true, array[b, c]) returning id into new_story;
  select count(*) into n from public.stories where id in (old_story, new_story);
  r := r || jsonb_build_object('author_sees_both', n = 2);
  begin perform public.set_close_friend(a, true); r := r || '{"self_refused":false}';
  exception when others then r := r || jsonb_build_object('self_refused', sqlstate = '22023'); end;

  -- The friend.
  perform set_config('request.jwt.claims', json_build_object('sub', b, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', b::text, true);
  select count(*) into n from public.stories where id = new_story;
  r := r || jsonb_build_object('friend_sees_close', n = 1);
  select count(*) into n from public.stories where id = old_story;
  r := r || jsonb_build_object('past_story_closed', n = 0);
  r := r || jsonb_build_object('friend_reads_file', public.social_media_readable('stories', path));
  select count(*) into n from public.close_friends;
  r := r || jsonb_build_object('friend_not_told', n = 0);
  begin perform public.save_highlight(null, 'Нэр', array[old_story]); r := r || '{"others_story_refused":false}';
  exception when others then r := r || jsonb_build_object('others_story_refused', sqlstate = '42501'); end;

  -- Somebody else, and nobody signed in.
  perform set_config('request.jwt.claims', json_build_object('sub', c, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', c::text, true);
  select count(*) into n from public.stories where id = new_story;
  r := r || jsonb_build_object('other_blind', n = 0, 'other_no_file', not public.social_media_readable('stories', path));
  begin perform public.send_direct_message(a, 'x', null, new_story, null); r := r || '{"other_reply_refused":false}';
  exception when others then r := r || jsonb_build_object('other_reply_refused', sqlerrm); end;
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'set local role anon';
  select count(*) into n from public.stories where id in (old_story, new_story);
  r := r || jsonb_build_object('signed_out_blind', n = 0);
  execute 'reset role';
  r := r || jsonb_build_object('only_friend_tagged',
    (select array_agg(user_id) = array[b] from public.notifications where story_id = new_story and type = 'mention'));

  -- The author keeps the past story in a highlight.
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', a::text, true);
  execute 'set local role authenticated';
  begin perform public.save_highlight(null, 'www.example.com', array[old_story]); r := r || '{"link_title_refused":false}';
  exception when others then r := r || jsonb_build_object('link_title_refused', sqlstate = '23514'); end;
  hl := public.save_highlight(null, ' Шөнө ', array[old_story, new_story]);
  perform set_config('request.jwt.claims', json_build_object('sub', c, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', c::text, true);
  select count(*) into n from public.story_highlights where id = hl and title = 'Шөнө';
  r := r || jsonb_build_object('other_sees_highlight', n = 1);
  select count(*) into n from public.story_highlight_items i join public.stories s on s.id = i.story_id where i.highlight_id = hl;
  r := r || jsonb_build_object('other_sees_only_open_one', n = 1, 'other_reads_kept_file', public.social_media_readable('stories', path));
  begin perform public.send_direct_message(a, 'x', null, old_story, null); r := r || '{"reply_to_kept":"sent"}';
  exception when others then r := r || jsonb_build_object('reply_to_kept', sqlerrm); end;
  begin perform public.delete_highlight(hl); exception when others then null; end;
  select count(*) into n from public.story_highlights where id = hl;
  r := r || jsonb_build_object('other_cannot_delete', n = 1);

  -- Hidden from c: neither the highlight nor its story.
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', a::text, true);
  perform public.set_story_hidden(c, true);
  perform set_config('request.jwt.claims', json_build_object('sub', c, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', c::text, true);
  select (select count(*) from public.story_highlights where id = hl) + (select count(*) from public.stories where id = old_story) into n;
  r := r || jsonb_build_object('hidden_from_blind', n = 0);

  -- Without the highlight the past story closes again.
  perform set_config('request.jwt.claims', json_build_object('sub', a, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', a::text, true);
  perform public.save_highlight(hl, 'Шөнө 2', array[new_story]);
  select count(*) into n from public.story_highlight_items where highlight_id = hl;
  r := r || jsonb_build_object('highlight_replaced', n = 1);
  perform public.delete_highlight(hl);
  perform set_config('request.jwt.claims', json_build_object('sub', b, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', b::text, true);
  select count(*) into n from public.stories where id = old_story;
  r := r || jsonb_build_object('closed_again', n = 0);
  execute 'reset role';
  raise exception 'CHECK_RESULT %', r;
end $check$;
rollback;
