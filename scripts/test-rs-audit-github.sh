#!/usr/bin/env bash
# repo-standards プラグインの rs-audit-github.sh の判定テスト。
# 実際の gh 認証・API に依存しないよう、PATH 先頭に fake gh を置いて応答を注入する。
# 関数を source せずエンドツーエンドで見るのは、正本との契約 (出力スキーマ) ごと守るため。
#
#   bash scripts/test-rs-audit-github.sh
set -uo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
target="$repo_root/plugins/repo-standards/scripts/rs-audit-github.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failures=0

# 最小 manifest。いずれも builtin 判定で、ruleset / classic protection の両方を見る 3 項目
manifest="$tmp/standards.json"
cat > "$manifest" <<'EOF'
{
  "version": 1,
  "items": [
    {
      "id": "gh-required-checks",
      "layer": "github",
      "level": "required",
     
      "check": { "type": "builtin", "name": "required_checks_configured" },
      "why": "テスト用",
      "fix": "テスト用"
    },
    {
      "id": "gh-signatures-required",
      "layer": "github",
      "level": "recommended",
     
      "check": { "type": "builtin", "name": "main_signatures_required" },
      "why": "テスト用",
      "fix": "テスト用"
    },
    {
      "id": "no-stale-branches",
      "layer": "github",
      "level": "recommended",
     
      "check": { "type": "builtin", "name": "no_stale_branches" },
      "why": "テスト用",
      "fix": "テスト用"
    },
    {
      "id": "gh-work-queue-marks",
      "layer": "github",
      "level": "recommended",
      "check": { "type": "builtin", "name": "work_queue_marks_exist" },
      "why": "テスト用",
      "fix": "テスト用"
    },
    {
      "id": "work-queue-no-dropped",
      "layer": "github",
      "level": "recommended",
      "check": { "type": "builtin", "name": "work_queue_no_dropped" },
      "why": "テスト用",
      "fix": "テスト用"
    },
    {
      "id": "gh-linear-history",
      "layer": "github",
      "level": "recommended",
     
      "check": { "type": "builtin", "name": "main_linear_history" },
      "why": "テスト用",
      "fix": "テスト用"
    }
  ]
}
EOF

# fake gh: 応答は $FAKE_GH_DIR のファイルで定義する。
#   api <endpoint>       → $FAKE_GH_DIR/<endpoint の / を _ に>.json (無ければ exit 1)
#   --jq EXPR            → 応答ファイルに jq -r を適用
#   auth status          → $FAKE_GH_AUTH_EXIT (既定 0)
#   label list --search X → $FAKE_GH_DIR/labels.txt に X と同じ行があればそれを返す (無ければ exit 1)
#   issue list / pr list → $FAKE_GH_DIR/issues.json / prs.json (無ければ exit 1)
bin="$tmp/bin"
mkdir -p "$bin"
cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
cmd=${1:-}; shift || true
case "$cmd" in
  auth) exit "${FAKE_GH_AUTH_EXIT:-0}" ;;
  repo) echo "tester/dummy" ;;
  label)
    want="" prev=""
    for a in "$@"; do [ "$prev" = "--search" ] && want=$a; prev=$a; done
    [ -f "$FAKE_GH_DIR/labels.txt" ] || exit 1
    grep -Fx -- "$want" "$FAKE_GH_DIR/labels.txt" || true ;;
  issue) [ -f "$FAKE_GH_DIR/issues.json" ] || exit 1; cat "$FAKE_GH_DIR/issues.json" ;;
  pr)    [ -f "$FAKE_GH_DIR/prs.json" ] || exit 1; cat "$FAKE_GH_DIR/prs.json" ;;
  api)
    endpoint="" jqexpr=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --jq) jqexpr=$2; shift 2 ;;
        -f|-F) shift 2 ;;
        -*) shift ;;
        *) endpoint=$1; shift ;;
      esac
    done
    f="$FAKE_GH_DIR/$(printf '%s' "$endpoint" | tr '/' '_').json"
    [ -f "$f" ] || exit 1
    if [ -n "$jqexpr" ]; then jq -r "$jqexpr" "$f"; else cat "$f"; fi
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$bin/gh"

