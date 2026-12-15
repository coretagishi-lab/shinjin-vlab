-- 新しく登録するときの「利用規約に同意する」のチェックを記録する（2026-12-15 田岸さん）
-- 利用規約には配信者向け利用条件も含まれる。リスナーもVTuberも同じ同意。
alter table public.profiles add column if not exists terms_agreed_at timestamptz;
create or replace function public.terms_agree() returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  update profiles set terms_agreed_at = coalesce(terms_agreed_at, now()) where user_id = auth.uid();
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'profile', n > 0);
end $$;
revoke all on function public.terms_agree() from public, anon;
grant execute on function public.terms_agree() to authenticated;
