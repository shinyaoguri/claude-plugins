#!/usr/bin/env bash
# PreToolUse(Bash|mcp__ccd_pr__set_auto_merge) hook — 学生リポを指導しているセッションで、
# 教員側のマージを止める。
#
# 教員の PR は常に学生がレビューしてマージする (ADR 0033)。開発の主導権を学生に残すため、
# 軽微な PR も例外にしない。対象は sv-mark.sh が印を置いたセッションだけで、印の無い
# セッション (自分のリポでの普段の作業) には一切効かない。
#
# 止めるもの:
#   - gh pr merge (--auto を含む)
#   - gh api の REST の merge (pulls/<n>/merge) と GraphQL の mergePullRequest /
#     enablePullRequestAutoMerge
#   - main / master を宛先にする git push (手元で merge して直接 push する抜け道)
#   - デスクトップアプリの auto-merge の設定 (mcp__ccd_pr__set_auto_merge)
# 宛先を書かない `git push` は、宛先が分からないので止めない (取りこぼしうる)。
#
# 契約: stdin に PreToolUse の JSON。素通しは無出力 + exit 0、止めるときは stdout に
# permissionDecision: deny。テストは scripts/test-sv-merge-guard.sh。
set -uo pipefail

# 一時的に止めたいときの逃げ道
[ "${SV_MERGE_GUARD:-1}" = "0" ] && exit 0

input=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

session=$(printf '%s' "$input" | jq -r '.session_id // ""')
[ -n "$session" ] || exit 0
dir="${SV_STATE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sv}"
[ -f "$dir/$session.active" ] || exit 0

tool=$(printf '%s' "$input" | jq -r '.tool_name // ""')
hit=""

if [ "$tool" = "mcp__ccd_pr__set_auto_merge" ]; then
  hit="auto-merge の設定"
elif [ "$tool" = "Bash" ]; then
  cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""')
  # 改行・シェルの区切りで文に分けてから見る (別の文の語を跨いで誤検知しないため)
  stmts=$(printf '%s\n' "$cmd" | tr ';&|' '\n\n\n')
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    case " $s " in
      *" gh "*)
        if printf '%s' "$s" | grep -Eq '(^|[[:space:]])pr[[:space:]]+merge([[:space:]]|$)'; then
          hit="gh pr merge"; break
        fi
        if printf '%s' "$s" | grep -Eq '(^|[[:space:]])api([[:space:]]|$)' \
          && printf '%s' "$s" | grep -Eq 'pulls/[0-9]+/merge|mergePullRequest|enablePullRequestAutoMerge'; then
          hit="gh api でのマージ"; break
        fi
        ;;
    esac
    if printf '%s' "$s" | grep -Eq '(^|[[:space:]])git([[:space:]]+[^[:space:]]+)*[[:space:]]+push([[:space:]]|$)'; then
        # push より後ろの語のうち、宛先が main / master の refspec
        rest=${s#*push}
        for w in $rest; do
          w=${w#+}
          case "$w" in
            main|master|*:main|*:master|*:refs/heads/main|*:refs/heads/master|refs/heads/main|refs/heads/master)
              hit="main への git push"; break 2 ;;
          esac
        done
    fi
  done <<EOF
$stmts
EOF
fi

[ -n "$hit" ] || exit 0

reason="学生リポを指導しているセッション (/sv で起動) なので、${hit}を止めました。教員の PR は常に学生がレビューしてマージします (ADR 0033)。PR の URL を学生に渡し、レビューとマージを頼む文面を下書きしてください。自分のリポの作業でこのセッションを使っているなら、別のセッションで行ってください (一時的に外すなら SV_MERGE_GUARD=0)。"

jq -n --arg r "$reason" \
  '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
