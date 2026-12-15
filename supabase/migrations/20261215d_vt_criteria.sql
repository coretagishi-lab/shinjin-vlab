-- 本人登録の「VTuberで登録・利用規約に同意します」のチェックを記録する（2026-12-15 田岸さん：チェックで同意してもらい、基準に合わなければ運営が取り消せるようにする）
alter table public.channels add column if not exists criteria_agreed_at timestamptz;
create or replace function public.vt_agree() returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  update channels set criteria_agreed_at = now() where owner_user_id = auth.uid() and registered and criteria_agreed_at is null;
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'n', n);
end $$;
revoke all on function public.vt_agree() from public, anon;
grant execute on function public.vt_agree() to authenticated;
