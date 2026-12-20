-- テスト用データベースだけで実行する。4アカウントがテストサイト（vvbuibui.com/?env=test）に一度ログインしてから実行
select u.email, public.wallet_credit(u.id, 999999, 'test', null, 0, null) from auth.users u
 where u.email in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com', 'haziwoodjapan@gmail.com', 'drivers.collection.jp@gmail.com');
