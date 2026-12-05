#!/usr/bin/env bash
# check-harvest.sh の判定テスト。
# gh を「API のパスごとに固定の JSON を返すスタブ」に差し替え、台帳と応答を組み立てて正本の
# スクリプトをそのまま実行し、exit code と指摘の文言を検証する (関数を source しない)。
#
#   bash scripts/test-harvest.sh
#
# GitHub には触らない。実際の API の応答の形は週次 CI が実挙動で確かめる。
set -uo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
target="$repo_root/scripts/check-harvest.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failures=0
seq_no=0

# gh api <path> [--jq <expr>] を $HARVEST_FIXTURE/<path の記号を _ にしたもの> から返す。無ければ 404 扱い
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = api ] || exit 1
key=$(printf '%s' "$2" | tr -c 'A-Za-z0-9._-' '_')
shift 2
f="$HARVEST_FIXTURE/$key"
[ -f "$f" ] || { echo "HTTP 404" >&2; exit 1; }
if [ "${1:-}" = --jq ]; then jq -r "$2" "$f"; else cat "$f"; fi
STUB
chmod +x "$tmp/bin/gh"

NOW=$(jq -n '"2026-12-05T00:00:00Z" | fromdateiso8601')
CUR=$(printf "a%.0s" {1..7}; printf "1%.0s" {1..33})
CUR2=$(printf "b%.0s" {1..7}; printf "2%.0s" {1..33})

dir=""
fx() { # fx <api path> <json>
  printf '%s\n' "$2" > "$dir/fx/$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
}

# repo_fixture <repo> <cursor> <compare status (空なら compare は 404)> <台帳位置の日付> <watch の docs/decisions のコミット JSON> <skills (空白区切り)>
repo_fixture() {
  local repo=$1 cursor=$2 status=$3 date=$4 commits=$5 skills=$6
  fx "repos/$repo" '{"default_branch": "main"}'
  [ -n "$status" ] && fx "repos/$repo/compare/$cursor...main" "{\"status\": \"$status\"}"
  fx "repos/$repo/commits/$cursor" "{\"commit\": {\"committer\": {\"date\": \"$date\"}}}"
  fx "repos/$repo/commits?sha=main&path=docs/decisions&since=$date&per_page=100" "$commits"
  fx "repos/$repo/commits?sha=main&path=AGENTS.md&since=$date&per_page=100" '[]'
  if [ -n "$skills" ]; then
    fx "repos/$repo/contents/.claude/skills?ref=main" \
      "$(tr " " "\n" <<<"$skills" | jq -R '{name: ., type: "dir"}' | jq -s '. + [{name: "README.md", type: "file"}]')"
  fi
}

commit() { # commit <sha> <date>
  printf '{"sha": "%s", "commit": {"committer": {"date": "%s"}}}' "$1" "$2"
}

new_case() {
  seq_no=$((seq_no + 1))
  dir="$tmp/case-$seq_no"
  mkdir -p "$dir/fx" "$dir/scripts"
  cp "$target" "$dir/scripts/check-harvest.sh"
}

# ledger <decisions JSON> : 取り込み元 a/x (位置 CUR) と b/y (位置 CUR2) の台帳
ledger() {
  jq -n --arg c1 "$CUR" --arg c2 "$CUR2" --argjson d "${1:-[]}" '{
    grace_days: 30,
    sources: {
      "a/x": {watch: ["docs/decisions/", "AGENTS.md"], reviewed_against: $c1, reviewed_at: "2026-10-01"},
      "b/y": {watch: ["docs/decisions/", "AGENTS.md"], reviewed_against: $c2, reviewed_at: "2026-10-01"}
    },
    decisions: $d
  }' > "$dir/ledger.json"
}

# check <ケース名> <期待 (ok|ng)> <出力に含まれるはずの語 (無ければ "")>
check() {
  local name=$1 want=$2 expect=$3 out got
  if out=$(PATH="$tmp/bin:$PATH" HARVEST_FIXTURE="$dir/fx" HARVEST_LEDGER="$dir/ledger.json" HARVEST_NOW="$NOW" \
    bash "$dir/scripts/check-harvest.sh" 2>&1); then
    got=ok
  else
    got=ng
  fi
  if [ "$got" != "$want" ]; then
    echo "FAIL: $name — 期待 $want / 実際 $got"
    printf '%s\n' "$out" | sed 's/^/      /'
    failures=$((failures + 1))
  elif [ -n "$expect" ] && ! grep -qF -- "$expect" <<<"$out"; then
    # exit code だけでは「狙った指摘」と「別の理由の NG」を区別できない
    echo "FAIL: $name — 出力に「${expect}」が無い"
    printf '%s\n' "$out" | sed 's/^/      /'
    failures=$((failures + 1))
  else
    echo "ok: $name"
  fi
}

