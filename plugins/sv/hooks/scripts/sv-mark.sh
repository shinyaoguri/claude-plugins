#!/usr/bin/env bash
# UserPromptSubmit hook — ユーザーが /sv (または /sv:sv) を打ったら、このセッションに
# 「学生リポを指導している」印を置く。
#
# 印があるあいだ merge-guard.sh が教員側のマージを deny する。教員の PR は常に学生が
# マージする (ADR 0033)。スキルの指示だけでは、グローバル CLAUDE.md の「green なら
# マージまで進める」既定に長いセッションで負けるため、仕組みで止める。
#
# 印を書くのはフック自身 (スキルから呼ぶ Bash には session_id が渡らない)。置き場は
# cwd を見ない — 指導はセッションの事実で、そのとき偶然どこにいたかとは関係がない
# (repo-standards の plan-gate-mark.sh と同じ作り)。
#
# 契約: stdin に UserPromptSubmit の JSON (.session_id / .prompt)。
# 出力なし・常に exit 0 (この hook は判断を下さない)。テストは scripts/test-sv-merge-guard.sh。
set -uo pipefail

input=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

session=$(printf '%s' "$input" | jq -r '.session_id // ""')
prompt=$(printf '%s' "$input" | jq -r '.prompt // ""')
[ -n "$session" ] || exit 0

# 先頭の空白を除いた 1 行目が /sv か /sv:sv で始まり、その後が空白か行末のときだけ
first=$(printf '%s\n' "$prompt" | sed -n '1s/^[[:space:]]*//p')
printf '%s\n' "$first" | grep -Eq '^/(sv:)?sv([[:space:]]|$)' || exit 0

dir="${SV_STATE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sv}"
mkdir -p "$dir" 2>/dev/null || exit 0
: > "$dir/$session.active"

# 0 バイトの印が溜まり続けないよう掃除する。セッションはこれより長く生きない
find "$dir" -type f -name '*.active' -mtime +30 -delete 2>/dev/null

exit 0
