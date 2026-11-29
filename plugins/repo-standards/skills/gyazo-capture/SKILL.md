---
name: gyazo-capture
description: "GUI を伴う作業 (画面・見た目・動き・操作手順) を Issue・PR に記録するとき、スクリーンショットやアニメーション WebP を Gyazo にアップロードして URL を得る (リポジトリに画像をコミットしないため)。ドキュメント本文に載り続ける画像の作法 (台帳・追記型・鮮度検査) と、証跡を CI で回す形も扱う。Use when a screenshot, animated WebP or GIF, or other visual evidence needs to be attached to a GitHub issue or pull request, when README or docs embed images, when setting up CI that captures or requires visual evidence, or when Gyazo is down (upload returns 5xx, returned URLs are 404) and the evidence has to go to GitHub attachments instead. Do not use when the current repository ships its own visual-evidence skill under .claude/skills/ — use that one."
allowed-tools: "mcp__gyazo-mac__gyazo_list_capturable_windows, mcp__gyazo-mac__gyazo_get_captured_image"
---

## リポジトリの規約が先に立つ

撮る前に、作業中のリポジトリの `CLAUDE.md` / `AGENTS.md` と `.claude/skills/` を見る。`CLAUDE.md` が `@AGENTS.md` の 1 行だけなら、AGENTS.md の方を読む。

- **自前の証跡スキルがあれば、そちらを使う** (例: mokume の `.claude/skills/visual-evidence/`)。このスキルは使わない
- 規約が上げ先・形式・必須の証跡・Gyazo が落ちたときの退避先を定めていれば、そちらに従う。このスキルは、規約が定めていない部分だけを補う
- どちらも無ければ、以下の既定どおりに進める

## 何を載せるか

- **見た目が変わる / 見た目を説明する** → 静止画。画面そのものは A で撮る
- **動きが分からないと正誤を判定できない** (アニメーション・遷移・ドラッグ等のインタラクション・時間依存の描画・進行してはじめて出る不具合) → **静止画に加えてアニメーション WebP**。B で載せる
- 動きは静止画の置き換えではなく**併載**。差分の精査は静止画の方が向く
- **CLI / TUI の出力は画像ではなくテキストで載せる**。検索に引っかかり・差分が取れ・トークンが安く・写り込みが構造的に起きない。全画面の TUI (fzf など) も、Terminal.app なら `osascript -e 'tell application "Terminal" to get contents of selected tab of front window'` で配置ごと読める (落ちるのは色だけ)。色やレイアウトの崩れそのものが論点のときだけ画像にする
- **その PR / Issue でだけ見せる**なら A・B。**ドキュメント本文に載り続ける**なら C (作法が違う)。証跡を運任せにせず回し続けるなら D。**Gyazo が落ちているとき**は E (GitHub の添付へ退避する)

## A. 画面を撮る (MCP)

1. **何を撮るか決める。ウィンドウ単位が既定** (全画面は他アプリの内容・通知・個人情報が写り込む)

   ```
   gyazo_list_capturable_windows     # windowId / アプリ名 / タイトルの一覧
   gyazo_capture_and_upload_window   # windowId を指定して撮る
   ```

2. アップロードの完了を**待ってから** URL を取得する。投入から取得まで **30〜60 秒**は見込む (回線が細いと数分かかる)。待たずに呼ぶと未完了が返るだけで、そのぶん画像取得のコストだけ払うことになる

   ```
   gyazo_get_captured_image
   ```

3. 返った URL が**引けることを確かめてから** (B-2 の末尾)、`![説明](URL)` の形で Issue・PR の本文に貼る。何の画面か・どこを見てほしいかを本文で補う (画像だけでは検索に引っかからない)

## B. 手元のファイル (動き・画像) を載せる

MCP のツールは画面キャプチャ専用で、**手元のファイルを上げる手段がない**。Upload API を直接叩く。

