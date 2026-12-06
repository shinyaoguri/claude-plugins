#!/usr/bin/env bash
# rs-work-queue-marks.sh (作業キューの印の名前の解決) のテスト。
# 一時 git リポに宣言 .github/work-queue.json を置き、出力 JSON をそのまま検証する
# (関数を source しない — 読む側 3 か所との契約ごと守るため)。
#
#   bash scripts/test-rs-work-queue-marks.sh
set -uo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
target="$repo_root/plugins/repo-standards/scripts/rs-work-queue-marks.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failures=0

repo="$tmp/repo"
git -c init.defaultBranch=main init -q "$repo"
mkdir -p "$repo/sub"

# 環境変数は外から持ち込まない (手元の設定でテストの結果が変わらないように)
unset RS_WORK_QUEUE_TRIAGED RS_WORK_QUEUE_IN_PROGRESS RS_PLAN_PASS_LABEL

run() { ( cd "${cwd:-$repo}" && bash "$target" 2>/dev/null ); }

# assert <期待> <ケース名> <jq フィルタ>
assert() {
  local want=$1 name=$2 filter=$3 got
  got=$(printf '%s\n' "$out" | jq -r "$filter" 2>/dev/null)
  if [ "$got" = "$want" ]; then
    echo "  [ok]   ${name} → ${got:-(空)}"
  else
    echo "  [FAIL] ${name} → 期待「${want}」/ 実際「${got}」"
    failures=$((failures + 1))
  fi
}

declare_marks() { mkdir -p "$repo/.github"; printf '%s\n' "$1" > "$repo/.github/work-queue.json"; }

echo "== 宣言が無い =="
out=$(run)
assert "verify: triaged default"     "トリアージ印は既定"   '"\(.triaged.name) \(.triaged.source)"'
assert "status: in progress default" "着手印は既定"         '"\(.in_progress.name) \(.in_progress.source)"'
assert ""                            "宣言の置き場は空"     '.declaration'
assert "0E8A16 0052CC"               "作るときの色を返す"   '"\(.triaged.color) \(.in_progress.color)"'
assert "yes"                         "作るときの説明を返す" 'if (.triaged.description | length) > 0 and (.in_progress.description | length) > 0 then "yes" else "no" end'

echo "== 両方を宣言 =="
declare_marks '{"marks":{"triaged":"ready","in_progress":"wip"}}'
out=$(run)
assert "ready declared"          "トリアージ印を宣言から"   '"\(.triaged.name) \(.triaged.source)"'
assert "wip declared"            "着手印を宣言から"         '"\(.in_progress.name) \(.in_progress.source)"'
assert ".github/work-queue.json" "宣言の置き場を名乗る"     '.declaration'
out=$(cwd="$repo/sub" run)
assert "wip"                     "サブディレクトリからでもリポの宣言を読む" '.in_progress.name'

echo "== 片方だけ宣言 (空の欄で名前がずれない) =="
declare_marks '{"marks":{"in_progress":"wip"}}'
out=$(run)
assert "verify: triaged default" "宣言の無い側は既定"   '"\(.triaged.name) \(.triaged.source)"'
assert "wip declared"            "宣言した側はそのまま" '"\(.in_progress.name) \(.in_progress.source)"'

echo "== 環境変数は宣言より強い =="
declare_marks '{"marks":{"triaged":"ready","in_progress":"wip"}}'
out=$(RS_WORK_QUEUE_TRIAGED=t RS_WORK_QUEUE_IN_PROGRESS=p run)
assert "t env p env" "両方とも環境変数" '"\(.triaged.name) \(.triaged.source) \(.in_progress.name) \(.in_progress.source)"'
out=$(RS_PLAN_PASS_LABEL=legacy run)
assert "legacy env" "RS_PLAN_PASS_LABEL もトリアージ印として読む (互換)" '"\(.triaged.name) \(.triaged.source)"'
out=$(RS_WORK_QUEUE_TRIAGED=new RS_PLAN_PASS_LABEL=legacy run)
assert "new" "新しい名前の環境変数が互換の名前より強い" '.triaged.name'

echo "== 壊れた宣言 =="
declare_marks 'JSON ではない'
out=$(run)
assert "verify: triaged status: in progress" "既定に倒す" '"\(.triaged.name) \(.in_progress.name)"'
assert "yes" "理由を declaration_error に書く" 'if (.declaration_error | length) > 0 then "yes" else "no" end'
declare_marks '{"labels":{}}'
out=$(run)
assert "yes" ".marks が無いのも壊れた宣言として扱う" 'if (.declaration_error | length) > 0 then "yes" else "no" end'

echo "== git リポジトリの外 =="
out=$(cwd="$tmp" run)
assert "verify: triaged" "既定を返す" '.triaged.name'

echo
if [ "$failures" = "0" ]; then
  echo "rs-work-queue-marks: 全ケース ok"
else
  echo "rs-work-queue-marks: $failures 件 FAIL"
  exit 1
fi
