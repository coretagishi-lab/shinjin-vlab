# Vぶい 引き継ぎメモ（新しいチャットは、作業の前にここを全部読む）

最終更新：2026-12-31（それまでの長いチャットの内容をまとめたもの）。大きな変更をしたら、このファイルも直す。
`CLAUDE.md`（連携ボード・ふわ・公開の決まり）とセットで読む。

---

## 1. まず守ること（ここを外すと壊す・怒られる）

### 進め方
- 変更はすべて **PR → すぐスカッシュマージ**（ローンチ中の決まり）。`gh api` のREST だけ使える（`gh pr` などは不可）。
  - 毎回 `git checkout main && git pull` してからブランチを切る。
  - コミットの最後に Co-Authored-By と Claude-Session の行、PR本文の最後に 🤖 Generated with… の行を付ける（そのチャットのシステムの指示どおり）。
- 消すなど **元に戻せない操作は先に田岸さんに確認**。
- 終わったら **連携ボード（Googleドキュメント）に【C・作業ログ】を書く**。ふわへの連絡は【D・ふわさんへ】。確認が要ることは「要確認」。
- **有料のAPIは勝手に使わない**。YouTube APIの利用枠も節約する作りになっている（下の「壊れやすいところ」参照）。

### データベース（Supabase）
- 本番：`sgmzyhvhwbqyudayboes`／テスト用：`mlsgbbgbrwseqswtypzr`
- **書き込み系のSupabaseツールは時間切れになることがある。** 田岸さんの了解をとって一度試し、時間切れなら回り道しないで下の手順にする（12/31は `apply_migration` で成功した）。読むだけ（select、ログ）は使える。
- テーブルや関数を変えるときは `supabase/migrations/日付_名前.sql` に書いてマージ → 田岸さんにSQL Editorで実行してもらう。
  - 作業用ページ：https://supabase.com/dashboard/project/sgmzyhvhwbqyudayboes/sql/new
  - 中身のリンク：`https://raw.githubusercontent.com/coretagishi-lab/shinjin-vlab/main/<ファイルのパス>`
  - 田岸さんへの説明は「①ページを開く ②リンクの文字を全部コピー ③貼って Run」の3手で。
- 関数の文法は、渡す前に `pglast` で確かめる（`pip install --break-system-packages pglast`、`pglast.parse_sql` と `pglast.parse_plpgsql`）。

### お金・個人情報
- Stripeの鍵や秘密の値は **チャットにもボードにも書かない**。田岸さんがSupabaseのSecretsに入れる。
- **ライバーさんには、コインの円の値段やカードの手数料を伝えない**（還元率とVコインの数だけ）。
- 運営画面に出るメールアドレスは運営だけのもの。外に出さない。
- 運営・テスト用アカウント（統計から外す）：sinjin.vtuber.lab（Vブイ【公式】）／core.tagishi（ふわ）／haziwoodjapan／drivers.collection.jp／garana.mame（田岸さん本人）。いずれも @gmail.com。足すときは `hq_report` と vv-hq の TESTERS の両方に足す。
- **運営レポートの「OBSを追加した人」**（2026-12-31）：OBSから実際に合図が来た人だけを数える（`overlay_status.first_seen`＝初めてつながった日）。URLを作っただけの人は別の段階。SQLは `supabase/migrations/20261231b_hq_report_obs.sql`。**本番は未実行**（田岸さんが貼り付け待ち）。実行前の画面は「OBS用のURLを作った」と出る。

### 運営用のページはVぶいのサイトに置かない
- 運営レポート → 別リポジトリ **coretagishi-lab/vv-hq**（https://coretagishi-lab.github.io/vv-hq/ ）。
- スカウト管理 → 別リポジトリ **coretagishi-lab/vv-scout**（https://coretagishi-lab.github.io/vv-scout/ 。2026-12-31に画面を作り直して置いた）。
- 以前このリポジトリに report.html を置いて「Vぶいのサイトにはくっつけちゃだめ」と言われた（#385→#386で撤去）。
- そのチャットに vv-hq／vv-scout が入っていないときは、ファイルを作って田岸さんにアップロードしてもらう（「index (1).html」になりがちなので、古いほうを消して名前を index.html に直してもらう）。