1. **アニメーション WebP を作る。アプリ・ライブラリ自身が吐いたフレームから作るのが既定** (連番 PNG・フレームダンプ → `img2webp`)。画面収録と違い、他アプリの映り込みもウィンドウ位置への依存もない。目安は幅 720 / 15fps / 3〜6 秒

   ```bash
   img2webp -loop 0 -d 67 frames/frame.*.png -o motion.webp
   ```

   `-d` はフレーム間隔 (ミリ秒。15fps なら 67)。**`img2webp` の既定は可逆で、1 ビットも劣化しない。証跡はこの既定のまま作る** — `-mixed` (フレームごとに可逆 / 非可逆を選ばせる) と `-lossy` は付けない。証跡の価値は「元の絵に無いものが足されていないこと」にあり、非可逆の段差は描画の不具合と見分けがつかない。mokume では `-mixed` で束ねた 90 フレームが全部非可逆側へ倒れ、淡い階調が 16px の段差に置き換わって、正しく描けている絵が壊れて見えた ([mokume-metal/mokume#369](https://github.com/mokume-metal/mokume/issues/369))。

   **大きすぎるときは、可逆の枠内で落とす** — `-near_lossless` は可逆圧縮の中で値を丸めるだけなので段差が出ない。それでも収まらなければ**短くする / 幅を落とす**。`-mixed` へ戻る段は作らない:

   ```bash
   img2webp -loop 0 -near_lossless 60 -d 67 frames/frame.*.png -o motion.webp   # 最大誤差 2 階調
   ```

   **目安は 4MB。** Gyazo の上限 (40MB) より先に、GitHub の camo が詰まる — 外部画像は camo 経由で配信され、5,242,880 バイトを超えると 404、その手前でも大きいと途中で切られ、切れた側が長期間キャッシュに残る (mokume#369 で 4.6MB が 3.4MB で切れ、3.7MB は無事だった)。

   **GIF ではなく WebP なのは、同じ絵なら劣化しないか、同じ劣化で済む大きさが小さいから** (2026-09-27 実測。720x405・15fps・45 フレーム。誤差は原本の連番と画素ごとに突き合わせた):

   | 素材 | GIF (`palettegen` + `paletteuse`) | WebP 可逆 (既定) | WebP `-near_lossless 60` | WebP `-mixed` (使わない) |
   |---|---|---|---|---|
   | 滑らかなグラデーション (ffmpeg `gradients`) | 163KB / 最大誤差 1 | **90KB / 誤差なし** | 112KB / 最大 2 | 21KB / **最大 31・3.7% の画素が 4 階調以上ずれる** |
   | 色数の多い絵 (ffmpeg `mandelbrot`) | 6.8MB / **最大 178・46% の画素が 4 階調以上ずれる** | 11.3MB / 誤差なし | **8.2MB / 最大 2** | 1.3MB / **PSNR 22.1・最大 255** |

   GIF は 256 色パレットに落とすため、色数が多い絵で目に見えて劣化する。**色数の多い絵は可逆だと大きくなりやすい**ので、上の 4MB を超えたら `-near_lossless` → 短くする / 幅を落とす、の順に下げる。GitHub は camo 経由でも WebP を**バイト同一のまま**配信する (sha256 一致を実測)。

   幅を変えたいときは ffmpeg で連番を縮めてから渡す:

   ```bash
   ffmpeg -y -i frames/frame.%04d.png -vf "scale=720:-1:flags=lanczos" small/f.%04d.png
   ```

   GUI の操作そのものを見せたいときだけ画面収録に落とす (Gyazo GIF アプリはエージェントから駆動できないのでユーザーへ依頼、`screencapture -V` は映り込みの確認が要る)

2. **アップロードする**。返り値 `url` (`https://i.gyazo.com/<id>.webp`) をそのまま貼る。GitHub は外部画像を camo 経由で配信するが、アニメーションは保たれる

   ```bash
   curl -s -F "access_token=$(secret-read "${GYAZO_TOKEN_REF:-gyazo-token}")" \
     -F "imagedata=@motion.webp" -F "title=<何の動きか>" https://upload.gyazo.com/api/upload
   ```

   **返った URL は必ず引いて確かめる。** upload が通っても URL が読めるとは限らず、Gyazo の障害は**「貼ったつもりで死んでいる」**形で現れる (上げた側は成功していて、気付けるのは引いたときだけ)。`i.gyazo.com` は転送を挟まず画像を直接返すので HEAD でよい:

   ```bash
   curl -sI "$GYAZO_URL" -o /dev/null -w '%{http_code}\n'   # 200 でなければ E へ
   ```

   **1 ファイル 40MB が上限** (2026-08-22 実測。38.3MB は通り、40.5MB は `413 Request Entity Too Large`)。ただし GitHub へ貼るなら、先に詰まるのは camo (B-1 の 4MB の目安) である。Gyazo は**縮小も再エンコードもしない** — 5250x5250 / 38.3MB がそのまま配信されることを確認済み。

3. **動きのすぐ近くに、何を撮ったのか・何を意図したのかをテキストで書く**。フレームの中身を後から人間が検める代わりの記録なので、**撮影範囲 (どのウィンドウ・どの画面か)** と **どの操作の何秒間で、どこを見てほしいか**の両方を書く

   ```markdown
   ![ドラッグ中のスナップ挙動](https://i.gyazo.com/<id>.webp)

   撮影範囲: `metaphor watch` 実行中のスケッチウィンドウのみ (他アプリ・通知は含まない)。
   意図: ドラッグ開始からグリッドにスナップするまでの約 4 秒。カーソル追従が 1 フレーム遅れる点を見てほしい。
   ```

## C. ドキュメント本文に載り続ける画像

B との違いは**寿命**。README・docs・チュートリアルに載り続けるものは、貼って終わりにせず次の 3 つを持たせる。

1. **アセットは不変・追記型**。撮り直しは新規アップロード + URL 更新で、古い URL は消さない (過去のリビジョンを開けば当時の絵が出る)
2. **台帳を持つ** (`manifest.json` 等)。何を・どのソースから撮ったかを記録し、**本文の画像行は撮影スクリプトが書き戻す** — 手で URL を書くと、撮り直しのたびに本文と画像の対応が腐る
3. **鮮度検査を入れる**。台帳へ撮影時のソースの指紋を残し、現在のソースと突き合わせると「コードを変えたのに撮り直していない」を機械で捕まえられる。**画像そのものは比較しない**ので、GPU も撮影環境も要らない CI で走る

**リポジトリ内が正しい置き場になることもある** — 実行結果画像が回帰検出の資産を兼ねる、配布物やアプリのアセットである、など。そのときは**理由を CLAUDE.md か ADR に書く** (書いていないと、次の監査で「外部化していない」と指摘され続ける)。

実例は metaphor の `.claude/skills/shots/` (DocC リファレンス / チュートリアル / Examples の 3 用途。Examples だけリポジトリ内に置く判断とその理由まで書かれている)。

## D. 仕組みにする

証跡は「気付いた人が貼る」運用だと必ず抜ける。**squash merge ではブランチが消え、PR 本文が唯一の記録**になり、マージ後には足せない。リポの性質に合う方を CI へ入れる。

**a. 撮れるものは CI に撮らせる** (E2E があるリポ)。E2E が画面を撮り、CI が Gyazo へ上げて PR にコメントする。何を撮ったかの対応表は spec 側の manifest に持たせ、二重に持たない。トークンはリポジトリシークレット (`GYAZO_ACCESS_TOKEN`)、**無ければ黙って省いて CI は止めない** — 証跡は在れば助かるもので、無いことが CI を止める理由にはならない (fork からの PR にはシークレットが渡らないので、この分岐は必ず要る)。実例は p5stage の `.github/workflows/ci.yml`

**b. 撮れないものは、証跡が無いことを落とす** (手元でしか撮れないリポ)。見た目に効くパスを触った PR の本文に画像が 1 枚も無ければ落とす。要点は 3 つ:

- **対象パスは実績で決める**。過去の PR を「絵が変わった / 変わらなかった」で仕分け、*たいてい*変わるディレクトリだけを載せる。「変わり*うる*」まで広げると、ラベルで素通しする習慣がつく
- **逃げ道はラベルにする** (`no-visual-change`)。「本当に絵は変わらない」という判断が PR に残る。無言で通せる逃げ道は作らない
- **必須ジョブの中に置く**。auto-merge は必須チェックが緑になった瞬間にマージするので、必須でないジョブが赤くても誰も見ない

実例は metaphor の `scripts/require-visual-evidence.py` (標準ライブラリのみ。本文とラベルは実行時に API から読むので、直した後は `gh run rerun --failed <run-id>` だけで通り push が要らない)。

## E. Gyazo が落ちているとき — GitHub の添付へ退避する

上げ先が Gyazo 1 本だと、**そこが落ちた瞬間に絵の要る PR が出せなくなる** (視覚証跡を必須にしているリポでは merge もできない)。2026-09 に実際に倒れ、複数のリポで PR が止まった (#194・#200)。

**見分け方** — 権限でも回線でもないことを数秒で切り分ける:

| 引くもの | 平常 | 落ちている (2026-09 の実測) |
| --- | --- | --- |
| `curl -s -o /dev/null -w '%{http_code}\n' -X POST https://upload.gyazo.com/api/upload` (トークン無し) | **400** (トークンが無いと断る = 生きている) | **502** |
| 上げて返った URL (`curl -sI`) | 200 | 404 |
| `https://gyazo.com/` の `<title>` | 通常の題 | `Gyazo - Under Maintenance` |

**落ちていれば、指示を待たずに退避路へ切り替える。** GitHub には添付の API が無い (REST にも GraphQL にも口が無い) ので、**ブラウザを操作できる有人のセッションでだけ**通る。

- 要るもの: GitHub にサインイン済みで、**ページの `input[type=file]` へ手元のファイルを渡せるブラウザ道具** (Claude in Chrome の `file_upload` など)。サインインしていない埋め込みのブラウザや、ファイルを渡す口の無い道具では通らない
- 形式: PNG・アニメーション WebP・mp4 がそのまま通り、**原本と SHA-256 まで一致する**。動きも B と同じ WebP でよい (束ね直しは要らない)。camo を通らないので B の「camo が途中で切る」心配は無く、効くのは GitHub の上限 (画像と GIF 10MB・動画 10MB (有料プランのリポは 100MB)・その他 25MB)
- **無人セッションでは通らない**。Gyazo も落ちていて証跡を残せないなら、PR 本文にそう書いて Draft に落とし、有人のセッションへ返す

**上げる** (5 手):

1. **入力欄を用意する**。PR のコメント欄は `input[type=file]` を持つ (`id="fc-new_comment_field"`) ので `find` で参照を取る。Issue のコメント欄 (新 UI) は押すまで入力欄が DOM に無いので、自分で置く:

   ```javascript
   const staging = document.createElement('input');
   staging.type = 'file';
   staging.id = 'evidence-staging-input';
   staging.setAttribute('aria-label', 'evidence staging file input');  // find が拾えるように
   staging.style.cssText = 'position:fixed;top:0;left:0;z-index:99999;background:#fff';
   document.body.appendChild(staging);
   ```

2. **その欄へファイルを渡す** (ブラウザ道具の file upload)。1 回に複数枚まとめて渡せる
3. **自分で置いた欄を使ったときだけ**、コメント欄へ `paste` を合成して渡し直す (`fc-new_comment_field` は GitHub 自身の受け口なので要らない):

   ```javascript
   const carrier = new DataTransfer();
   carrier.items.add(document.getElementById('evidence-staging-input').files[0]);
   const area = document.querySelector('textarea');
   area.focus();
   area.dispatchEvent(new ClipboardEvent('paste', {clipboardData: carrier, bubbles: true, cancelable: true}));
   ```

4. 数秒おいて、コメント欄の値から URL を取り出す。画像は `<img … src="https://github.com/user-attachments/assets/<uuid>" />`、動画は裸の URL 1 行で入る。**値を丸ごと返さず、`src` と `alt` だけを正規表現で抜いて返す** — 何枚も上げると道具の出力が途中で切れ、最後の数枚の URL を失う
5. 置いた欄を外し、**下書きを空にする** (本文の投稿は別に行う)

**URL は投稿して初めて公開される。** 貼っただけでは上げた本人のセッションからしか読めず、無認証で引くと 404 になる。**公開されるのは、その URL が新しく投稿されたコメントに現れたとき**で、PR 本文の編集では公開されない。だから順序は:

1. コメント欄で上げて URL を得る
2. **その URL を含むコメントを投稿する** (Issue でも PR でもよい — 添付はスレッドに縛られない)
3. PR 本文へ載せたいなら、同じ URL をそこへ書く。PR を作る前に 2 を済ませておけば、最初から URL 入りの本文で作れる (本文を後から書き換えると CI が回り直すリポもある)

投稿直後の 404 は「失敗」ではなく「まだ」で、数十秒おいて引き直す。

**検算は GET で追って、原本とバイト数を突き合わせる。** 添付は署名付き S3 への 302 で、その先は GET 用に署名されているので **HEAD は 403 で弾かれる** — `-sI` で打つと、公開済みの添付が失敗に見える:

```bash
curl -sL "$ATTACHMENT_URL" -o pulled -w '%{http_code} %{size_download}\n'   # 200 と原本と同じバイト数
shasum -a 256 pulled "<上げた原本>"                                        # 強めるなら
```

**使えない場面**:

- **C (ドキュメント本文に載り続ける画像) には使わない。** GitHub の添付は同じ絵でも毎回別の URL を返すので、「同じ中身なら同じ URL」という Gyazo の性質に乗った台帳・鮮度検査が成り立たない。C は Gyazo が戻るまで待つ
- **消す口が無い。** 本文から URL を外しても添付は残り、URL を知っていれば引ける。送る前の写り込みの確認が唯一の防壁になる

**通らない道**: クリップボードに載せて `cmd+v` を合成する形は、道具によっては合成したキー入力がブラウザの貼り付けを起こさず、欄が空のまま (エラーも出ない) になる。バイト列を JavaScript のソースへ書き写す形は、大きな文字列が道具の引数の途中で欠ける。**手元のバイト列をページへ運ぶのは `input[type=file]` へ渡す 1 手に寄せる。**

**Gyazo が戻るまで、テキストで残せるものはテキストで残す** (CLI / TUI は「何を載せるか」のとおり)。退避路で上げた証跡は、戻った後に Gyazo へ上げ直す必要は無い (PR / Issue の一回限りの証跡なので)。

## 守ること

- **外部サービスへの送信になる**。静止画は撮る前に、画面に秘密情報・個人情報・実データが写っていないか確かめる。判断がつかなければユーザーに確認する
- **動きの証跡はフレームを読み込んで検めない** (全フレームの画像読み込みはトークンが高く、写り込みの確率に見合わない)。代わりに B-3 のとおり**撮影範囲と意図をテキストで残す**。写り込みが後から見つかったときは、ユーザーが Gyazo 側で当該画像を削除して対処する
- アクセストークンは **`secret-read` で都度読む** (`op read` を直接呼ばない)。値を出力させない・平文の環境変数として常駐させない・チャットに貼らせない。環境変数に持たせてよいのは**役割名** (`GYAZO_TOKEN_REF`。既定は `gyazo-token`) だけ。役割にどの項目を充てるかは、各自の 1Password でその項目に**タグ `secret-read/gyazo-token`** を付けて決める — 保管庫や項目の名前は人ごとに違うので、`op://` の参照をスキルや成果物に書かない。`secret-read` は 1Password から読んだ値を macOS Keychain にキャッシュするので、**1Password がロックされていても無人セッションが止まらない**。キャッシュしてよい役割は setup の `secret-cache-allowlist` が決めており、SSH 鍵やアカウント認証は載らない。`op://` の参照を直接渡すとキャッシュされず、無人セッションはロック解除の承認待ちで止まる
- **`gyazo_get_captured_image` は URL と画像そのものを返す**。画像の読み込みはトークン高コストなので、URL が目的なら**呼び出しは 1 回に留める** (待ちが必要でも連打しない)
- 完了済みのキャプチャが複数あるとまとめて返る。狙った 1 枚だけが欲しいなら、キャプチャ → 取得を 1 セットずつ行う
- **リポジトリに画像・動きの証跡をコミットしない** (容量を圧迫する)
- frontmatter の `allowed-tools` に載せてあるのは読み取りの 2 つ (`gyazo_list_capturable_windows` / `gyazo_get_captured_image`) だけ。**`gyazo_capture_and_upload_*` を載せていないのは意図的**で、アップロードは外部サービスへの送信であり、写り込みの確認 (上記) を人間が飛ばせなくするため。頻度も 1 作業あたり 1〜2 回で、確認が作業の妨げにならない

## うまくいかないとき

- **`No windows found`** — Gyazo Menu.app と MCP サーバーが両方起動していても返ることがある。macOS の画面収録の許可が MCP サーバーに無いのが原因。システム設定 > プライバシーとセキュリティ > 画面収録 で Gyazo を確認する。**許可の付与は GUI 操作なので代行せず、ユーザーへ依頼する**
- **取得結果が空 / 「まだ完了していない」旨が返る** — アップロードが未完了なだけ。**間隔を空けて**もう一度呼ぶ (画像が返るコストがあるので連打しない)。**`gyazo_list_capturable_windows` がウィンドウを返せている = 画面収録の許可は足りている**ので、ここで権限を疑わない (許可が無ければ上の `No windows found` が返る)。数分待っても返らないときは回線の遅さを疑い、ユーザーへ**権限ではなく状況**を伝える
- **`1Password にタグ secret-read/gyazo-token の付いた項目が無い`** — 役割に充てる項目が決まっていない。1Password で Gyazo のトークンを持つ項目にタグ `secret-read/gyazo-token` を付ける (値は項目の credential フィールドから読まれる)。**タグの付け替えは GUI 操作で、人の 1Password なのでユーザーへ依頼する**。複数の項目に付いていると「〜件ある。1 件に絞る」と名乗るので、1 件に絞る。状態は `secret-read --check` で値を出さずに確かめられる
- **`secret-read: command not found`** — setup リポジトリの `bin/` が PATH に無い。原因は `echo "$GYAZO_TOKEN_REF"` の結果で分かれる:
  - **参照は入っているのに PATH にだけ無い** — Claude デスクトップアプリが、zshenv を張る前 (または変える前) の PATH を持ち続けている。アプリは起動時の PATH を保持し、Bash ツールのシェルスナップショットが zshenv の後でそれを書き戻すので、変数は届いても PATH の追加だけが消える (setup#154)。symlink を張り直しても直らない。**恒久対処はアプリの再起動**で、セッションが落ちるのでユーザーへ依頼する
  - **参照も空** — zshenv 自体が読まれていない。`ansible-playbook playbook_sillicon_mac.yml --tags zshrc` で symlink を張り直す

  どちらでも、その場で続けたいときは順に:
  1. **絶対パスで呼ぶ** — `~/.setup/bin/secret-read "${GYAZO_TOKEN_REF:-gyazo-token}"`。実体はここにあるので、PATH が通っていないだけならこれで足りる。**Keychain キャッシュが効くので 1Password のロックに依存しない**
  2. setup リポジトリ自体が無い環境のときだけ `op read` へ読み替える (参照は手元の 1Password の項目から自分で組む。スキルには書かない)。**1Password のロック解除が要るので、無人セッションでは承認待ちで止まる** (実際に 2 分ハングした事例がある)。最後の手段として扱う
- **アップロードが `unauthorized`** — まず `secret-read --refresh "${GYAZO_TOKEN_REF:-gyazo-token}"` を試す (Gyazo 側でトークンを作り直したのに Keychain のキャッシュが古いままだと、これで直る)。それでも通らなければトークン自体を発行し直す。`https://gyazo.com/oauth/applications` (要ログイン) でアプリを登録して発行する。OAuth フローは不要で、developer ページで出せるトークン 1 本でよい
- **動きはアニメーション WebP で載せる。mp4 は経路が無い** (2026-08-22 実測)。MCP 側に動画キャプチャは無く、**Gyazo の Upload API は mp4 を `400 Not an Image` で拒む — Pro アカウントでも同じ**。GitHub 側も外部 URL の mp4 は貼れず、`<video>` タグは**属性ではなく要素ごと**サニタイズで消える (Markdown の `![](...)` に mp4 を渡すと camo が画像として扱い、壊れた画像になる)。GitHub が再生するのは Issue / PR へ**直接アップロード**した mp4 だけで、そこへは公式 API が無く、E のブラウザ経由でだけ上げられる。動きの既定は WebP のままでよい
- **アップロードが 5xx を返す / 返った URL が 404 / キャプチャが何分も完了しない** — まず E の「見分け方」で Gyazo 側の障害かを切り分ける。トークン無しの POST まで 5xx なら権限でも回線でもないので、トークンの作り直しや権限の確認に時間を使わず E へ切り替える
- **貼った動きに四角い段差が見える / 淡い階調が消えている** — `-mixed` か `-lossy` で束ねている。可逆 (既定) で束ね直す (B-1)
- **貼った絵が表示されない / 動きが途中で止まる** — camo で詰まっている。5MB 超なら 404、その手前なら途中で切れた版がキャッシュに焼き付いている。**Gyazo の URL を直接叩くと取れてしまうので気付きにくい。** 小さくして上げ直す (URL が変わるので貼り直しまで面倒を見る)
- **退避路で上げた URL が、投稿したのに 404** — 数十秒おいて引き直す。それでも 404 なら、その URL を含むコメントをまだ投稿していない (PR 本文へ書いただけでは公開されない)
- **退避路の検算が 302 / 403** — 公開はされていて、打ち方が合っていない。`curl -sL` (GET で追う) で打ち直す。これを「上がっていない」と読んで Draft に落とさない
- **注入した入力欄が `find` で見つからない** — `aria-label` を付けていない。画面外や `display:none` にも置かない
- 上記で解決しないこのスキル自体の不具合・使いにくさは、report-issue スキルで shinyaoguri/claude-plugins へ気軽に起票する (Gyazo アプリ本体の不具合は起票せずユーザーへ報告)

## 前提

- macOS は Gyazo v9.9.0 以降 / Windows は v5.8.0 以降。MCP サーバーの登録は setup の `tasks/claude.yml` が行う (バイナリは cask の gyazo が入れる)
- 開発者向けプレビュー版のため仕様変更の可能性があり、公式サポート対象外
- E はブラウザを操作できる有人のセッションと、GitHub にサインイン済みで `input[type=file]` へファイルを渡せるブラウザ道具が要る。秘密は要らない
- B は `img2webp` (連番から動きを作る場合。`brew install webp`) と `secret-read` を使う。幅を変えるときだけ `ffmpeg` も要る。`secret-read` は setup リポジトリの `bin/` にあり、zshenv が PATH へ通す (値は macOS Keychain から読み、**キャッシュが無いときだけ** `op` = 1Password CLI を呼ぶ)
