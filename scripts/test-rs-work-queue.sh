#!/usr/bin/env bash
# rs-work-queue.sh (open な Issue を ready / busy / dropped / discuss に分ける) のテスト。
# PATH 先頭の fake gh で応答を注入し、一時 git リポの worktree・枝で手元の証拠を組む。
# 関数を source せず出力 (JSON Lines) を検証する — 監査 (work-queue-no-dropped) と
# next-task が読む契約ごと守るため。fake gh は書き込み系の呼び出しを記録して失敗する。
#
#   bash scripts/test-rs-work-queue.sh
set -uo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
target="$repo_root/plugins/repo-standards/scripts/rs-work-queue.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
: > "$tmp/empty-gitconfig"
export GIT_CONFIG_GLOBAL="$tmp/empty-gitconfig"
unset RS_WORK_QUEUE_TRIAGED RS_WORK_QUEUE_IN_PROGRESS RS_PLAN_PASS_LABEL RS_WORK_QUEUE_QUIET_MINUTES

failures=0

# fake gh。RS_TEST_GH_AUTH=0 で未認証、RS_TEST_FAIL=issue|pr でその一覧の読み取りに失敗。
# label list は RS_TEST_LABELS (改行区切り) に --search の語と同じ名前があるときだけ返す
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") [ "${RS_TEST_GH_AUTH:-1}" = "1" ] ;;
  "repo view")   echo "acme/demo" ;;
  "label list")  want=""; prev=""
                 for a in "$@"; do [ "$prev" = "--search" ] && want=$a; prev=$a; done
                 printf '%s\n' "${RS_TEST_LABELS:-}" | grep -Fx -- "$want" || true ;;
  "issue list")  [ "${RS_TEST_FAIL:-}" = issue ] && exit 1; cat "$RS_TEST_ISSUES" ;;
  "pr list")     [ "${RS_TEST_FAIL:-}" = pr ] && exit 1; cat "$RS_TEST_PRS" ;;
  *)             echo "$*" >> "$RS_TEST_WRITES"; exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh"

recent=$(date -u +%Y-%m-%dT%H:%M:%SZ)
two_hours_ago=$(date -u -v-2H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '-2 hours' +%Y-%m-%dT%H:%M:%SZ)
old="2020-01-01T00:00:00Z"
T='{"name":"verify: triaged"}'; P='{"name":"status: in progress"}'
cat > "$tmp/issues.json" <<EOF
[{"number":1,"title":"トリアージ済み","labels":[$T],"updatedAt":"$old"},
 {"number":2,"title":"印なし","labels":[{"name":"bug"}],"updatedAt":"$old"},
 {"number":3,"title":"PR が閉じる","labels":[$P],"updatedAt":"$old"},
 {"number":4,"title":"2 時間前に動いた","labels":[$P],"updatedAt":"$two_hours_ago"},
 {"number":5,"title":"いま動いた","labels":[$P],"updatedAt":"$recent"},
 {"number":6,"title":"Refs で言及","labels":[$T],"updatedAt":"$old"},
 {"number":7,"title":"他リポの PR が閉じる","labels":[$T],"updatedAt":"$old"},
 {"number":8,"title":"印なしだが PR が閉じる","labels":[],"updatedAt":"$old"},
 {"number":9,"title":"ハッシュ片にしか番号が無い","labels":[$P],"updatedAt":"$old"},
 {"number":10,"title":"外し忘れ","labels":[$P],"updatedAt":"$old"},
 {"number":31,"title":"worktree の枝","labels":[$P],"updatedAt":"$old"},
 {"number":41,"title":"リモート追跡枝","labels":[$P],"updatedAt":"$old"},
 {"number":927,"title":"1927 にしか当たらない","labels":[$P],"updatedAt":"$old"},
 {"number":50,"title":"別の綴りの印","labels":[{"name":"ready"}],"updatedAt":"$old"}]
EOF
cat > "$tmp/prs.json" <<'EOF'
[{"number":100,"title":"fix: 直す","headRefName":"fix/thing","body":"Closes #3",
  "closingIssuesReferences":[{"number":3,"url":"https://github.com/acme/demo/issues/3"},
                             {"number":7,"url":"https://github.com/acme/other/issues/7"},
                             {"number":8,"url":"https://github.com/acme/demo/issues/8"}]},
 {"number":101,"title":"docs: 添える","headRefName":"docs/x","body":"Refs #6\n\n関連: #1",
  "closingIssuesReferences":null}]
EOF
export RS_TEST_ISSUES="$tmp/issues.json" RS_TEST_PRS="$tmp/prs.json" RS_TEST_WRITES="$tmp/writes"
: > "$RS_TEST_WRITES"

main="$tmp/repo"
git init -q "$main"
git -C "$main" symbolic-ref HEAD refs/heads/main
git -C "$main" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
git -C "$main" worktree add -q -b fix/issue-31-thing "$tmp/wt-a" >/dev/null 2>&1
git -C "$main" worktree add -q --detach "$tmp/foo-9e8dfe" >/dev/null 2>&1   # ハッシュ片の名前
git -C "$main" branch chore/1927-x
git -C "$main" update-ref refs/remotes/origin/feat/41-y HEAD

run() { ( cd "$main" && PATH="$tmp/bin:$PATH" bash "$target" 2>/dev/null ); }

