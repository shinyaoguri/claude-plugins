# 0035: 作業キューの状態は印 2 つと任意の宣言 1 つで表し、見た目ではなく仕組みを監査する

- **状態**: 採用 (2026-12-06, Issue [#242](https://github.com/shinyaoguri/claude-plugins/issues/242))

- **文脈**: 同じリポで複数のエージェントが並行して動くと、各セッションは「どの Issue に着手できて、どれが作業中で、どれがまだ議論が要るか」を見分ける必要がある。そのための部品は揃っていたが、ばらばらだった。

  - トリアージ印 `verify: triaged` は plan-pass フックが読み、名前を `RS_PLAN_PASS_LABEL` で持っていた
  - 着手印 `status: in progress` は `rs-inflight.sh` が名前を決め打ちで持ち ([#237](https://github.com/shinyaoguri/claude-plugins/issues/237))、next-task の手順書が色・説明をべた書きして作っていた。グローバルの AGENTS.md も「無ければ作る」とだけ書く。結果、リポごとに印の見た目がずれていた (claude-plugins は `#0052CC`、mokume は `#fbca04`)
  - open な Issue を状態ごとに分ける道具は無く、next-task の手順書が LLM に組ませていた。mokume だけが `scripts/ready-queue.sh` で決定論的に分けていた
  - `repo-standards.json` にラベルの項目は無く、監査は何も見ていなかった

  #242 の最初の問いは「着手印の色・説明のずれを監査で揃えるか」だった。揃えても判定には効かない。一方で、本当に確かめたいのはその手前の「エージェントが状態を 1 回で見分けられる状態になっているか」だった。

- **決定**:
  1. **状態は印 2 つで表す**。トリアージ印 (着手できる) と着手印 (作業中)。**「議論が要る」に専用の印は作らず、どちらの印も無い open な Issue とみなす** (未トリアージを含む)。印を 2 つに保ち、トリアージで付ける手間を増やさない。代わりに、まだ誰も見ていない Issue と人の判断待ちは区別しない
  2. **印の名前は 1 か所で解決する** (`rs-work-queue-marks.sh`)。優先順は 環境変数 > リポの任意の宣言 `.github/work-queue.json` > 既定。`rs-inflight.sh`・plan-pass・next-task・監査はすべてここを読む。ラベルを作るときの色・説明もここだけに置く。宣言は任意なので、既定の綴りで運用するリポは何も置かなくてよい
  3. **分類は読み取り専用のスクリプト 1 本で行う** (`rs-work-queue.sh`)。`ready` / `busy` / `dropped` (着手印だけ残った) / `discuss` の 4 つ。mokume の `ready-queue.sh` のうち、どのリポでも成り立つ部分を取り込む: 印での判定、`closingIssuesReferences` と `Refs` / `Part of` での PR との紐づけ、worktree・枝の名前の照合、静けさの窓 (既定 3 日)。Issue Type・stock・decide・sub-issue の根と家族・bot の手の判定は mokume 固有として取り込まない ([harvest-ledger.json](../../harvest-ledger.json) の `script:ready-queue`)。読めなかったものは ready に倒さない
  4. **監査は見た目ではなく仕組みを見る**。項目は 2 つ:
     - `gh-work-queue-marks` (recommended / bootstrap) — 解決した 2 つの印がラベルとして実在する。色・説明は判定しない。Issues が無効なら前提未達 (blocked)。設置しただけでは価値が出ず、印が動いて初めて意味を持つので、根拠は `observation` にする ([0029](0029-measure-what-the-standard-installs.md))。初回測定 (2026-12-06) は設置 3 リポの全部で使用
     - `work-queue-no-dropped` (recommended / drift) — 着手印だけ残った Issue が無い。正常なら発動しない守りなので `principle`。ready / busy / discuss の件数は detail に出すだけで判定しない (割合の良し悪しは運用の意図)
  5. 印のラベルは `.github/repo-settings.json` ([0008](0008-repo-settings-as-code.md)) の管理外とする。ラベルはリポの設定ではなく作業の状態を載せる道具で、Issue と同じ側にある。fix は定義ファイルの有無に関わらず `gh label create` を提示して承認後に実行する

- **影響**: next-task は、リポ自身の判定 (mokume の `ready-queue.sh` など) が無ければ `rs-work-queue.sh` の `ready` を候補にする。並行作業をしないリポでも `gh-work-queue-marks` は warn を出す。それが求めすぎかどうかは、180 日後の再測定で使用の比率から判断する (母数が増えて使用が 1/3 を下回れば、0029 の手順で削るか絞る)。#237 のうち assignee を除外に使う点は、この ADR の範囲外として #237 に残す。既存リポの印の色・説明は揃えない。
