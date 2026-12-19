# claude-plugins

個人用の Claude Code plugin marketplace。複数の PC 環境で同じスキル・コマンド・エージェントを使えるようにするためのリポジトリ。

## プラグイン一覧

| プラグイン | 対象 | 内容 |
|---|---|---|
| [repo-standards](plugins/repo-standards) | 自分の全リポジトリと各マシン | 個人の開発運用標準 (同梱の repo-standards.json が正本、[ADR 0022](docs/decisions/0022-repo-standards-bundled.md)) — リポジトリ構成・GitHub 設定・マシン環境の監査と雛形生成、作業の記録 (Issue・PR へのスクショ添付・気付きの起票) の作法、`/repo-audit` `/repo-audit-min` `/repo-audit-fix` `/env-doctor` `/repo-bootstrap` `/gyazo-capture` `/report-issue` `/next-task` (skill 8)、合意なしに実装が広がるのを止めるプランゲートと、別 worktree への書き込みを止めるガードなど (hook 7、[ADR 0016](docs/decisions/0016-agent-behavior-hooks-in-plugin.md) / [0017](docs/decisions/0017-approval-at-the-plan.md))。push した PR の CI の見届けはデスクトップアプリの Auto-fix に任せる ([ADR 0032](docs/decisions/0032-ci-watch-defers-to-auto-fix.md)) |
| [sv](plugins/sv) | 指導している学生のリポジトリ (明示起動のみ) | 指導教員の立場でのレビュー・報告・一部の実装 `/sv <review\|report\|pr>` (skill 1)。規約そのものもレビューし、物差しは教員の流儀でなく学生向けの軽い 3 段 (必須 / 推奨 / 参考)。開発の主導権は学生に残し、`/sv` を起動したセッションでは教員側のマージをフックが止める (hook 2、[ADR 0033](docs/decisions/0033-sv-supervision.md)) |

個人標準の正本 (repo-standards.json) と、それを判定するスクリプト・フックを同梱している ([ADR 0022](docs/decisions/0022-repo-standards-bundled.md))。上流に正典があるもの (対象リポジトリの CLAUDE.md ほか) は内容を複製せず、場所と読み方だけを書く ([ADR 0001](docs/decisions/0001-thin-router.md))。

### リポジトリ監査スキルの使い分けとトークン目安

個人標準 (repo-standards.json、49 項目 = 機械判定 41 + LLM 判定 8) との突き合わせは 3 スキルに分かれている。**消費トークンが 2 桁違う**ので用途で選ぶ。

| スキル | 何をするか | コスト目安 |
|---|---|---|
| `/repo-audit-min` | 機械判定 41 項目を圧縮して報告し、LLM 判定 8 項目は材料をスクリプトで集めてから **Haiku 1 本**に一括で任せる。報告専用で、findings への保存も修正の提案もしない | メイン **1K 弱** + 判定係 **1 本**。概算 **$0.05 前後** |
| `/repo-audit` | 同じ 49 項目を、LLM 判定は項目ごとの並列サブエージェントが**材料 + 実ファイル**を読んで判定し、必須項目の「適合」判定は**独立した反証係**が覆せるか確かめる (指摘は fix の承認時に人が見る)。さらに指摘ごとに**標準に合わせることがこのリポの設計意図と衝突しないか**を判定してから findings に保存し、修正フローへ渡す | メイン **+10K 前後**、サブエージェント込みの累積 **500〜1M**。概算 **$2〜3.5** |
| `/repo-audit-fix` | findings の未決項目を承認を取りながら修正する (リポ内ファイルは 1 PR にまとめ、GitHub 設定は定義ファイル経由、破壊的操作は提示のみ) | 修正件数しだい。`/repo-audit` と同等かそれ以上 |

`/repo-audit-min` が 1 桁以上安いのは、**LLM を外したからではなく LLM の使い方を変えたから**。効いているのは 3 点:

