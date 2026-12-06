#!/usr/bin/env bash
# open な Issue を「着手できる / 作業中 / 印だけ残った / 議論が要る」に分ける (claude-plugins#242)。
# 並行するエージェントが次の作業を 1 回で見つけるための材料で、repo-audit の
# work-queue-no-dropped もこれを呼ぶ。mokume-metal/mokume の scripts/ready-queue.sh の
# どのリポでも成り立つ部分を取り込んだもの (取り込まなかった部分は harvest-ledger.json)。
#
# ## ここは何も打たない
#
# 呼ぶのは gh issue list / gh pr list / gh label list / git worktree list / git for-each-ref
# だけで、ラベルも付けない。手元でいつ打っても安全である。
#
# ## 状態
#
# 印の名前は rs-work-queue-marks.sh が決める (既定 `verify: triaged` / `status: in progress`)。
#
#   busy     作業中。着手印があり、紐づく証拠 (下) のどれかがある。または着手印が無くても
#            open PR に紐づいている (PR を出した時点で誰かが持っている)
#   dropped  着手印があるのに、紐づく証拠がどれも無い。外し忘れか、中断したまま
#   ready    トリアージ印があり、busy でも dropped でもない
#   discuss  どちらの印も無く、PR にも紐づかない。**議論が要る (未トリアージを含む)**。
#            専用の印は作らない — 印を 2 つに保ち、トリアージで付ける手間を増やさない (#242)
#
# 紐づく証拠は 3 つ:
#   pr      open PR が閉じる (closingIssuesReferences。同じリポのものだけ)、または PR の
#           本文・題に `Refs #N` / `Part of #N` がある
#   name    worktree・ローカル枝・リモート追跡枝の名前に番号がある。名前の数字の連なりを
#           丸ごと番号として読む (927 が 1927 に当たらないように)。16 進のハッシュ片 (a-f を含む 6 桁以上の
#           語。`…-9e8dfe` や `agent-1a2b3c4d`) は照合の前に名前から落とす (9e8dfe が #9 に当たる)
#   recent  Issue の updatedAt が静けさの窓の内側。窓の既定は 3 日 (RS_WORK_QUEUE_QUIET_MINUTES)
#
# 閉じる側を本文の正規表現で拾わないのは、GitHub が確定した closingIssuesReferences と読み方
# が割れると「着手できる」に倒れるため。足す側 (Refs / Part of) は busy を増やすだけで、
# ready へは倒れないので本文から拾う。
#
# ## 出力 (JSON Lines)
#
#   {"kind":"_meta","repo","sources":{"gh"},"marks":{"triaged":{"name","exists"},
#    "in_progress":{"name","exists"}},"quiet_minutes","counts":{ready,busy,dropped,discuss},
#    "incomplete":[...]}
#   {"kind":"issue","number","title","state","reason"}   … ready, busy, dropped, discuss の順
#
# incomplete は読めなかったものの名前 (issues / prs / issues-capped)。**読めなかったものを
# ready に倒さない** — PR を読めなかったときは、着手印の無いトリアージ済みも busy に回し、
# 理由にそう書く。Issue 一覧を読めなければ issue 行を出さない (空と区別できるよう counts は null)。
#
# レポートツールでありゲートではない。何が取れなくても exit 0。jq 不在・リポジトリ外だけ非 0。
#
# テスト用の差し替え口: RS_WORK_QUEUE_QUIET_MINUTES (窓の分数)
set -uo pipefail

command -v jq >/dev/null 2>&1 || { echo "NG: jq が無い (brew install jq)" >&2; exit 1; }
git rev-parse --git-dir >/dev/null 2>&1 || { echo "NG: git リポジトリの中で実行する" >&2; exit 1; }

quiet_minutes="${RS_WORK_QUEUE_QUIET_MINUTES:-4320}"
case "$quiet_minutes" in ''|*[!0-9]*) quiet_minutes=4320 ;; esac
issue_limit=200

marks=$(bash "$(dirname "$0")/rs-work-queue-marks.sh") || exit 1
triaged=$(jq -r .triaged.name <<<"$marks")
in_progress=$(jq -r .in_progress.name <<<"$marks")

repo=""
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || repo=""
fi

meta() { # meta <gh> <triaged_exists> <in_progress_exists> <counts JSON> <incomplete JSON>
  jq -cn --arg repo "$repo" --argjson gh "$1" --arg t "$triaged" --argjson te "$2" \
    --arg p "$in_progress" --argjson pe "$3" --argjson q "$quiet_minutes" \
    --argjson counts "$4" --argjson inc "$5" \
    '{kind:"_meta",repo:$repo,sources:{gh:$gh},
      marks:{triaged:{name:$t,exists:$te},in_progress:{name:$p,exists:$pe}},
      quiet_minutes:$q,counts:$counts,incomplete:$inc}'
}

if [ -z "$repo" ]; then
  meta false null null null '[]'
  exit 0
fi