# 共通の API 応答 (public / main / 非アーカイブ、ruleset 無し、classic protection 無し)
gh_dir="$tmp/gh-responses"
mkdir -p "$gh_dir"
cat > "$gh_dir/repos_tester_dummy.json" <<'EOF'
{ "private": false, "default_branch": "main", "archived": false }
EOF
echo '[]' > "$gh_dir/repos_tester_dummy_rulesets.json"

# 日付は固定値にしない — fixture の絶対時刻が古びて赤くなる事故を避ける (setup#36)
days_ago() {
  date -u -v-"$1"d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "$1 days ago" +%Y-%m-%dT%H:%M:%SZ
}

# graphql: ブランチ一覧と最終コミット日時 (no_stale_branches が読む)
write_graphql() {  # write_graphql <dir> <name:daysAgo>...
  local dir=$1; shift
  local nodes="" n d
  for pair in "$@"; do
    n=${pair%%:*}; d=${pair##*:}
    [ -n "$nodes" ] && nodes="$nodes,"
    nodes="$nodes{\"name\":\"$n\",\"target\":{\"committedDate\":\"$(days_ago "$d")\"}}"
  done
  printf '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"refs":{"nodes":[%s]}}}}' \
    "$nodes" > "$dir/graphql.json"
}
write_graphql "$gh_dir" "main:400" "feature:3"

# run <dir> [env VAR=VAL ...] → 対象スクリプトの出力
run() {
  local dir=$1; shift
  ( cd "$dir" && PATH="$bin:$PATH" FAKE_GH_DIR="$gh_dir" \
    REPO_STANDARDS_JSON="$manifest" "$@" bash "$target" )
}

# assert_eq <期待> <実際> <ケース名>
assert_eq() {
  local want=$1 got=$2 name=$3
  if [ "$got" = "$want" ]; then
    echo "  [ok]   $name → $got"
  else
    echo "  [FAIL] $name → 期待 $want / 実際 $got"
    failures=$((failures + 1))
  fi
}

echo "builtin_work_queue_marks_exist / builtin_work_queue_no_dropped:"

wq="$tmp/case-wq"
git init -q -b main "$wq"
git -C "$wq" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
status_of() { jq -r --arg id "$2" 'select(.id == $id) | .status' <<<"$1"; }
detail_of() { jq -r --arg id "$2" 'select(.id == $id) | .detail' <<<"$1"; }
P='{"name":"status: in progress"}'

printf 'verify: triaged\nstatus: in progress\n' > "$gh_dir/labels.txt"
printf '[{"number":5,"title":"x","labels":[%s],"updatedAt":"2020-01-01T00:00:00Z"},
         {"number":6,"title":"y","labels":[],"updatedAt":"2020-01-01T00:00:00Z"}]' "$P" > "$gh_dir/issues.json"
echo '[]' > "$gh_dir/prs.json"
out=$(run "$wq" env)
assert_eq ok   "$(status_of "$out" gh-work-queue-marks)"   "印が両方あれば ok"
assert_eq warn "$(status_of "$out" work-queue-no-dropped)" "着手印だけ残った Issue があれば warn"
assert_eq yes  "$(detail_of "$out" work-queue-no-dropped | grep -q '#5' && echo yes || echo no)" "detail にその番号を出す"

printf '[{"number":5,"title":"x","labels":[%s],"updatedAt":"%s"}]' "$P" "$(days_ago 0)" > "$gh_dir/issues.json"
out=$(run "$wq" env)
assert_eq ok "$(status_of "$out" work-queue-no-dropped)" "最近動いた着手印は dropped でない"
assert_eq "ready 0 / busy 1 / discuss 0" "$(detail_of "$out" work-queue-no-dropped)" "件数を detail に出す"

printf 'verify: triaged\n' > "$gh_dir/labels.txt"
out=$(run "$wq" env)
assert_eq warn "$(status_of "$out" gh-work-queue-marks)" "片方の印が無ければ warn"
assert_eq yes "$(detail_of "$out" gh-work-queue-marks | grep -q 'status: in progress' && echo yes || echo no)" "無い印の名前を出す"
assert_eq blocked "$(status_of "$out" work-queue-no-dropped)" "着手印が無ければ dropped の判定は blocked"

mkdir -p "$wq/.github"
printf '{"marks":{"in_progress":"wip"}}' > "$wq/.github/work-queue.json"
printf 'verify: triaged\nwip\n' > "$gh_dir/labels.txt"
out=$(run "$wq" env)
assert_eq ok "$(status_of "$out" gh-work-queue-marks)" "宣言した綴りの印があれば ok"
rm -rf "$wq/.github"

