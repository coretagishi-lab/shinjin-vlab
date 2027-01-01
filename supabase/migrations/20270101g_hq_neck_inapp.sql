-- 登録までの流れ：アプリの中から Safari・Chrome へ移れたか（2027-01-01）。hq_neck の一部だけを差し替える
do $do$
declare f text := pg_get_functiondef('public.hq_neck(integer,boolean)'::regprocedure); a text := $$'id' in ('join', 'vtAgree')$$; b text := $$    'claim_ng', (select$$;
begin
  if (length(f) - length(replace(f, a, ''))) / length(a) <> 1 or (length(f) - length(replace(f, b, ''))) / length(b) <> 1 then raise exception 'no_match'; end if;
  f := replace(f, a, $$'id' in ('join', 'vtAgree', 'inApp')$$);
  f := replace(f, b, $$    'inapp', (select jsonb_build_object(
        'show', count(distinct vid) filter (where kind = 'inapp' and meta ->> 'a' = 'show'),
        'left', count(distinct vid) filter (where kind = 'inapp' and meta ->> 'a' = 'left'),
        'copy', count(distinct vid) filter (where kind = 'inapp' and meta ->> 'a' = 'copy'),
        'stay', count(distinct vid) filter (where kind = 'inapp' and meta ->> 'a' = 'stay'),
        'came', count(distinct vid) filter (where kind = 'visit' and meta ->> 'from' = 'inapp'),
        'reg', count(distinct vid) filter (where kind in ('signup', 'vt_reg') and vid in (select i.vid from ev i where i.kind = 'visit' and i.meta ->> 'from' = 'inapp')))
      from ev where at >= ((select d0 from prm)::timestamp at time zone 'Asia/Tokyo')),
$$ || b);
  execute f;
end $do$;