D0=2026-10-01T00:00:00Z

# 2 つ目の取り込み元は、どのケースでも読み残しの無い状態にしておく
quiet_b() { repo_fixture b/y "$CUR2" identical "$D0" '[]' ""; }

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" identical "$D0" '[]' ""
check "台帳の位置が既定ブランチの先頭と同じ" ok "OK:"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" ahead "$D0" "[$(commit ccccccc0 2026-11-25T00:00:00Z)]" ""
check "読み残しが grace_days 以内" ok "info: a/x に読み残し 1 件"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" ahead "$D0" "[$(commit ccccccc0 2026-11-20T00:00:00Z), $(commit ddddddd0 2026-11-01T00:00:00Z)]" ""
check "読み残しが grace_days を過ぎた" ng "a/x に読み残しがある: watch に当たるコミット 2 件、最も古いのは 34 日前"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" ahead "$D0" "[$(commit ddddddd0 2026-11-05T00:00:00Z)]" ""
check "境界: ちょうど grace_days 日前は鳴らさない" ok "最も古いのは 30 日前"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" ahead "$D0" "[$(commit ddddddd0 2026-11-04T00:00:00Z)]" ""
check "境界: grace_days + 1 日前は鳴らす" ng "最も古いのは 31 日前"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" ahead "$D0" "[$(commit "$CUR" "$D0")]" ""
check "since に入る台帳のコミット自身は読み残しに数えない" ok "OK:"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" ahead "$D0" '[]' ""
check "watch に当たらない変更だけなら鳴らさない" ok "OK:"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" "" "$D0" '[]' ""
check "台帳の位置が履歴に無い (compare が 404)" ng "a/x の reviewed_against ($CUR) が main の履歴に無い"

new_case; ledger; quiet_b
repo_fixture a/x "$CUR" diverged "$D0" '[]' ""
check "台帳の位置が既定ブランチの祖先でない (diverged)" ng "が main の履歴に無い"

new_case; ledger; quiet_b
check "取り込み元そのものを読めない" ng "a/x を読めない"

new_case; ledger; repo_fixture b/y "$CUR2" identical "$D0" '[]' "shared only-b"
repo_fixture a/x "$CUR" identical "$D0" '[]' "shared only-a"
check "同名スキルが 2 つの取り込み元にあり、判断が無い" ng "同名のスキル shared が複数の取り込み元にある (a/x b/y)"

new_case; ledger '[{"subject": "skill:shared", "verdict": "stay"}]'
repo_fixture b/y "$CUR2" identical "$D0" '[]' "shared only-b"
repo_fixture a/x "$CUR" identical "$D0" '[]' "shared only-a"
check "同名スキルに判断があれば鳴らさない" ok "OK:"

new_case; ledger '[{"subject": "skill:shared", "verdict": "pending"}]'; quiet_b
repo_fixture a/x "$CUR" identical "$D0" '[]' ""
check "pending に追跡先の Issue が無い" ng "skill:shared は pending なのに ref"

new_case; ledger '[{"subject": "skill:shared", "verdict": "maybe"}]'; quiet_b
repo_fixture a/x "$CUR" identical "$D0" '[]' ""
check "verdict が決まった語でない" ng "skill:shared (maybe) の verdict"

new_case; printf '{"sources": {}}\n' > "$dir/ledger.json"
check "台帳の形が想定と違う" ng "台帳の形が想定と違う"

new_case; printf 'not json\n' > "$dir/ledger.json"
check "台帳が JSON でない" ng "を読めない"

# 本番の台帳が形の検査を通ること (取り込み元の中身は見ない。それは週次 CI)
if ! jq -e '(.grace_days | type == "number") and (.sources | length > 0) and (.decisions | type == "array")' \
  "$repo_root/harvest-ledger.json" >/dev/null 2>&1; then
  echo "FAIL: 本番の harvest-ledger.json の形が想定と違う"
  failures=$((failures + 1))
else
  echo "ok: 本番の台帳の形"
fi

if [ "$failures" -gt 0 ]; then
  echo "FAILED: $failures 件"
  exit 1
fi
echo "OK: $seq_no ケース"