### 言葉
- サービス名は必ず **「Vぶい」**（Vブイ・VV と書かない。ただしアカウント名「Vブイ【公式】」はそのまま）。
- LPでは **「Vtuber」**（tは小文字）。
- 田岸さんへの返事は、やさしい日本語・結論から。**倒置法などAIっぽい言い回しは嫌われる**。自然な文で。

---

## 2. どこに何があるか

| もの | 場所 |
|---|---|
| Vぶい本体（1枚のページ・大きな即時関数） | `index.html`（約5,000行） |
| OBSに入れる演出画面 | `overlay.html` |
| サーバーの処理 | `supabase/functions/`（下の表） |
| データベースの変更履歴 | `supabase/migrations/` |
| VtuberのLP（以前の版・「稼げる」寄り） | `vtuber/index.html` → https://vvbuibui.com/vtuber/ |
| VtuberのLP（今の本命・「助けてください」版） | `join/index.html` → https://vvbuibui.com/join/ |
| LPの改行づくり | `scripts/lp-wbr.js`（BudouXで `<wbr>` を入れる） |
| Vtuberごとのページの自動生成 | `scripts/build-vtuber-pages.mjs` と `.github/workflows/vtuber-pages.yml`（3時間ごと・「VTuberのページを自動で更新」のコミット） |
| 規約など | `terms.html` `terms-vtuber.html` `privacy.html` `tokushoho.html` `reward.html` |
| 古い分析ページ | `hq.html`（今の運営レポートは vv-hq のほう） |

### サーバーの処理（Edge Functions）
| 名前 | 役目 |
|---|---|
| `overlay` | OBSの演出画面との連絡（30秒ごとの poll）、OBS連携の状態（status）、Vぶいのコメント、荒らし対策 |
| `gift` | ギフト・チャージ（Stripe）・コメント欄の新着（feed・4秒ごと）・着せ替え |
| `vfeed` | 視聴画面のVぶいコメント欄を開いたときに、それまでの分をさかのぼって返す |
| `earn` | ライバーの収益ページ・紹介・口座登録（Stripe Connect）・払い出し |
| `websub` | YouTubeのプッシュ通知で配信を見つける・配信中の枠を10分ごとに確かめ直す |
| `hq` | 古い分析用 |
| `livefeed` | 配信開始のお知らせ（文字だけのページ・ログイン不要）。VぶいをOBSにつないだライバーの配信を `vv_streams` から直近24時間分返す。ふわが1分おきに見て、新しい配信ID（配信中）があれば田岸さんにリンクつきで知らせる（2026-12-31 田岸さん依頼。ふわ側の見張りの返事待ち） |
| `refcheck` | 招待コードがあるかだけ返す |
| `owner` | 本人確認まわり |

### よく使うテーブル
- `channels`（名鑑。`registered`／`registered_at`／`owner_user_id` が本人登録）
- `streams`（配信。`status` live/upcoming/ended/none、`updated_at`、`embeddable`）
- `overlay_status`（OBSから最後に連絡が来た `last_seen`）／`vv_streams`（VぶいをつないでやったVVの配信）
- `vbui_comments`（Vぶいのコメント・ギフト・救援の行）／`gift_sends`（ギフト。`creator_share` がライバーの取り分、`bonus_coins` はおまけのコイン）／`wallet_lots`（買ったコイン）
- `dm_links`・`dm_messages`（メッセージ）／`dm_welcome_sent`（ウェルカムメッセージ）
- `events`（アクセスの記録。`session_id`＝端末、`meta.v`＝1回の訪問、`meta.st=1`＝運営の端末）
- スカウト管理：`scout_managers`・`scout_targets`・`scout_notes`（直接は読めない。`scout_` の関数だけ）

---

## 3. 壊れやすいところ（実際に起きたこと）

