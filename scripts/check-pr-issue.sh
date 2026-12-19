#!/usr/bin/env bash
# PR が、このリポジトリの Issue を閉じるかを検査する。要 gh (GH_TOKEN) / jq。
#
#   check-pr-issue.sh <PR 番号> <owner/repo>
#
# **GitHub が実際に作った紐づけ (closingIssuesReferences) を読む。** 本文を正規表現で照合すると、
# コードスパンの `Closes #N` や「Closes #N のように書く」という説明文まで通してしまう。
# ほかのリポの Issue を閉じる紐づけは数えない (p5stage の ADR 0054 と同じ判定)。
#
# 通すもの: 紐づけがある / `no-issue` ラベル / dependabot の PR。
#
# 紐づけは PR の作成や編集から少し遅れて付く。本文に閉じる書き方が見えるのに紐づけが無いときだけ、
# 上限付きで読み直す (書いていない PR は待たずに落とす)。
set -euo pipefail

number="${1:?usage: check-pr-issue.sh <PR 番号> <owner/repo>}"
repo="${2:?usage: check-pr-issue.sh <PR 番号> <owner/repo>}"
tries="${PR_ISSUE_TRIES:-6}"
wait_s="${PR_ISSUE_WAIT:-5}"

for ((i = 1; ; i++)); do
  pr=$(gh pr view "$number" --repo "$repo" --json closingIssuesReferences,labels,author,body)
  if jq -e 'any(.labels[]?; .name == "no-issue")' <<<"$pr" >/dev/null; then
    echo "OK: no-issue ラベルによる例外"
    exit 0
  fi
  if jq -e '.author.login | IN("dependabot[bot]", "app/dependabot")' <<<"$pr" >/dev/null; then
    echo "OK: dependabot の PR"
    exit 0
  fi
  issues=$(jq -r --arg own "$repo" '
    [ .closingIssuesReferences[]?
      | select("\(.repository.owner.login)/\(.repository.name)" | ascii_downcase == ($own | ascii_downcase))
      | "#\(.number)" ] | join(" ")' <<<"$pr")
  if [ -n "$issues" ]; then
    echo "OK: 閉じる Issue: $issues"
    exit 0
  fi
  if [ "$i" -ge "$tries" ] || ! jq -e '.body // "" | test("(close[sd]?|fix(e[sd])?|resolve[sd]?):?\\s+\\S*#?\\d+"; "i")' <<<"$pr" >/dev/null; then
    break
  fi
  sleep "$wait_s"
done

cat >&2 <<'MSG'
NG: この PR は、このリポジトリの Issue を閉じない
  - PR 本文に「Closes #<Issue 番号>」を書く (コードスパンに入れない)。Issue が無ければ先に起票する
  - 閉じる Issue が無い例外なら、no-issue ラベルを付ける
  どちらも、直せば自動で検査し直される
MSG
exit 1