# assert <期待> <ケース名> <jq フィルタ>
assert() {
  local want=$1 name=$2 filter=$3 got
  got=$(printf '%s\n' "$out" | jq -r "$filter" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')
  if [ "$got" = "$want" ]; then
    echo "  [ok]   ${name} → ${got:-(空)}"
  else
    echo "  [FAIL] ${name} → 期待「${want}」/ 実際「${got}」"
    failures=$((failures + 1))
  fi
}
state_of() { printf '.kind=="issue" and .number==%s' "$1"; }
st() { assert "$1" "$2" "select($(state_of "$3")) | .state"; }

export RS_TEST_LABELS=$'verify: triaged\nstatus: in progress'

echo "== 4 つの状態 =="
out=$(run)
st ready   "トリアージ済みで紐づきが無い"                 1
st discuss "どちらの印も無い = 議論が要る"                 2
st busy    "着手印 + PR が閉じる"                         3
st busy    "着手印 + 窓内の更新"                          5
st busy    "トリアージ済みでも Refs で言及されたら作業中"  6
st ready   "他リポの PR が閉じる番号は紐づきに数えない"    7
st busy    "着手印が無くても PR が閉じるなら作業中"        8
st dropped "着手印だけ残った"                             10
st busy    "worktree の枝名に番号"                        31
st busy    "リモート追跡枝の名前に番号"                   41
st discuss "宣言していない綴りの印は印として読まない"      50

echo "== 名前の照合 =="
st dropped "927 は 1927 の枝に当たらない"                927
st dropped "ハッシュ片 (foo-9e8dfe) を #9 と読まない"     9

echo "== 出力の形 =="
# jq は行ごとに読むので、並びは行をまたいで shell 側で見る
order=$(printf '%s\n' "$out" | jq -r 'select(.kind=="issue") | .state' | uniq | tr '\n' ' ' | sed 's/ *$//')
if [ "$order" = "ready busy dropped discuss" ]; then
  echo "  [ok]   状態の順に並ぶ → $order"
else
  echo "  [FAIL] 状態の順に並ぶ → 期待「ready busy dropped discuss」/ 実際「${order}」"; failures=$((failures + 1))
fi
assert "2 7 3 2" "counts (ready busy dropped discuss)" \
  'select(.kind=="_meta") | .counts | "\(.ready) \(.busy) \(.dropped) \(.discuss)"'
assert "true true" "印の実在を報告する" 'select(.kind=="_meta") | "\(.marks.triaged.exists) \(.marks.in_progress.exists)"'
assert "0" "incomplete は空" 'select(.kind=="_meta") | .incomplete | length'

echo "== 静けさの窓 =="
out=$(RS_WORK_QUEUE_QUIET_MINUTES=180 run)
st busy    "2 時間前の更新は 3 時間の窓の内側"   4
out=$(RS_WORK_QUEUE_QUIET_MINUTES=60 run)
st dropped "2 時間前の更新は 1 時間の窓の外側"   4

echo "== 宣言で印の綴りを変える =="
mkdir -p "$main/.github"
printf '{"marks":{"triaged":"ready"}}\n' > "$main/.github/work-queue.json"
out=$(RS_TEST_LABELS=$'ready\nstatus: in progress' run)
st ready   "宣言した綴りの印で着手できる"  50
st discuss "既定の綴りはもう印ではない"    1
assert "ready true" "宣言した名前で実在を確かめる" 'select(.kind=="_meta") | "\(.marks.triaged.name) \(.marks.triaged.exists)"'
rm -rf "$main/.github"

echo "== ラベルが無い =="
out=$(RS_TEST_LABELS="" run)
assert "false false" "実在しないと報告する" 'select(.kind=="_meta") | "\(.marks.triaged.exists) \(.marks.in_progress.exists)"'

echo "== PR を読めない =="
out=$(RS_TEST_FAIL=pr run)
assert "prs" "incomplete に名乗る" 'select(.kind=="_meta") | .incomplete | join(" ")'
st busy "トリアージ済みを ready に倒さない"  1
st busy "着手印を dropped に倒さない"        10

echo "== Issue 一覧を読めない =="
out=$(RS_TEST_FAIL=issue run)
assert "issues" "incomplete に名乗る" 'select(.kind=="_meta") | .incomplete | join(" ")'
assert "null" "counts は null (0 件と区別する)" 'select(.kind=="_meta") | .counts | tostring'
assert "" "issue 行を出さない" 'select(.kind=="issue") | .number'

echo "== gh 未認証 =="
out=$(RS_TEST_GH_AUTH=0 run)
assert "false" "sources.gh が false" 'select(.kind=="_meta") | .sources.gh | tostring'
assert "" "issue 行を出さない" 'select(.kind=="issue") | .number'

echo "== 何も打たない =="
if [ -s "$RS_TEST_WRITES" ]; then
  echo "  [FAIL] 読み取り以外の gh を呼んだ:"; sed 's/^/         | /' "$RS_TEST_WRITES"
  failures=$((failures + 1))
else
  echo "  [ok]   gh の呼び出しは読み取りだけ"
fi

echo "== 終了コード =="
( cd "$main" && PATH="$tmp/bin:$PATH" RS_TEST_FAIL=issue bash "$target" >/dev/null 2>&1 ); code=$?
[ "$code" = 0 ] && echo "  [ok]   読めなくても exit 0" || { echo "  [FAIL] 読めなくても exit 0 → $code"; failures=$((failures + 1)); }
( cd "$tmp" && bash "$target" >/dev/null 2>&1 ); code=$?
[ "$code" != 0 ] && echo "  [ok]   リポジトリ外では非 0 → $code" || { echo "  [FAIL] リポジトリ外では非 0"; failures=$((failures + 1)); }

echo
if [ "$failures" = "0" ]; then
  echo "rs-work-queue: 全ケース ok"
else
  echo "rs-work-queue: $failures 件 FAIL"
  exit 1
fi