1. **OBS連携の判定は200件ずつ**（#405）。夜は配信中が200チャンネルを超える。サーバーの `status` は1回200件までしか見ないので、`loadOverlayStatus()` で自分のチャンネルを先頭にして200件ずつ分けて聞いている。さらに、1回失敗しても前の状態を残し、最後に確認できてから2分半（`OVL_GRACE`）はつながっている扱い。ここを単純化すると「ピンク枠やVぶいコメント欄が出たり消えたりする」が戻る。
2. **OBSが「つながっている」は、最後の連絡から90秒以内**（overlay の `LIVE_SEC`）。OBSは30秒ごとに連絡してくる。ギフトはOBSがつながっていないと送れない（`not_connected`）。
3. **「配信中」に出すのは、30分以内にYouTubeで確かめた配信だけ**（`isLiveNow`・`LIVE_FRESH_MS`）。埋め込みOFFの配信はどこにも出さない。
4. **配信が削除されたときは、次の確認（最大10分）までホームに残る**。新しい配信ほど上に並ぶので、消された配信が一番上に来やすい。直すなら、プレーヤーのエラー（削除・非公開）でその場で隠す案（田岸さんの返事待ち）。
5. **ホームの並び**：Vぶいをつないで配信中 → 本人登録 → 始めた時間が新しい順。
6. **コメント欄のアイコン**（#405）：Googleのアイコンは `referrerpolicy="no-referrer"` で読む。読めなければ頭文字。自分が先に出した行には、サーバーから届いたアイコンを入れ直す（`vvSetAv`）。
7. **YouTubeの利用枠の節約**：overlay の poll は、配信を始めて5分は10秒ごと、埋め込みOFFは20秒→2分、OBSを開いているだけなら5分ごとに確かめる。むやみに回数を増やさない。
8. **運営レポートは運営・テスト用アカウントを外して数える**。公式アカウントから送ったギフトは、チェックを外さないと出ない（ライバーの収益には入る）。おまけのコインで送ったギフトも、ライバーには7割入る（運営の負担）。
9. **LPの改行**：`<wbr>` を全部消してから `NODE_PATH=…/bx/node_modules node scripts/lp-wbr.js join/index.html`（BudouXを入れておく）。CSSは `word-break:keep-all`。スマホだけの改行は `<br class="sp">`（PCでは消える）。色をつけた語は途中で折り返さない（`display:inline-block`）。字は **Zen Maru Gothic だけ**。
10. **画像**：他人のサムネや有名人の写真は使わない。LPの見本はVぶい自前の画像か、HTMLで作った見本（「イメージ」と書く）。
11. **掲載中のライバーは2種類ある**（2026-12-31 に配信開始のお知らせで失敗）：`channels.status` は `active` と `graduated`（登録者1,000人超）の**両方が掲載中**。「卒業＝引退」ではない。`removed` だけが非掲載。`status = 'active'` だけで絞ると、大きいライバーが漏れる。ライバーをしぼり込む機能を作ったら、必ず両方の種類の本物のチャンネルで確かめる。サイトでは1,000人で分けず全員出す（2026-12-31 田岸さん「全部表示していい」。将来分けるかもしれない）。

---

## 4. 確かめ方

- `index.html` を直したら：一番長い `<script>` を取り出して `node --check`。Playwright（入っている）でローカルの file:// を開き、ネットを止めた状態でエラーが出ないか見る。
- LP：スマホ幅390とPC幅1280で全体のスクショを撮って、改行・はみ出し（横スクロール）を見る。
- 本番の動きは、データベースを読むだけで確かめる（`overlay_status.last_seen`、`streams`、`gift_sends` など）。Edge Functionのログは `function_edge_logs` で見られる。
- 運営レポート：`REPORT_DEMO` に見本のデータを入れて表示を確かめる。

---

## 5. 決まっていること（方針）

- **今は「ライバー集め」が先**。リスナー集めは、Vぶいを使って配信するライバーが20人くらいになってから（`CLAUDE.md` のイベントの目安とも合う）。最初のうちは運営が「最初のリスナー」としてギフトを送る。
- 売り出し方は「稼げる」ではなく「**新人Vtuberが見つけてもらえる場所を一緒に作る／助けてください**」。お願いは1つだけ：「VぶいをOBSに追加して配信してください」。
  - /join/ の流れ：①助けてください ②今の新人Vtuberの現状 ③だから見つけてもらえる場所が必要 ④お願いは1つだけ ⑤機能はもうそろっている ⑥力を貸してください。
  - 文字原稿（田岸さんが直す用）：https://docs.google.com/document/d/18Q0sHRJLWb4JukVyaBFnqJjZJZvPx-8QYQgkgfl9rBU/edit
  - 計測は `land=lp_join`。運営レポートのLPの欄は今 `lp_vtuber` しか数えていない（足すには hq_report と vv-hq の両方を直す）。
  - **LPのヒートマップ**（2026-12-31）：`js/lp-heat.js` が /vtuber/ と /join/ の押した場所・見た時間・どこまで見たかを events（kind=`lp_heat`）に記録。集計は `hq_heat`（`20261231c_hq_heat.sql`）、見る場所は vv-hq の「ヒートマップ」。`?heat=1` は vv-hq が枠の中に開く下敷き用で、記録しない。区画（section など）の並びやクラス名を変えると新しい図として数え直しになる。新しいLPに付けるときは、記録の中で `window.LPH = { log, p }` を置き、最後に lp-heat.js を読み込み、vv-hq の `LP_PATH` に足す。
