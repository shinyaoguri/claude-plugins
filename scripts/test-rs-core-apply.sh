#!/usr/bin/env bash
# repo-standards プラグインの rs-core-apply.sh のテスト。
# gh をスタブに差し替え、表示・終了コードと、書き込みの中身を検証する (GitHub には触らない)。
#
# ここで守るのは、設定を壊さないこと:
#   既定では何も書かない / 既存の ruleset に触らない / 報告されない必須チェックを入れない / 戻せる
#
#   bash scripts/test-rs-core-apply.sh
set -uo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)
target="$repo_root/plugins/repo-standards/scripts/rs-core-apply.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export FAKE="$tmp/fake" XDG_STATE_HOME="$tmp/state"

failures=0
ok()   { echo "  [ok]   $1"; }
fail() { echo "  [FAIL] $1"; sed 's/^/         | /' "$tmp/out"; failures=$((failures + 1)); }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else fail "$name"; fi; }

# GET は $FAKE/<endpoint の / と ? を _ に>.json (無ければ 404)。書き込みは writes.jsonl に 1 行ずつ残す
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
cmd=$1; shift
if [ "$cmd" = label ]; then
  if [ "$1" = list ]; then cat "$FAKE/labels.txt"; else jq -nc --arg l "$2" '{method:"LABEL",endpoint:$l}' >> "$FAKE/writes.jsonl"; fi
  exit 0
fi
method=GET endpoint="" expr="" input=0
while [ $# -gt 0 ]; do
  case "$1" in -X) method=$2; shift ;; --jq) expr=$2; shift ;; --input) input=1; shift ;; *) endpoint=$1 ;; esac
  shift
done
if [ "$method" != GET ]; then
  body=null; [ "$input" -eq 1 ] && body=$(cat)
  jq -nc --arg m "$method" --arg e "$endpoint" --argjson b "$body" '{method:$m,endpoint:$e,body:$b}' >> "$FAKE/writes.jsonl"
  if [ -f "$FAKE/fail-$method" ]; then echo "HTTP 403" >&2; exit 1; fi
  exit 0
fi
f="$FAKE/$(tr '/?' '__' <<<"$endpoint").json"
[ -f "$f" ] || { echo "HTTP 404" >&2; exit 1; }
if [ -n "$expr" ]; then jq -r "$expr" "$f"; else cat "$f"; fi
STUB
chmod +x "$tmp/bin/gh"

good='{"allow_squash_merge":true,"allow_merge_commit":false,"allow_rebase_merge":false,"squash_merge_commit_title":"PR_TITLE","squash_merge_commit_message":"PR_BODY","delete_branch_on_merge":true,"allow_auto_merge":true,"private":false,"archived":false,"default_branch":"main","permissions":{"admin":true},"security_and_analysis":{"secret_scanning":{"status":"enabled"},"secret_scanning_push_protection":{"status":"enabled"}}}'
put() { printf '%s' "$2" > "$FAKE/$1.json"; }
# reset — 何もかも揃い、ruleset だけが無い、workflow のあるリポにする
reset() {
  rm -rf "$FAKE"; mkdir -p "$FAKE"; : > "$FAKE/writes.jsonl"
  put repos_o_r "$good"; put repos_o_r_vulnerability-alerts ''
  put repos_o_r_rulesets_includes_parents=false '[]'; put repos_o_r_rules_branches_main '[]'
  put repos_o_r_contents_.github_workflows_repo-core.yml_ref=main '{}'
  put repos_o_r_pulls_state=all\&per_page=5 '[{"head":{"sha":"abc"}}]'
  put repos_o_r_commits_main_check-runs_per_page=100 '{"check_runs":[{"name":"build"}]}'
  put repos_o_r_commits_abc_check-runs_per_page=100 '{"check_runs":[{"name":"test"}]}'
  printf 'bug\nstatus: in progress\nno-issue\n' > "$FAKE/labels.txt"
}
run() { PATH="$tmp/bin:$PATH" bash "$target" "$@" > "$tmp/out" 2>&1; got=$?; }
writes() { jq -sc "$1" "$FAKE/writes.jsonl"; }
wrote() { jq -se "$1" "$FAKE/writes.jsonl"; }

echo "== 表示だけ"
reset; put repos_o_r "$(jq -c '.allow_merge_commit=true' <<<"$good")"; run o/r
check "足りなければ exit 1" [ "$got" -eq 1 ]
check "何も書かない" wrote 'length == 0'
check "足りない設定を名指しする" grep -q 'allow_merge_commit' "$tmp/out"