printf 'verify: triaged\nstatus: in progress\n' > "$gh_dir/labels.txt"
rm "$gh_dir/issues.json"
out=$(run "$wq" env)
assert_eq skip "$(status_of "$out" work-queue-no-dropped)" "Issue 一覧を読めなければ skip"
echo '[]' > "$gh_dir/issues.json"; rm "$gh_dir/prs.json"
out=$(run "$wq" env)
assert_eq skip "$(status_of "$out" work-queue-no-dropped)" "PR 一覧を読めなければ skip (dropped に倒さない)"

cp "$gh_dir/repos_tester_dummy.json" "$tmp/repo.bak"
echo '{ "private": false, "default_branch": "main", "archived": false, "has_issues": false }' > "$gh_dir/repos_tester_dummy.json"
out=$(run "$wq" env)
assert_eq blocked "$(status_of "$out" gh-work-queue-marks)" "Issues が無効なら blocked"
cp "$tmp/repo.bak" "$gh_dir/repos_tester_dummy.json"
rm -f "$gh_dir/labels.txt" "$gh_dir/issues.json" "$gh_dir/prs.json"
out=$(run "$wq" env)
assert_eq skip "$(status_of "$out" gh-work-queue-marks)" "ラベル一覧を読めなければ skip"

echo "builtin_required_checks_configured:"

# .yml の workflow がある通常ケース: ruleset も classic も無いので ng
dir="$tmp/case-yml"
mkdir -p "$dir/.github/workflows"
git init -q -b main "$dir"
touch "$dir/.github/workflows/ci.yml"
assert_eq ng "$(run "$dir" env | jq -r 'select(.id == "gh-required-checks") | .status')" \
  ".yml の workflow → 保護なしなら ng"

# .yaml のみの workflow でも「CI 無し」扱い (skip) にしない (#34 で塞いだ穴)
dir="$tmp/case-yaml"
mkdir -p "$dir/.github/workflows"
git init -q -b main "$dir"
touch "$dir/.github/workflows/ci.yaml"
assert_eq ng "$(run "$dir" env | jq -r 'select(.id == "gh-required-checks") | .status')" \
  ".yaml のみの workflow でも判定する"

# workflow が無いのは「対象外」ではなく前提未達 (ci-workflow-exists 待ち)。skip に落とすと
# CI を後から足したときに required 項目を拾い直す契機が消える (#97 の実害)
dir="$tmp/case-none"
git init -q -b main "$dir"
out=$(run "$dir" env)
assert_eq blocked "$(jq -r 'select(.id == "gh-required-checks") | .status' <<<"$out")" \
  "workflow が無ければ blocked (skip ではない)"
assert_eq ci-workflow-exists \
  "$(jq -r 'select(.id == "gh-required-checks") | .detail | capture("(?<p>[a-z-]+) 待ち") | .p' <<<"$out")" \
  "blocked の detail に前提の id が入る"
# 当てる先は前提側の項目にあるので、保留の行に fix は載せない
assert_eq "" "$(jq -r 'select(.id == "gh-required-checks") | .fix // ""' <<<"$out")" \
  "blocked に fix は付かない"

echo
echo "classic branch protection へのフォールバック (ruleset 未使用のリポ):"

# ruleset は空。保護は classic branch protection 側にだけ入っている構成 (#51 の再現条件)
gh_dir_classic="$tmp/gh-responses-classic"
mkdir -p "$gh_dir_classic"
cp "$gh_dir/repos_tester_dummy.json" "$gh_dir_classic/"
echo '[]' > "$gh_dir_classic/repos_tester_dummy_rulesets.json"
cat > "$gh_dir_classic/repos_tester_dummy_branches_main_protection.json" <<'EOF'
{
  "required_signatures": { "enabled": true },
  "required_linear_history": { "enabled": true },
  "required_status_checks": { "contexts": ["ci"] }
}
EOF

dir="$tmp/case-classic"
mkdir -p "$dir/.github/workflows"
git init -q -b main "$dir"
touch "$dir/.github/workflows/ci.yml"
out=$(run "$dir" env FAKE_GH_DIR="$gh_dir_classic")
assert_eq ok "$(jq -r 'select(.id == "gh-signatures-required") | .status' <<<"$out")" \
  "classic の required_signatures で ok"
