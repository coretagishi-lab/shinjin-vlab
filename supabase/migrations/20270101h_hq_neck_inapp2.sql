-- 「アプリの中で押した」を、案内の表示ではなく、アプリの中からGoogleへ進んだ人で数える（2027-01-01）
do $do$
declare f text := pg_get_functiondef('public.hq_neck(integer,boolean)'::regprocedure); a text := $$where kind = 'inapp' and meta ->> 'a' = 'show')$$;
begin
  if (length(f) - length(replace(f, a, ''))) / length(a) <> 1 then raise exception 'no_match'; end if;
  execute replace(f, a, $$where kind = 'auth_go' and meta ? 'app')$$);
end $do$;
