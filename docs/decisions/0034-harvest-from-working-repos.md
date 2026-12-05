# 0034: 開発中のリポで育った知見は、読んだ位置を台帳に持って週次で遅れを検知し、台帳を進める PR で取り込む

- **状態**: 採用 (2026-12-05, Issue [#233](https://github.com/shinyaoguri/claude-plugins/issues/233))

- **文脈**: 開発のやり方は、このリポで生まれるのではない。実際に開発しているリポで育つ。mokume は ADR を 45 本持ち、トリアージを唯一のゲートにする・バグを破られた約束として扱う、などを決めている。リポ固有のスキル (bug-refute 88 回 / stock-triage 37 回。[#217](https://github.com/shinyaoguri/claude-plugins/issues/217) 時点の起動回数) は、このリポの主力スキルと同じ水準で使われている。

  知見をこのリポへ取り込む経路は 2 つしか無かった。

  - **事故からの起票**: mokume で道具が壊れて report-issue で起票し、こちらで直す。worktree-guard の移設や、gyazo-capture の `-mixed` 禁止がこの経路で入った
  - **依頼を受けて行う全体レビュー**: [#179](https://github.com/shinyaoguri/claude-plugins/issues/179) と #217

  前者は失敗しか運ばない。後者は依頼が無ければ回らない。定期の見直し (月次の portfolio-review) は、一度も回らないまま [0029](0029-measure-what-the-standard-installs.md) で廃止された。登録が人任せで、回らなくても誰も気付かなかったからである。

  その結果、実害が出始めていた。dropcaster は mokume の `bug-refute` / `stock-triage` / `visual-evidence` を `.claude/skills/` へコピーし、3 本とも 167〜354 行食い違っている。片方で得た改良がもう片方へ届いているかを判断した記録は無い。

- **決定**:
  1. **読んだ位置を台帳 [harvest-ledger.json](../../harvest-ledger.json) に持つ**。取り込み元ごとに、どこを見るか (`watch`: ADR・リポ固有スキル・規約ファイル) とどこまで読んだか (`reviewed_against`: 既定ブランチのコミット SHA) を記録する。取り込みの判断は `decisions` に残す。判断は `plugin` / `template` / `stay` / `reject` / `pending` のいずれかで、`pending` には追跡する Issue が必須。取り込み元は公開リポに限る (CI の `github.token` で読め、リポ名を Issue に出してよいため)。最初は #217 で作業量の多かった mokume / dropcaster / typedcode の 3 本
  2. **遅れは週次の freshness で [scripts/check-harvest.sh](../../scripts/check-harvest.sh) が検知する**。検知するのは次の 3 つ:
     - **読み残し**: watch に当たるコミットが台帳の位置より後にあり、最も古いものから `grace_days` (30 日) を過ぎた。日数は台帳を読んだ日でなく、変更の古さで数える。変更が無ければ何年でも鳴らない
     - **分岐したコピー**: 同名の `.claude/skills/<name>/` が 2 つ以上の取り込み元にあり、判断が無い
     - **前提が崩れた**: 台帳の位置が既定ブランチの祖先でない

     PR CI には置かない。取り込み元への push で、このリポの PR が赤くなってはいけないためである ([0027](0027-intents-ledger-cross-repo-coverage.md) 決定 2 と同じ理由)
  3. **検知を消せるのは、台帳を進める PR だけにする**。その手順は、このリポ固有のスキル `.claude/skills/harvest/` が持つ (#179・#217 のやり方を手順にしたもの)。台帳の位置を進めずに freshness の Issue を閉じても、翌週また出る。これが portfolio-review に無かった閉じる輪で、[0028](0028-detection-needs-closure.md) の基準を満たす
  4. **振り分けは [0021](0021-three-layer-placement.md) に従う**:
     - 汎用の**道具**は、プラグイン (`plugin`) へ入れる
     - **規約** (リポがどう進めるか) は、プラグインで判定させない。repo-bootstrap の雛形の既定 (`template`) として配り、各リポが自分の規約として持つ ([#206](https://github.com/shinyaoguri/claude-plugins/issues/206) と合流する)
     - リポ固有の事情に依るものは、取り込み元に残す (`stay`)

- **影響**:
  - [0029](0029-measure-what-the-standard-installs.md) 決定 6 は、統廃合の判断を「必要になったときに `plugin-proposal` で起こす」とした。取り込み元の側から来る候補については、この台帳がその「必要になったとき」を週次で知らせる。このリポの中の統廃合は、引き続き 0029 のとおり
  - 取り込み元を足すときは、台帳に 1 項目足し、`reviewed_against` を「読み終えた位置」にする。読まずに先頭へ合わせると、検知を黙らせるだけになる。そうするなら、その旨を `review` の Issue に書く
  - 非公開リポは取り込み元にできない。必要になったら、トークンの置き場とリポ名の扱いを別途決める
  - 判断の中身 (何を取り込んだか) は `decisions` と、その `ref` の Issue が持つ。台帳はどこまで読んだかの記録であって、取り込んだ物の一覧ではない
