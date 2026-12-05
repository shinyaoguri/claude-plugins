---
name: harvest
description: "開発中のリポジトリ (mokume など) で育った知見を、取り込み台帳 harvest-ledger.json の位置から読み進めて、プラグイン化・雛形化・据え置きを判断し、台帳を進める PR を出す。Use when the weekly freshness issue reports harvest-ledger drift (読み残し / 同名のスキル), when asked to review what other repositories learned, or 知見を取り込んで / 他リポの開発スタイルを見直して / 台帳を進めて."
argument-hint: "[取り込み元のリポ (任意。省略時は検査で NG の出たもの全部)]"
---

開発のやり方は、このリポでなく実際に開発しているリポで育つ。台帳 [harvest-ledger.json](../../../harvest-ledger.json) は、取り込み元ごとにどこまで読んだかを持つ。このスキルは、その位置から読み進めて判断を残し、**台帳を進める PR を出す**。週次の検知 (`scripts/check-harvest.sh`) を消せるのは、この PR だけである (ADR [0034](../../../docs/decisions/0034-harvest-from-working-repos.md))。対象の指定: `$ARGUMENTS`

## 手順

1. **何が残っているかを見る**。`./scripts/check-harvest.sh` を流し、NG と info の行から対象の取り込み元を決める。freshness の Issue から来たなら、その本文の「取り込み台帳」の節と突き合わせる。

2. **差分を集める (読むだけなので、Explore に安いモデルで任せる)**。取り込み元ごとに、次を `gh api` で集めさせる。
   - `repos/<repo>/compare/<reviewed_against>...<既定ブランチ>` の `files[]` のうち、`watch` に当たるもの
   - 足された・変わった ADR の決定節、リポ固有スキルの description と差分、規約ファイル (AGENTS.md / CLAUDE.md) の差分

   依頼文には「cwd からの相対パスで単純なコマンドに分けて打つ」と書く。返させるのは候補の一覧 (何が・どのリポで・何を決めた/変えたか・根拠のリンク) だけにする。

3. **材料を足す**。
   - **使われ方**: 手元の transcript (`~/.claude/projects/*/`) で、候補のスキルが何回起動されたかを grep で数える (#217 の数え方。二重記録のぶん 1〜2 倍多く出る)。外へ出すのは件数だけにする
   - **重複**: 同じものが他の取り込み元やこのリポのプラグインに既にあるか。同名スキルのコピーなら `diff -r` で、片方だけが受け取った改良を見分ける

4. **候補ごとに判断する**。基準は ADR [0021](../../../docs/decisions/0021-three-layer-placement.md):

   | verdict | 当てはまるもの | 次の一手 |
   |---|---|---|
   | `plugin` | 汎用の**道具** (どのリポでも同じ手順で役に立ち、リポの規約を判定しない) | 実装の Issue を起票し、`ref` に書く。リポ固有の部分は「リポの規約を読む」形に切り出す |
   | `template` | **規約** (リポがどう進めるか)。他のリポでも既定として良い | repo-bootstrap の雛形へ入れる Issue を起票する (#206 と合流)。プラグインで判定させない |
   | `stay` | そのリポの事情に依る | 理由を `note` に書く |
   | `reject` | 採らない | 理由を `note` に書く |
   | `pending` | 今回は決めきれない | 追跡する Issue を `ref` に書く (必須) |

   ADR のように 1 本ずつ `decisions` へ載せる必要の無いものは、まとめて「読んだ・取り込む物なし」と PR 本文に書けば足りる。`decisions` に載せるのは、判断を後から引く必要があるもの (スキルは必ず `skill:<name>` の形) に限る。

5. **台帳を進める PR を出す**。
   - 各取り込み元について、`reviewed_against` を**読み終えた位置**の SHA に、`reviewed_at` を今日に、`review` をこの見直しの Issue か PR に進める。読んでいない範囲まで進めない。読まずに進めるのは、検知を黙らせるだけになる
   - `decisions` を更新する
   - `./scripts/check-harvest.sh` と `./scripts/test-harvest.sh` が緑になることを確かめる
   - PR 本文に、取り込み元ごとの「読んだ範囲・候補・判断・起票した Issue」を書く。freshness の Issue を閉じるなら `Closes #N` を書く。プラグイン本体は触らないので、version bump は要らない

## してはいけないこと

- 取り込み元のリポへ Issue・PR・コメントを出さない (読む・clone するのはよい)。向こうへ伝えたいことがあれば、PR 本文に下書きとして書いて人に渡す
- 非公開リポを取り込み元に足さない (ADR 0034 の影響を参照)
- `plugin` の判断で、リポの規約を判定するフックやスキルをプラグインへ入れない (ADR 0021)