echo "== 適用"
reset; put repos_o_r "$(jq -c '.allow_merge_commit=true | .security_and_analysis.secret_scanning.status="disabled"' <<<"$good")"
rm "$FAKE/repos_o_r_vulnerability-alerts.json"; echo bug > "$FAKE/labels.txt"
run o/r --apply --check test
check "exit 0" [ "$got" -eq 0 ]
check "違う設定だけを書く" wrote 'map(select(.method=="PATCH").body)[0] == {"allow_merge_commit":false,"security_and_analysis":{"secret_scanning":{"status":"enabled"}}}'
check "脆弱性アラートを有効にする" wrote 'any(.[]; .method=="PUT" and .endpoint=="repos/o/r/vulnerability-alerts")'
check "無いラベルを 2 つ作る" wrote '[.[] | select(.method=="LABEL").endpoint] == ["status: in progress","no-issue"]'
check "ruleset に 6 種の規則が入る" wrote 'map(select(.method=="POST").body)[0].rules | map(.type) | sort == ["deletion","non_fast_forward","pull_request","required_linear_history","required_signatures","required_status_checks"]'
check "必須チェックは指定した CI と核" wrote 'map(select(.method=="POST").body)[0].rules[] | select(.type=="required_status_checks").parameters.required_status_checks | map(.context) == ["repo-core / check","test"]'
saved=$(ls "$XDG_STATE_HOME"/repo-core/*.repo.json)
check "変えたキーの元の値を保存する" jq -e '. == {"allow_merge_commit":true,"security_and_analysis":{"secret_scanning":{"status":"disabled"}}}' "$saved"
check "戻し方を出す" grep -q -- "--input $saved" "$tmp/out"

echo "== 必須チェック"
reset; run o/r --apply --check tset
check "報告されていない名前なら止まり、何も書かない" eval '[ "$got" -eq 1 ] && wrote "length == 0"'
check "あるものを示す" grep -q 'build,test' "$tmp/out"
reset; rm "$FAKE"/repos_o_r_contents_*; run o/r --apply
check "workflow が無ければ核のチェックを必須にしない" wrote 'map(select(.method=="POST").body)[0].rules | all(.type != "required_status_checks")'
check "CI を待たない auto-merge を警告する" grep -q 'CI を待たずに' "$tmp/out"
reset; run o/r --apply --no-core-check --check test
check "--no-core-check" wrote 'map(select(.method=="POST").body)[0].rules[] | select(.type=="required_status_checks").parameters.required_status_checks | map(.context) == ["test"]'
reset; run o/r --apply --no-pr-rule
check "--no-pr-rule は PR 必須も必須チェックも入れない" wrote 'map(select(.method=="POST").body)[0].rules | map(.type) | sort == ["deletion","non_fast_forward","required_linear_history","required_signatures"]'

echo "== 既存の ruleset"
all='[{"type":"deletion","ruleset_id":9},{"type":"non_fast_forward","ruleset_id":9},{"type":"required_linear_history","ruleset_id":9},{"type":"required_signatures","ruleset_id":9},{"type":"pull_request","ruleset_id":9},{"type":"required_status_checks","ruleset_id":9,"parameters":{"required_status_checks":[{"context":"repo-core / check"},{"context":"other"}]}}]'
reset; put repos_o_r_rulesets_includes_parents=false '[{"id":9,"name":"main-protection"}]'; put repos_o_r_rules_branches_main "$all"; run o/r --apply
check "ほかの ruleset が満たしていれば何も足さない" eval '[ "$got" -eq 0 ] && wrote "length == 0"'
put repos_o_r_rules_branches_main "$(jq -c 'map(select(.type != "required_signatures"))' <<<"$all")"; run o/r --apply
check "1 つ欠けたら repo-core を足し、既存には書かない" wrote 'map([.method,.endpoint]) == [["POST","repos/o/r/rulesets"]]'

echo "== 打ち直し"
reset; run o/r --apply --check test; made=$(writes 'map(select(.method=="POST").body)[0]')
: > "$FAKE/writes.jsonl"; put repos_o_r_rulesets_includes_parents=false '[{"id":5,"name":"repo-core"}]'; put repos_o_r_rulesets_5 "$made"
put repos_o_r_rules_branches_main "$(jq -c '[.rules[] | .ruleset_id=5]' <<<"$made")"; run o/r --apply --check test
check "2 回目は何も変えない" eval '[ "$got" -eq 0 ] && wrote "length == 0"'
run o/r
check "--check を付け忘れても、前に必須にしたものは外れない" eval '[ "$got" -eq 0 ] && grep -q 揃っている "$tmp/out"'
run o/r --apply --check build
check "必須チェックを足すときは同じ ruleset を更新する" wrote '.[0].endpoint == "repos/o/r/rulesets/5" and (.[0].body.rules[] | select(.type=="required_status_checks").parameters.required_status_checks | map(.context) == ["build","repo-core / check","test"])'
check "更新前の ruleset を保存する" eval 'ls "$XDG_STATE_HOME"/repo-core/*.ruleset.json'

echo "== 断るもの"
reset; put repos_o_r "$(jq -c '.permissions.admin=false' <<<"$good")"; run o/r --apply; check "admin でない" eval '[ "$got" -eq 1 ] && wrote "length == 0"'
reset; put repos_o_r "$(jq -c '.archived=true' <<<"$good")"; run o/r --apply; check "アーカイブ済み" eval '[ "$got" -eq 1 ] && wrote "length == 0"'
reset; rm "$FAKE"/repos_o_r_rules_branches_main.json; run o/r --apply; check "今の規則を読めないときは書かない" eval '[ "$got" -eq 1 ] && wrote "length == 0"'
reset; : > "$FAKE/fail-POST"; run o/r --apply; check "書き込みに失敗したら exit 1" eval '[ "$got" -eq 1 ] && grep -q "NG: ruleset" "$tmp/out"'
reset; put repos_o_r "$(jq -c '.private=true | del(.security_and_analysis)' <<<"$good")"; run o/r; check "非公開リポに secret scanning を求めない" eval '! grep -q secret_scanning "$tmp/out"'
run; check "リポ名が無ければ使い方" [ "$got" -eq 2 ]
run o/r --no-pr-rule --check test; check "矛盾する指定は断る" [ "$got" -eq 1 ]

echo
[ "$failures" -eq 0 ] && echo "OK: rs-core-apply" || { echo "NG: $failures 件" >&2; exit 1; }