label_exists() { # --search で絞ってから完全一致 (--limit の外を見落とさない)
  local found
  found=$(gh label list --search "$1" --limit 100 --json name \
    --jq ".[] | select(.name == \"$1\") | .name" 2>/dev/null) || return 2
  [ -n "$found" ]
}
t_exists=false; label_exists "$triaged" && t_exists=true
p_exists=false; label_exists "$in_progress" && p_exists=true

incomplete=()
if ! issues=$(gh issue list --state open --limit "$issue_limit" \
    --json number,title,labels,updatedAt 2>/dev/null) || ! jq -e 'type == "array"' <<<"$issues" >/dev/null 2>&1; then
  incomplete+=(issues)
  meta true "$t_exists" "$p_exists" null "$(jq -cn '$ARGS.positional' --args "${incomplete[@]}")"
  exit 0
fi
[ "$(jq length <<<"$issues")" -ge "$issue_limit" ] && incomplete+=(issues-capped)

prs_ok=true
if ! prs=$(gh pr list --state open --limit 100 \
    --json number,title,body,headRefName,closingIssuesReferences 2>/dev/null) || ! jq -e 'type == "array"' <<<"$prs" >/dev/null 2>&1; then
  prs='[]'; prs_ok=false; incomplete+=(prs)
fi

# 手元とリモート追跡の名前。worktree は枝名とディレクトリ名の両方を見る (detached でも
# ディレクトリ名に番号が残る)。PR の枝名も足す (他マシンで切った枝でも PR があれば見える)
names=$(
  {
    git worktree list --porcelain 2>/dev/null | sed -n -e 's#^worktree .*/##p' -e 's#^branch refs/heads/##p'
    git for-each-ref --format='%(refname:short)' refs/heads refs/remotes 2>/dev/null
    jq -r '.[].headRefName // empty' <<<"$prs"
  } | jq -R . | jq -sc 'map(select(length > 0)) | unique'
)

rows=$(jq -c -n --argjson issues "$issues" --argjson prs "$prs" --argjson names "$names" \
  --arg repo "$repo" --arg t "$triaged" --arg p "$in_progress" \
  --argjson q "$quiet_minutes" --argjson prs_ok "$prs_ok" '
  # 名前から 16 進のハッシュ片を落としてから、数字の連なりを丸ごと番号として拾う
  # (部分一致で探さない — 1927 の枝が #927 に当たらない)
  def numbers_in_name:
    gsub("(?<![0-9A-Za-z])(?=[0-9a-f]*[a-f])[0-9a-f]{6,}(?![0-9A-Za-z])"; "")
    | [scan("[0-9]+") | tonumber];
  ($names | map(numbers_in_name) | add // [] | unique) as $named
  | ([$prs[] | (.closingIssuesReferences // [])[]
      | select((.url // "") | contains("/" + $repo + "/issues/")) | .number]
     + [$prs[] | ((.title // "") + "\n" + (.body // ""))
        | scan("(?i)(?:refs|part of)[[:space:]]*:?[[:space:]]*#([0-9]+)") | .[0] | tonumber]
     | unique) as $claimed
  | (now - $q * 60) as $quiet_before
  | $issues[]
  | (.labels // [] | map(.name)) as $labels
  | ($labels | index($p) != null) as $has_p
  | ($labels | index($t) != null) as $has_t
  | ([.number] | inside($claimed)) as $pr
  | ([.number] | inside($named)) as $name
  | (((.updatedAt // "1970-01-01T00:00:00Z") | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) > $quiet_before) as $recent
  | (if $has_p then
       if $pr then {state:"busy", reason:"着手印 + 紐づく open PR"}
       elif $name then {state:"busy", reason:"着手印 + 番号を含む worktree・枝"}
       elif $recent then {state:"busy", reason:"着手印 + 静けさの窓内に更新"}
       elif ($prs_ok | not) then {state:"busy", reason:"着手印あり。PR を読めず証拠を確かめていない"}
       else {state:"dropped", reason:"着手印があるのに PR・worktree・枝が無く、窓より前から動きが無い"}
       end
     elif $pr then {state:"busy", reason:"着手印は無いが open PR に紐づく"}
     elif $has_t then
       if $prs_ok then {state:"ready", reason:"トリアージ済み"}
       else {state:"busy", reason:"トリアージ済みだが PR を読めず、紐づきを確かめていない"}
       end
     else {state:"discuss", reason:"印が無い (議論が要る・未トリアージ)"}
     end) as $s
  | {kind:"issue", number, title, state:$s.state, reason:$s.reason}')

order='{"ready":0,"busy":1,"dropped":2,"discuss":3}'
counts=$(jq -sc '{ready:0,busy:0,dropped:0,discuss:0} as $z
  | reduce .[] as $r ($z; .[$r.state] += 1)' <<<"$rows")

meta true "$t_exists" "$p_exists" "$counts" "$(jq -cn '$ARGS.positional' --args "${incomplete[@]+"${incomplete[@]}"}")"
[ -n "$rows" ] && jq -sc --argjson o "$order" 'sort_by($o[.state], .number) | .[]' <<<"$rows"
exit 0
