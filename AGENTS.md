# claude-plugins 開発規約

個人用 plugin marketplace。構成とプラグイン追加手順は [README.md](README.md) が正本。設計判断の経緯は [docs/decisions/](docs/decisions/) の ADR にある ([索引](docs/decisions/README.md#索引) の「現行」2 群から読む)。

<!-- repo-core:begin sha256=db4c0334333a 生成物。直すのは shinyaoguri/claude-plugins の plugins/repo-standards/core/core.md -->
## 共通の核

shinyaoguri のリポジトリに共通する最低限の規約。**食い違うときは、この節の外に書いたリポ固有の規約が優先する。**

1. 変更は Issue から始め、PR 本文の `Closes #N` で閉じる (コミット側に書くと squash で消える)。閉じる Issue が無い例外には `no-issue` ラベルを付ける。CI が紐づけを見ていないリポでは任意
2. main へは PR と CI を通してだけ入れる。直接 push・force push・検査の迂回をしない
3. ブランチは `<type>/<短い説明>`。PR タイトルとコミットは Conventional Commits (`<type>(<scope>): <要約>`。type は feat / fix / docs / refactor / test / chore / ci / perf / build)。squash merge なので、PR タイトルがそのまま履歴になる
4. 1 PR は 1 つの説明で筋が通る範囲にする。途中で見つけた問題は、根本原因が同じなら同じ PR で直し、違えば起票する
5. 着手したら Issue に `status: in progress` を付け、merge か中断で外す
6. プラン・経過・決定は、会話や記憶ではなく Issue / PR に残す。PR 本文には目的・変更点・確認方法を書く
7. 恒久的な設計判断は ADR に書く。置き場は既にある所 (無ければ `docs/decisions/`)、新しい番号はその決定を扱う Issue の番号にする
8. バグ修正は、失敗する再現テストを先に書く
9. 新しいゲート・フック・ラベル・ワークフローは、塞ぐ実害を Issue で示せるときだけ足す
10. 秘密情報・個人情報・実データを、コミットにも投稿にも載せない
11. エージェントの投稿と、新しく作る Issue / PR の本文には、末尾にエージェント名とモデルの署名を付ける
12. PR 本文が揃い、必須チェックがあるリポでは、指示を待たず `gh pr merge --auto --squash` を掛けてよい。人の判断を待つ PR は Draft にして、理由を先頭に書く
<!-- repo-core:end -->

## 設計原則

- 上流に正典があるものは内容を複製せず、場所と読み方だけを書く (ADR [0001](docs/decisions/0001-thin-router.md))。判定ロジックを同梱するなら、正本との契約を同じリポジトリで e2e テストして守る (ADR [0022](docs/decisions/0022-repo-standards-bundled.md)) — repo-standards は後者で、薄いルーターではない
- プラグイン本文に上流リポのパス・ファイル参照を書き足したら [upstream-refs.json](upstream-refs.json) にも追記する (週次 freshness が上流での実在を検査する。追記漏れを PR CI では検出しない — ADR [0028](docs/decisions/0028-detection-needs-closure.md))
- 公式が非推奨とする構成は使わない (ADR [0004](docs/decisions/0004-deprecation-guard.md)、`scripts/check-deprecated-patterns.sh` が CI で強制)。スラッシュコマンドも `commands/` でなく `skills/<name>/SKILL.md` として作る
- 汎用スキルは `~/.claude/skills/` でなく **plugin として配る** (ADR [0020](docs/decisions/0020-skills-ship-as-plugins.md))。hooks・agents・scripts を同じ単位に束ねられ、enable/disable と version で伝搬を制御できるのはプラグインだけ
- 全リポに共通する開発規約の正本は [plugins/repo-standards/core/core.md](plugins/repo-standards/core/core.md)。各リポの `AGENTS.md` には `rs-core-sync.py --write` で写す (GitHub の設定は `rs-core-apply.sh <owner/repo>` で当てる。ADR [0259](docs/decisions/0259-repo-core.md))。**意味が変わるときだけ直す** — 1 行の手直しでも、全リポに同期の PR が要る
- プラグインの粒度は **enable/disable と version の単位**で決める (ADR [0009](docs/decisions/0009-plugin-granularity.md))。description の凝集度だけを理由に分割しない (スキルの起動判定は SKILL.md の description のみを見るため、分割しても起動精度は変わらない)

## 検証

- `claude plugin validate` は**各プラグインディレクトリに対して**実行する。ルートへの validate は marketplace.json しか見ず、SKILL.md frontmatter の YAML 破損を検出できない
- SKILL.md の frontmatter description は必ずクォートする (裸の `: ` が混ざると YAML パースが落ち、メタデータ全体が無視される)
- CI と同じチェックはローカルで `scripts/check-consistency.sh` / `scripts/check-deprecated-patterns.sh` / `scripts/check-version-bump.sh` として実行できる。これらと `scripts/test-*.sh`・`claude plugin validate`・gh の参照系は [.claude/settings.json](.claude/settings.json) で事前許可してあり確認プロンプトが出ない。**破壊的・外部影響のあるコマンド (`git push` / `gh pr merge` / `gh issue create` / `apply-repo-settings.sh --apply` 等) は allow に入れない**
- GitHub のリポジトリ設定は [.github/repo-settings.json](.github/repo-settings.json) が正本。**設定は GitHub の画面や gh コマンドで直接変えず、この JSON を変える PR として出す** (ADR [0008](docs/decisions/0008-repo-settings-as-code.md))。適用は `scripts/apply-repo-settings.sh --apply`、差分検査は引数なし。**admin 権限のあるトークンで実行する** (CI の GITHUB_TOKEN では管理系フィールドが読めないため CI では回さない)
- プラグイン同梱スクリプトの判定ロジックは `scripts/test-rs-*.sh` (対象スクリプトごとに 1 本) でテストする。一時 git リポと最小 manifest を組み立て、出力 (JSON Lines) の status を検証するエンドツーエンド方式 (正本との出力契約ごと守るため、関数を source しない)。同梱フック (`hooks/scripts/`) も同じ流儀で、検証対象は Claude Code との契約である**終了コードと、フックが返す判定** (Stop 系は stderr、PreToolUse は stdout の `permissionDecision`) になる (`gh` はスタブに差し替え、GitHub にも Claude セッションにも触らない)
- 正本 (`repo-standards.json`) に項目を足すとき、**設置するだけでは価値が出ず使われて初めて意味を持つもの**は `evidence.kind` を `observation` にし、`scripts/measure-standards-usage.sh` に測り方を足す (ADR [0029](docs/decisions/0029-measure-what-the-standard-installs.md))。`principle` は守りと、測りようのないものに限る
- エージェントの振る舞いを縛るフックは各リポにコミットせず、`repo-standards` プラグインが `hooks/hooks.json` で供給する (ADR [0016](docs/decisions/0016-agent-behavior-hooks-in-plugin.md))。個人標準 (`repo-standards.json`) には項目を足さない
- **人間の承認はプラン 1 点へ集約し、その 1 点も合意済みなら待たない** (ADR [0017](docs/decisions/0017-approval-at-the-plan.md) と 2026-09-07 の改訂)。可逆な操作に確認を挟まない代わりに、合意なしの実装拡大は `plan-gate` フックが deny で止める。**トリアージ印の付いた open な Issue に紐づくプランは `plan-pass` フックが `allow` を返して承認プロンプトを消す** — 消すのは待つことだけで、プランを書くことも記録することも変えない。`plan-pass` は `deny` を返さず、判定できないものはすべて素通しで人へ返る (逃げ道は `RS_PLAN_PASS=0`)。セッションのモデルの格が中・低なら自動承認を絞る (低は通さない・中は Design を通さない。格の判定は `model-tier` フック、ADR [0031](docs/decisions/0031-model-tier-routing.md))。分類器の設定 (`autoMode.*`) は仕様上プラグインから供給できないので、プラグインは **`env-doctor` で診断するだけ**にとどめ、実体は setup リポの `claude/settings.json` に置く

## バージョン規約 (ADR [0003](docs/decisions/0003-version-policy.md))

- version の正は各 plugin.json のみ。**marketplace.json には version を書かない** (plugin.json が無警告で優先されるため公式非推奨。CI が検査)
- **version を bump しないマージは他マシンへ伝搬しない** (クライアントは version 比較で更新判定する)
- `plugins/<name>/` を触る PR は、同じ PR 内で `scripts/bump-version.sh <name> <major|minor|patch>` で bump する。CI (pr-policy) が見るのは「bump 済みか」だけで、増分は人が選ぶ: 機能追加 minor / 修正 patch / 破壊的変更 (スキルの削除・リネーム、hook の非互換変更、プラグイン統廃合) major (ADR [0028](docs/decisions/0028-detection-needs-closure.md))

## 記録規約 (メモリリセット耐性)

- 気付き・改善案・迷った判断は作業を止めずに Issue へ。チャットや auto-memory にだけ残すのは禁止 (揮発する)
- Issue は [.github/ISSUE_TEMPLATE/](.github/ISSUE_TEMPLATE/) の見出し構成に沿って書く (改善提案なら 背景・きっかけ / 提案内容 / 期待効果・放置した場合のリスク)。**`gh issue create` は web のテンプレートを通らないので `--label` を明示的に付ける** — improvement.yml → `improvement` / drift-report.yml → `freshness` / plugin-proposal.yml → `plugin-proposal`
- 確定した設計判断は docs/decisions/ に ADR として追記する。番号は、その決定を扱う Issue の番号

## 陳腐化防止の仕組み

| 層 | 実行 | 正本 |
|---|---|---|
| PR CI | validate + 整合性 + 非推奨パターン + version bump + スクリプトの判定テスト | [.github/workflows/ci.yml](.github/workflows/ci.yml) |
| 各リポの PR CI | 核のうち機械で見られるもの (PR タイトル・Issue の紐づけ・核の区間の書き換え)。各リポが `@main` で呼ぶので、**ここを変えると全リポにすぐ効く** | [.github/workflows/repo-core.yml](.github/workflows/repo-core.yml) (ADR [0259](docs/decisions/0259-repo-core.md)) |
| 週次 | 上流参照の実在 + setup の意図の台帳との突き合わせ (フック・スキルが台帳に載っているか。ADR [0027](docs/decisions/0027-intents-ledger-cross-repo-coverage.md)) + 開発中のリポからの取り込み台帳の遅れ ([harvest-ledger.json](harvest-ledger.json)。読んで進めるのは `.claude/skills/harvest/`。ADR [0034](docs/decisions/0034-harvest-from-working-repos.md)) + リンク切れ → Issue 起票 | [.github/workflows/freshness.yml](.github/workflows/freshness.yml) |
| 週次 | GitHub Actions の更新 (patch/minor は CI green で自動マージ、major は `manual-review` ラベル) | [.github/workflows/dependabot-auto-merge.yml](.github/workflows/dependabot-auto-merge.yml) (ADR [0005](docs/decisions/0005-dependabot-auto-merge.md)) |
| 180 日ごと | 標準の項目が設置先で使われているかの再測定 (`scripts/measure-standards-usage.sh`。根拠の期限切れが PR CI を落とすので、再測定しないと次の PR が通らない) | 正本の `evidence` (ADR [0029](docs/decisions/0029-measure-what-the-standard-installs.md)) |

同種の問題・手戻りが 2 回起きたら、文書ルールの追記でなく仕組み (CI・hooks・スクリプト) への昇格を検討して Issue 起票する。
