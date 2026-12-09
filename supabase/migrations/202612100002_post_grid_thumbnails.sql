-- Grid thumbnails: the app stores a ~480px JPEG next to a post's first media
-- file as `<file>.thumb.jpg` (no table column). A viewer may read it exactly
-- when they may read that original file, so moderation, private accounts,
-- blocks and deletion apply to both alike. Additive; nothing else changes.
drop policy if exists social_media_read on storage.objects;
create policy social_media_read on storage.objects as restrictive for select to anon,authenticated
 using(bucket_id not in ('posts','stories','avatars','venues')
  or public.social_media_readable(bucket_id,name)
  or (bucket_id='posts' and char_length(name)>10 and right(name,10)='.thumb.jpg'
      and public.social_media_readable(bucket_id,left(name,char_length(name)-10))));
