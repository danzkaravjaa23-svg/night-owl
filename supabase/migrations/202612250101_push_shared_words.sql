-- A shared post, profile or place is a card in the chat since build 37. Its
-- notice still carried the whole link; now it only says what was shared.
-- The two functions were changed in place before: their live text is patched.
do $patch$
declare
  v_target record;
  v_old text;
  v_new text;
begin
  for v_target in
    select * from (values
      ('public.push_claim(text,uuid)'::regprocedure,
       $q$regexp_replace(btrim(body_text), '\s+', ' ', 'g')$q$,
       $q$regexp_replace(regexp_replace(btrim(body_text), '^((Пост|Профайл|Газар) хуваалцлаа): \S+$', '\1'), '\s+', ' ', 'g')$q$),
      ('public.push_claim_group(uuid)'::regprocedure,
       $q$regexp_replace(btrim(coalesce(body_text, '')), '\s+', ' ', 'g')$q$,
       $q$regexp_replace(regexp_replace(btrim(coalesce(body_text, '')), '^((Пост|Профайл|Газар) хуваалцлаа): \S+$', '\1'), '\s+', ' ', 'g')$q$)
    ) as t(fn, was, becomes)
  loop
    v_old := pg_get_functiondef(v_target.fn);
    continue when position('хуваалцлаа' in v_old) > 0; -- done already
    if (length(v_old) - length(replace(v_old, v_target.was, ''))) <> length(v_target.was) then
      raise exception 'unexpected text of %', v_target.fn;
    end if;
    v_new := replace(v_old, v_target.was, v_target.becomes);
    execute v_new;
  end loop;
end
$patch$;
