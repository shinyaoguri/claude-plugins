# 0035: schedule の workflow は、末尾で自分自身を enable し直して無活動による自動無効化を防ぐ

- **状態**: 採用 (2026-12-07)

- **文脈**: GitHub は public リポで 60 日リポジトリの活動が無いと、schedule の workflow を自動で無効化する (状態 `disabled_inactivity`。[Disabling and enabling a workflow](https://docs.github.com/en/actions/managing-workflow-runs-and-deployments/managing-workflow-runs/disabling-and-enabling-a-workflow))。止まった workflow は自分では戻れず、何も通知しない。

  munbyn-itpp068-macos (public、最終 push 2026-08-06) の Freshness がこの状態になっていた。週次の run は 2026-12-07 の回まで成功していたが、その後止まった。`gh workflow enable` で手動で戻した。個人標準 `scheduled-freshness` は、このリポの [freshness.yml](../../.github/workflows/freshness.yml) を手本に指している。そのため、活動の少ないリポほど同じ止まり方をする。ドリフトを拾うための仕組みが、検知の要るリポで黙って止まる。

  対策の候補は 3 つあった。

  1. **enable API を打ち直す**: workflow が動いているうちに `PUT /repos/{owner}/{repo}/actions/workflows/{id}/enable` を叩く。[liskin/gh-workflow-keepalive](https://github.com/liskin/gh-workflow-keepalive) がこの方式で、README は「API で先回りして re-enable し、自動無効化を防ぐ」と説明している (permissions は `actions: write`)
  2. **空コミット**: 定期的に空コミットを push して「活動」を作る。gautamkrishnar/keepalive-workflow などの既定の方式だった
  3. **外から検知して戻す**: 止まった workflow を別のリポや監査で見つけ、`gh workflow enable` する

  裏付けの強さは次のとおり。公式文書は「60 日活動が無いと止まる」とだけ書いている。何が活動に数えられるかも、有効な workflow に enable を打ち直すと期限が延びるかも書いていない。REST の文書が enable について言うのは「状態を active にする」ことだけである。1 の根拠は、gh-workflow-keepalive がこの前提で配布され使われているという状況証拠にとどまる。確かめるには、public の試験リポで 60 日以上待つしかない。

- **決定**:
  1. **手本の freshness.yml の末尾に、`if: always()` で自分自身の enable API を叩くステップを置く**。`permissions` に `actions: write` を足す。workflow のファイル名は `GITHUB_WORKFLOW_REF` から取り、埋め込まない。手本を他のリポへ写しても、直さずに動くようにするためである
  2. **空コミットは採らない**。履歴に意味の無いコミットが積まれる。保護ブランチへ push する権限も要る。さらに、この方式の代表だった gautamkrishnar/keepalive-workflow は、GitHub Staff による ToS 違反の判定で無効化されている (2026-12 時点)。1 は履歴にも権限にも触らず、外れても失うものが無い
  3. **個人標準 `scheduled-freshness` の判定 (builtin `scheduled_workflow_exists`) は、schedule を持つ workflow ごとに対策 (enable API / `gh workflow enable` / gh-workflow-keepalive) を持つかを見る**。自動無効化は workflow 単位で起きるので、1 本だけ対策しても他は止まる。private リポは自動無効化の対象外なので求めない。可視性を引けないときは public として扱う (対策は private でも害が無い)

- **影響**:
  - 1 が効かないと分かったときに気付く経路は、まだこの ADR の外にある。止まった workflow の状態 (`disabled_inactivity`) を監査や週次で拾う閉じる輪 ([0028](0028-detection-needs-closure.md)) は [#247](https://github.com/shinyaoguri/claude-plugins/issues/247) で扱う。munbyn-itpp068-macos に 1 を入れれば、最終 push から 60 日を過ぎても run が続くかで効き目を確かめられる
  - 既存の各リポの schedule workflow は、次の repo-audit で `scheduled-freshness` が warn になる。修正は手本どおりのステップを足すだけで済む