assert_eq ok "$(jq -r 'select(.id == "gh-linear-history") | .status' <<<"$out")" \
  "classic の required_linear_history で ok"
assert_eq ok "$(jq -r 'select(.id == "gh-required-checks") | .status' <<<"$out")" \
  "classic の required_status_checks で ok"

# classic protection はあるが当該項目が無効: フォールバックが無条件 ok にならないことを見る
gh_dir_off="$tmp/gh-responses-classic-off"
mkdir -p "$gh_dir_off"
cp "$gh_dir/repos_tester_dummy.json" "$gh_dir_off/"
echo '[]' > "$gh_dir_off/repos_tester_dummy_rulesets.json"
cat > "$gh_dir_off/repos_tester_dummy_branches_main_protection.json" <<'EOF'
{
  "required_signatures": { "enabled": false },
  "required_linear_history": { "enabled": false }
}
EOF
out=$(run "$dir" env FAKE_GH_DIR="$gh_dir_off")
assert_eq warn "$(jq -r 'select(.id == "gh-signatures-required") | .status' <<<"$out")" \
  "classic はあるが署名必須が無効なら warn"
assert_eq warn "$(jq -r 'select(.id == "gh-linear-history") | .status' <<<"$out")" \
  "classic はあるが直線履歴が無効なら warn"

# ruleset も classic も無い素の状態
out=$(run "$dir" env)
assert_eq warn "$(jq -r 'select(.id == "gh-signatures-required") | .status' <<<"$out")" \
  "保護なしなら署名必須は warn"
assert_eq warn "$(jq -r 'select(.id == "gh-linear-history") | .status' <<<"$out")" \
  "保護なしなら直線履歴は warn"

echo
echo "ruleset のマッチング (has_rule が拾う条件):"

# mk_ruleset_dir <ディレクトリ名> <enforcement> <include の JSON 配列> [exclude の JSON 配列]
# → 守りのルールを一式持つ ruleset だけがある fake 応答ディレクトリを作り、パスを返す
mk_ruleset_dir() {
  local d="$tmp/gh-$1"
  mkdir -p "$d"
  cp "$gh_dir/repos_tester_dummy.json" "$d/"
  jq -cn --arg e "$2" '[{ id: 1, name: "main-protection", enforcement: $e }]' \
    > "$d/repos_tester_dummy_rulesets.json"
  jq -n --arg e "$2" --argjson inc "$3" --argjson exc "${4:-[]}" '{
    id: 1, name: "main-protection", target: "branch", enforcement: $e,
    conditions: { ref_name: { include: $inc, exclude: $exc } },
    rules: [
      { type: "deletion" }, { type: "non_fast_forward" }, { type: "required_status_checks" },
      { type: "required_signatures" }, { type: "required_linear_history" }
    ]
  }' > "$d/repos_tester_dummy_rulesets_1.json"
  printf '%s' "$d"
}

# assert_ruleset <期待 required-checks> <期待 signatures/linear> <ケース名> <fake dir>
assert_ruleset() {
  local want_checks=$1 want_rec=$2 name=$3 d=$4 out
  out=$(run "$dir" env FAKE_GH_DIR="$d")
  assert_eq "$want_checks" "$(jq -r 'select(.id == "gh-required-checks") | .status' <<<"$out")" \
    "$name (必須チェック)"
  assert_eq "$want_rec" "$(jq -r 'select(.id == "gh-signatures-required") | .status' <<<"$out")" \
    "$name (署名必須)"
  assert_eq "$want_rec" "$(jq -r 'select(.id == "gh-linear-history") | .status' <<<"$out")" \
    "$name (直線履歴)"
}

# $dir は case-classic (workflow あり) を使い回す
assert_ruleset ok ok "~DEFAULT_BRANCH 指定の active ruleset" \
  "$(mk_ruleset_dir default active '["~DEFAULT_BRANCH"]')"

# default branch を ref 名で明示した書き方も拾う
assert_ruleset ok ok "refs/heads/main 明示の active ruleset" \
  "$(mk_ruleset_dir explicit active '["refs/heads/main"]')"

# enforcement が active でなければ守りとして機能していない (evaluate は「試験運用」)
assert_ruleset ng warn "enforcement が evaluate の ruleset は数えない" \
  "$(mk_ruleset_dir inactive evaluate '["~DEFAULT_BRANCH"]')"