1. **材料を先に畳む** — `rs-evidence.sh` が ADR の状態行・`git log`・open Issue・設定ファイルの構造を決定論的に集めて渡す。判定材料は 12K → 約 4.8K トークンに縮み、判定係は探索のためのツール呼び出しをほぼしない
2. **サブエージェントを 1 本に束ねる** — 1 本ごとに固定の初期コンテキスト (system prompt + ツール定義) を払うので、6 本に割るとその分が丸ごと 6 重になる
3. **[Haiku 4.5](https://platform.claude.com/docs/en/about-claude/models/overview) を使う** — $1/$5 per MTok で、Opus 5 ($5/$25) の 5 分の 1

代わりに落としているのは**判定の深さ**で、判定係が開けるファイルは 3 件までに制限してある。ADR の決定内容と実装の乖離のような、全文を突き合わせないと分からない項目は `/repo-audit` に劣る。

逆に `/repo-audit` は精度に振ってある ([ADR 0012](docs/decisions/0012-audit-precision.md))。同じ材料を**下限**として渡したうえで実ファイルを読ませ、必須項目と指摘には別コンテキストの反証係を通す。判定には根拠を必須にし (`rs-findings.sh` が 20 バイト未満を拒否する)、反証の状態を findings に持たせてあるのでセッションが尽きても続きから再開できる。累積が大きいのは ADR 全文・CLAUDE.md・`.claude/` 配下を項目ごとに読み、さらに反証で読み直すため。ただし findings は前回の判定を id 単位で引き継ぐので、**2 回目以降は status が変わった項目だけの再判定と反証で済む**。

**この標準は全リポ共通の既定であって、個別のリポで最適とは限らない** ([ADR 0013](docs/decisions/0013-standard-vs-repo-intent.md))。`/repo-audit` は指摘ごとに「その fix を当てるとリポ自身が明示している設計意図 (CLAUDE.md・ADR・README・as-code の設定) と衝突しないか」を判定し、衝突する項目は修正フローで**提示のみ**に落とす。この判定は機械判定 41 項目にも効く — LLM が文脈を持ち込める接点はここしかないため。衝突と言えるのは**リポにコミットされた記述に根拠があるときだけ**で、根拠なく逸脱を認めると標準を黙らせる装置になる。なお `intent` は判定そのものを上書きしない: 標準から外れている事実は残したまま、扱いだけを変える。

**`/repo-audit-min` の判定は findings に残らない** ([ADR 0030](docs/decisions/0030-simplify-the-audit.md))。安い監査で見つけた違反を直すときは、`/repo-audit` を 1 回通してから `/repo-audit-fix` へ進む。機械判定を LLM 判定が覆した項目 (偽陽性) も、機械判定の事実を残したまま「なぜ直さないのか」を findings に持てる。

日常の点検と多数のリポを続けて見るときは `/repo-audit-min`、新規リポの受け入れや腰を据えた棚卸しのときだけ `/repo-audit` — という使い分けを想定している。

## 使い方

### marketplace の登録

Claude Code のインタラクティブセッションで:

```
/plugin marketplace add shinyaoguri/claude-plugins
```

または `~/.claude/settings.json` で宣言する (セットアップの自動化向け):

```json
{
  "extraKnownMarketplaces": {
    "shinyaoguri": {
      "source": {
        "source": "github",
        "repo": "shinyaoguri/claude-plugins"
      }
    }
  }
}
```

### プラグインのインストール

```
/plugin install <plugin-name>@shinyaoguri
```

settings.json で宣言する場合:

```json
{
  "enabledPlugins": {
    "<plugin-name>@shinyaoguri": true
  }
}
```

## リポジトリ構成

```
claude-plugins/
├── .claude-plugin/
│   └── marketplace.json     # marketplace 定義 (プラグイン一覧)
├── plugins/                 # プラグイン本体 (1 プラグイン = 1 ディレクトリ)
│   └── <plugin-name>/
│       ├── .claude-plugin/
│       │   └── plugin.json  # プラグインのメタデータ
│       ├── skills/          # スキル (各ディレクトリに SKILL.md。スラッシュコマンドもここ)
│       ├── agents/          # サブエージェント定義 (*.md)
│       └── hooks/           # hooks 設定
├── .claude/settings.json    # このリポで作業するときの事前許可 (読み取りとテストのみ)
├── .claude/skills/harvest/  # 開発中のリポで育った知見を読み進めて台帳を進める手順 (このリポ専用)
├── .github/                 # CI (ci.yml / freshness.yml)・テンプレート・Dependabot
├── scripts/                 # 整合性チェックと判定テスト (CI とローカル共用)・標準の利用実績の測定
├── docs/decisions/          # 設計判断の記録 (軽量 ADR)
├── upstream-refs.json       # プラグインが参照する上流パスのマニフェスト
├── harvest-ledger.json      # 開発中のリポからの取り込み台帳 (どこまで読んだか。ADR 0034)
├── AGENTS.md                # 開発規約 (CLAUDE.md はこれを取り込むだけ)
└── README.md
```

## プラグインの追加手順

1. `plugins/<plugin-name>/` を作成し、`.claude-plugin/plugin.json` を置く

   ```json
   {
     "name": "<plugin-name>",
     "description": "プラグインの説明",
     "version": "0.1.0"
   }
   ```

2. `skills/<skill-name>/SKILL.md` など必要なコンテンツを追加する。スラッシュコマンドも skills として作る (`commands/` は公式非推奨。他の非推奨構成は [ADR 0004](docs/decisions/0004-deprecation-guard.md) 参照、CI が検査)
3. `.claude-plugin/marketplace.json` の `plugins` 配列にエントリを追加する

   ```json
   {
     "name": "<plugin-name>",
     "source": "./plugins/<plugin-name>",
     "description": "プラグインの説明"
   }
   ```

4. main へマージすると、各環境では `/plugin marketplace update shinyaoguri` (または自動更新) で反映される。**反映されるのは plugin.json の version が bump されたときだけ** (バージョン規約は [AGENTS.md](AGENTS.md) 参照)

## 運用 (陳腐化防止)

陳腐化を防ぐ層 (PR CI / 週次 freshness / Dependabot / 180 日ごとの利用実績の再測定) の一覧と正本は [AGENTS.md の「陳腐化防止の仕組み」](AGENTS.md#陳腐化防止の仕組み) にある。何を層として置くかの基準は [ADR 0028](docs/decisions/0028-detection-needs-closure.md) (検知したものが必ず閉じる輪を持つこと)。

開発中のリポ (mokume など) で育った知見は、[harvest-ledger.json](harvest-ledger.json) にどこまで読んだかを持ち、週次で遅れを検知して `.claude/skills/harvest/` で取り込む ([ADR 0034](docs/decisions/0034-harvest-from-working-repos.md))。

検知・提案はすべて GitHub Issue に集約される (テンプレート: 改善提案 / ドリフト報告 / プラグイン新設・統廃合の提案)。
