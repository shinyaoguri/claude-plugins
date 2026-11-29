#!/usr/bin/env bash
# sv プラグインの sv-mark.sh / merge-guard.sh の分岐テスト。
# hook の契約 (終了コードと stdout の permissionDecision) をそのまま検証する
# (Claude セッションにも GitHub にも触らない)。
#
#   bash scripts/test-sv-merge-guard.sh
set -uo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
hooks="$repo_root/plugins/sv/hooks/scripts"
mark_hook="$hooks/sv-mark.sh"
guard_hook="$hooks/merge-guard.sh"

failures=0

# check <ケース名> <期待> <実際>
check() {
  if [ "$2" = "$3" ]; then
    echo "  [ok]   $1 → $3"
  else
    echo "  [FAIL] $1 → 期待 $2 / 実際 $3"
    failures=$((failures + 1))
  fi
}

sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
export SV_STATE_DIR="$sandbox/sv"
unset SV_MERGE_GUARD

reset() { rm -rf "$SV_STATE_DIR"; }

# mark <prompt> [session] — ユーザーがプロンプトを送ったときの UserPromptSubmit を再現する
mark() {
  jq -n --arg s "${2:-sess1}" --arg p "$1" '{session_id: $s, prompt: $p}' \
    | bash "$mark_hook" >/dev/null 2>&1
}
marked() { [ -f "$SV_STATE_DIR/${1:-sess1}.active" ] && echo yes || echo no; }

# bash_decision <command> [session] — 素通し (無出力) なら pass、判定を返したらその値
bash_decision() {
  local out
  out=$(jq -n --arg s "${2:-sess1}" --arg c "$1" \
    '{session_id: $s, tool_name: "Bash", tool_input: {command: $c}}' | bash "$guard_hook")
  if [ -z "$out" ]; then echo pass; else printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision'; fi
}
tool_decision() {
  local out
  out=$(jq -n --arg t "$1" '{session_id: "sess1", tool_name: $t, tool_input: {}}' | bash "$guard_hook")
  if [ -z "$out" ]; then echo pass; else printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision'; fi
}

echo "sv-mark.sh: 印を置くのは /sv の起動だけ"
reset; mark "/sv review";                check "/sv review"                 yes "$(marked)"
reset; mark "/sv";                       check "/sv (引数なし)"             yes "$(marked)"
reset; mark "/sv:sv report 画面が崩れる"; check "/sv:sv report"              yes "$(marked)"
reset; mark "  /sv pr";                  check "先頭に空白"                 yes "$(marked)"
reset; mark "/svg を作って";             check "/svg"                       no  "$(marked)"
reset; mark "/sv-other";                 check "/sv-other"                  no  "$(marked)"
reset; mark "学生リポで /sv を使う";     check "文中の /sv"                 no  "$(marked)"
reset; mark "$(printf 'メモ\n/sv review')"; check "2 行目の /sv"            no  "$(marked)"

echo
echo "merge-guard.sh: 印の無いセッションには効かない"
reset
check "印なし + gh pr merge"             pass "$(bash_decision 'gh pr merge 3 --squash')"
check "印なし + set_auto_merge"          pass "$(tool_decision mcp__ccd_pr__set_auto_merge)"
mark "/sv review" other
check "別セッションの印 + gh pr merge"   pass "$(bash_decision 'gh pr merge 3 --squash')"

echo
echo "merge-guard.sh: 印のあるセッションでマージを止める"
reset; mark "/sv pr"
check "gh pr merge --squash"             deny "$(bash_decision 'gh pr merge 3 --squash')"
check "gh pr merge --auto"               deny "$(bash_decision 'gh pr merge --auto --squash')"
check "gh -R o/r pr merge"               deny "$(bash_decision 'gh -R o/r pr merge 3')"
check "連結の後ろの gh pr merge"         deny "$(bash_decision 'gh pr checks 3 && gh pr merge 3')"
check "gh api REST merge"                deny "$(bash_decision 'gh api repos/o/r/pulls/3/merge -X PUT')"
check "gh api graphql mergePullRequest"  deny "$(bash_decision "gh api graphql -f query='mutation { mergePullRequest(input: {}) { clientMutationId } }'")"
check "git push origin main"             deny "$(bash_decision 'git push origin main')"
check "git push origin HEAD:main"        deny "$(bash_decision 'git push origin HEAD:main')"
check "git push -f origin +master"       deny "$(bash_decision 'git push -f origin +master')"
check "git -C x push origin refs/heads/main" deny "$(bash_decision 'git -C x push origin refs/heads/main')"
check "set_auto_merge"                   deny "$(tool_decision mcp__ccd_pr__set_auto_merge)"

echo
echo "merge-guard.sh: マージ以外は通す"
check "git push -u origin feat/x"        pass "$(bash_decision 'git push -u origin feat/x')"
check "git push origin feat/main-fix"    pass "$(bash_decision 'git push origin feat/main-fix')"
check "gh pr create"                     pass "$(bash_decision 'gh pr create --title t --body b')"
check "gh pr view"                       pass "$(bash_decision 'gh pr view 3 --json mergeable')"
check "gh api で PR を読む"              pass "$(bash_decision 'gh api repos/o/r/pulls/3')"
check "git merge main (手元の取り込み)"  pass "$(bash_decision 'git merge main')"
check "他のツール"                       pass "$(tool_decision Edit)"

echo
echo "merge-guard.sh: 逃げ道"
check "SV_MERGE_GUARD=0"                 pass "$(SV_MERGE_GUARD=0 bash_decision 'gh pr merge 3')"

echo
if [ "$failures" -gt 0 ]; then
  echo "FAILED: $failures 件"
  exit 1
fi
echo "OK"
