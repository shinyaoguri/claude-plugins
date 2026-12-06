#!/usr/bin/env bash
# 作業キューの印 (トリアージ印・着手印) の名前を 1 か所で解決する。読む側 (rs-inflight.sh /
# hooks/scripts/plan-pass.sh / next-task スキル) はすべてこれを呼び、名前を自分で持たない
# (claude-plugins#237: 名前を決め打ちしていたので、別の綴りで運用するリポで除外が効かず、
# 規約と別のラベルを作ってしまっていた)。
#
# 状態は印 2 つで表す (claude-plugins#242):
#   triaged     … 完了条件が人の判断で固まっている = 着手できる
#   in_progress … 誰かが着手している = 作業中
#   どちらも無い open な Issue は「議論が要る (未トリアージを含む)」とみなし、専用の印は作らない
#
# 名前の決まり方 (先に当たったものを使う):
#   1. 環境変数 RS_WORK_QUEUE_TRIAGED / RS_WORK_QUEUE_IN_PROGRESS
#      (triaged は互換のため RS_PLAN_PASS_LABEL も読む)
#   2. リポジトリの宣言 .github/work-queue.json (任意):
#        {"marks": {"triaged": "verify: triaged", "in_progress": "status: in progress"}}
#   3. 既定値 (上と同じ綴り)
#
# **色と説明の定義はここだけ**に置く。ラベルを作る側 (next-task の手順 5・監査の fix) は
# ここが返す値を使い、手順書に色をべた書きしない (リポごとに見た目がずれた原因 — #242)。
#
# 出力 (1 行の JSON):
#   {"declaration":"<path|''>","declaration_error":"<''|理由>",
#    "triaged":{"name","source","color","description"},
#    "in_progress":{"name","source","color","description"}}
#   source は env / declared / default のどれか。
#
# 宣言が壊れていても止めず、既定値に倒して declaration_error に理由を書く (読む側の多くは
# フックで、ここで落ちると判定ごと素通しになるため)。jq 不在だけは非 0 で落ちる。
set -uo pipefail

command -v jq >/dev/null 2>&1 || { echo "NG: jq が無い (brew install jq)" >&2; exit 1; }

default_triaged="verify: triaged"
default_in_progress="status: in progress"

root=$(git rev-parse --show-toplevel 2>/dev/null) || root=""
declaration=""
declaration_error=""
declared_triaged=""
declared_in_progress=""
if [ -n "$root" ] && [ -f "$root/.github/work-queue.json" ]; then
  declaration=".github/work-queue.json"
  # 片方だけの宣言もある。タブ区切りで 1 回に読むと、空の欄が IFS の空白扱いで潰れて
  # 名前が隣の欄へずれるので、欄ごとに引く
  if jq -e '.marks | type == "object"' "$root/$declaration" >/dev/null 2>&1; then
    declared_triaged=$(jq -r '.marks.triaged // "" | tostring' "$root/$declaration")
    declared_in_progress=$(jq -r '.marks.in_progress // "" | tostring' "$root/$declaration")
  else
    declaration_error="$declaration を読めない (JSON でないか .marks が無い) — 既定値を使う"
  fi
fi

# pick <環境変数の値> <宣言の値> <既定値> → "<名前>\t<source>"
pick() {
  if [ -n "$1" ]; then printf '%s\tenv' "$1"
  elif [ -n "$2" ]; then printf '%s\tdeclared' "$2"
  else printf '%s\tdefault' "$3"
  fi
}

IFS=$'\t' read -r triaged triaged_src < <(pick \
  "${RS_WORK_QUEUE_TRIAGED:-${RS_PLAN_PASS_LABEL:-}}" "$declared_triaged" "$default_triaged")
IFS=$'\t' read -r in_progress in_progress_src < <(pick \
  "${RS_WORK_QUEUE_IN_PROGRESS:-}" "$declared_in_progress" "$default_in_progress")

jq -cn --arg decl "$declaration" --arg err "$declaration_error" \
  --arg t "$triaged" --arg ts "$triaged_src" \
  --arg p "$in_progress" --arg ps "$in_progress_src" \
  '{declaration:$decl, declaration_error:$err,
    triaged:{name:$t, source:$ts, color:"0E8A16",
             description:"完了条件が人の判断で固まっている (着手できる印)"},
    in_progress:{name:$p, source:$ps, color:"0052CC",
                 description:"着手中 (並行セッションの重複着手を防ぐ排他印)"}}'
