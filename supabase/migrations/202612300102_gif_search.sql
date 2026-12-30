-- GIFs of GIPHY in chats. The key is one for apps, not a secret of the server:
-- GIPHY wants the phone to ask it directly. The owner puts it in giphy_key of
-- app_release (Table Editor); while it is empty the app shows no GIF search.
-- A GIF travels as "GIF: https://giphy.com/gifs/<id>#<w>x<h>"; its notice only
-- says "GIF". Runs on a live database and can be run again. Staging first.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

alter table public.app_release add column if not exists giphy_key text;
alter table public.app_release drop constraint if exists app_release_giphy_key_form;
alter table public.app_release add constraint app_release_giphy_key_form check (giphy_key ~ '^[A-Za-z0-9]{16,64}$');

do $patch$
declare
  v_fn regprocedure;
  v_def text;
  v_was text := $q$^((Пост|Профайл|Газар) хуваалцлаа): \S+$$q$;
  v_new text := $q$^((Пост|Профайл|Газар) хуваалцлаа|GIF): \S+$$q$;
begin
  foreach v_fn in array array['public.push_claim(text,uuid)', 'public.push_claim_group(uuid)']::regprocedure[] loop
    v_def := pg_get_functiondef(v_fn);
    continue when strpos(v_def, v_new) > 0; -- done already
    if strpos(v_def, v_was) = 0 then raise exception 'unexpected text of %', v_fn; end if;
    execute replace(v_def, v_was, v_new);
  end loop;
end
$patch$;

notify pgrst, 'reload schema';
commit;