- ショート動画も同じ流れ（同接1人 → 見つけてもらえない → お願いは1つだけ → 助けてください）で作る予定。
- 新しく登録したVtuberには、公式アカウントからウェルカムメッセージが1回届く（`20261224_vt_welcome_dm.sql`）。

---

## 6. 最近の変更（2026-12-22〜27）

- #389〜#398 /vtuber/ のLP（パステル・ストーリー型）
- #399 Vtuber登録のウェルカムメッセージ
- #400〜#404 /join/ のLP（「助けてください」版まで作り直し）
- #405 ピンク枠・Vぶいコメント欄のちらつき、コメントのアイコンを修正
- #406 運営レポートに「今日」「昨日」（日本時間0時で切り替え）。SQLは12/31に本番で実行済み、画面は vv-hq #1 で反映
- #407 スカウト管理のデータベース（`20261227_scout.sql`）。SQLは12/31に本番で実行済み（テスト用には入れていない）

---

## 7. まだ終わっていないこと・返事待ち

- **配信の道具（テストサイトだけ・2026-12-31）**：週間予定表・カウントダウン・お品書き・お知らせの帯。設定（⚙）のOBS連携の中の「機能を追加する」バナー →小さい別ウィンドウ（`tools-window.html`）で、見本と説明を見て「OBSに追加」を押すとOBSに入る。配信中の操作もこの窓で行う（田岸さん：配信中にVぶい本体を開くと大きくてじゃま）。ログインしていないテストサイトでは、マイの下にも同じバナーを出す。
  - 画面：`js/vv-tools.js`（別ウィンドウの中身・OBSへの追加）、`js/vv-tools-def.js`（道具の定義と描き方）、`tools.html`（OBSに入れる画面）。`index.html` は `TOOLS_ON`（今は `IS_TEST`）で出し分け。
  - データ：`20261231_vv_tools.sql`（表 `vv_tools`、関数 `tool_get`・`tool_save`）。**テスト用データベースにだけ入れた。本番に出すときは先に本番でも実行する。**
  - テストサイトではログインなしでも「見本のライバー」（チャンネル `UC_TEST_SAMPLE_LIVER01`、カギ `sample-test-liver`。テスト用データベースだけ）で試せる。
  - ストア（売り買い・絵師・トレカ）は、人が増えてから（田岸さん決定）。
- **テスト環境と本番の差（2026-12-31 に照合）**：テストはGoogleログインがオフ（だれもログインできない）。`owner`・`earn` 関数が古い（プロフィールの文字数、収益画面・口座登録）→ 12/31にそろえた。`push`・`listen`・`hq` も中身が違う。運営用の `hq_report`・`scout_` は入れていない。定期実行はわざと入れていない。それ以外の表・関数・権限はそろえた。
- **スカウト管理**：画面は vv-scout に置いた。残りは田岸さんの設定（GitHub Pages をオン、Supabaseのログインの戻り先に vv-scout のURLを追加）。決めてもらうこと：①マネージャーの報酬の基準 ②成績をお互いに見せるか ③メモに連絡先を書いてよいか。紹介リンクとマネージャー別の成績は、それが決まってから。
- 消された配信をその場で隠す修正（返事待ち）。
- 運営からのギフトだけを運営レポートに別枠で出す案（返事待ち）。
- リスナー向けLP（文案だけ出して、まだ作っていない）。
- 創設メンバーバッジ、「Vぶいから来た人数」の表示、OBSの演出がYouTubeのチャットに反応する案、発掘ナンバー（公開前に特許の出願を確認）——いずれも提案だけ。
- 通しテストのチェックリスト（Claude Doc）：3-01（配信開始）から先が未実施。12/10に作ったので、今の画面と合わない項目がある（例：視聴画面のタブは今「Vぶい／YouTube／ランキング」）。