# default branch を対象にしていない ruleset を根拠にしない
assert_ruleset ng warn "別ブランチ対象の ruleset は数えない" \
  "$(mk_ruleset_dir other active '["refs/heads/release/*"]')"

# ~ALL は全ブランチ (既定ブランチを含む)。署名必須を全ブランチへ掛ける形で使われる
assert_ruleset ok ok "~ALL 指定の active ruleset" \
  "$(mk_ruleset_dir all active '["~ALL"]')"

# fnmatch の glob が既定ブランチに当たる
assert_ruleset ok ok "refs/heads/ma* が既定ブランチに当たる" \
  "$(mk_ruleset_dir glob active '["refs/heads/ma*"]')"

# include に当たっても exclude で外されていれば数えない
assert_ruleset ng warn "~ALL でも exclude で既定ブランチを外していれば数えない" \
  "$(mk_ruleset_dir excluded active '["~ALL"]' '["refs/heads/main"]')"

echo
echo "前提不足時の skip_all:"

# gh 未認証: 全項目 skip でも _meta 行を出す (レポートのヘッダ材料)
dir="$tmp/case-noauth"
git init -q -b main "$dir"
out=$(run "$dir" env FAKE_GH_AUTH_EXIT=1)
assert_eq skip "$(jq -r 'select(.id == "gh-required-checks") | .status' <<<"$out")" \
  "未認証なら項目は skip"
assert_eq github "$(jq -r 'select(.id == "_meta") | .layer' <<<"$out")" \
  "未認証でも _meta 行がある"

echo
echo "no_stale_branches (GitHub に直接聞く。ADR 0026):"
dir="$tmp/case-stale"
git init -q -b main "$dir"

# 既定 fixture: main は 400 日前だが既定ブランチなので対象外、feature は 3 日前
assert_eq ok "$(run "$dir" env | jq -r 'select(.id == "no-stale-branches") | .status')" \
  "既定ブランチは古くても対象外"

gh_dir_stale="$tmp/gh-responses-stale"
mkdir -p "$gh_dir_stale"
cp "$gh_dir"/repos_tester_dummy*.json "$gh_dir_stale/"
write_graphql "$gh_dir_stale" "main:1" "old-feature:40" "fresh:3"
out=$( cd "$dir" && PATH="$bin:$PATH" FAKE_GH_DIR="$gh_dir_stale" \
  REPO_STANDARDS_JSON="$manifest" bash "$target" )
assert_eq warn "$(jq -r 'select(.id == "no-stale-branches") | .status' <<<"$out")" \
  "30 日を超えたブランチを検出する"
assert_eq "old-feature" \
  "$(jq -r 'select(.id == "no-stale-branches") | .detail | capture("ブランチ: (?<b>[^ ]+)") | .b' <<<"$out")" \
  "新しいブランチは挙げない"

# fetch の鮮度に依存しないことの裏返し: ローカルに ref が 1 本も無くても判定できる
assert_eq 0 "$( cd "$dir" && git branch -r | wc -l | tr -d ' ' )" \
  "ローカルにリモート追跡 ref が無い状態で上を判定している"

gh_dir_gql_fail="$tmp/gh-responses-gqlfail"
mkdir -p "$gh_dir_gql_fail"
cp "$gh_dir"/repos_tester_dummy*.json "$gh_dir_gql_fail/"
out=$( cd "$dir" && PATH="$bin:$PATH" FAKE_GH_DIR="$gh_dir_gql_fail" \
  REPO_STANDARDS_JSON="$manifest" bash "$target" )
assert_eq skip "$(jq -r 'select(.id == "no-stale-branches") | .status' <<<"$out")" \
  "ブランチ一覧を取れないときは skip (ng に倒さない)"

echo
echo "出力契約 (status は ok/ng/warn/blocked/skip/manual のみ):"
dir="$tmp/case-contract"
git init -q -b main "$dir"
bad=$(run "$dir" env | jq -r 'select(.id != "_meta") | .status' \
  | grep -cvE '^(ok|ng|warn|blocked|skip|manual)$' || true)
assert_eq 0 "$bad" "契約外の status が無い"

echo
if [ "$failures" -gt 0 ]; then
  echo "FAILED: $failures 件"
  exit 1
fi
echo "OK"
