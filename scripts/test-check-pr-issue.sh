#!/usr/bin/env bash
# check-pr-issue.sh のテスト。gh をスタブに差し替え、終了コードと読み直しの回数を見る。
#
# ここで守るのは、GitHub が作った紐づけだけを数えること (本文の文字列で通さない) と、
# 紐づけの遅れで正しい PR を落とさないこと。
set -uo pipefail
repo_root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PR_ISSUE_WAIT=0 PR_ISSUE_TRIES=3 STUB="$tmp"

failures=0
ok()   { echo "  [ok]   $1"; }
fail() { echo "  [FAIL] $1"; failures=$((failures + 1)); }

mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB_EOF'
#!/usr/bin/env bash
# n 回目の呼び出しに n.json を返す。無ければ最後のものを返し続ける
n=$(($(cat "$STUB/count" 2>/dev/null || echo 0) + 1)); echo "$n" > "$STUB/count"
while [ ! -f "$STUB/$n.json" ]; do n=$((n - 1)); [ "$n" -gt 0 ] || exit 1; done
cat "$STUB/$n.json"
STUB_EOF
chmod +x "$tmp/bin/gh"

link='{"number":7,"repository":{"name":"App","owner":{"login":"me"}}}'
pr() { printf '{"closingIssuesReferences":[%s],"labels":[%s],"author":{"login":"%s"},"body":"%s"}' "$1" "$2" "$3" "$4"; }
# expect <説明> <終了コード> <gh の呼び出し回数> <応答...>
expect() {
  local name=$1 code=$2 calls=$3 n=0 got; shift 3
  rm -f "$tmp"/*.json "$tmp/count"
  for r in "$@"; do n=$((n + 1)); printf '%s' "$r" > "$tmp/$n.json"; done
  PATH="$tmp/bin:$PATH" "$repo_root/scripts/check-pr-issue.sh" 12 me/app >"$tmp/out" 2>&1; got=$?
  if [ "$got" = "$code" ] && [ "$(cat "$tmp/count")" = "$calls" ]; then ok "$name"; else fail "$name: exit $got, gh $(cat "$tmp/count") 回: $(head -1 "$tmp/out")"; fi
}

expect "紐づけがあれば通る (リポ名の大文字小文字は見ない)" 0 1 "$(pr "$link" '' me 'Closes #7')"
expect "何も書いていない PR は、待たずに落ちる" 1 1 "$(pr '' '' me '説明だけ')"
expect "本文が空でも落ちる" 1 1 '{"closingIssuesReferences":[],"labels":[],"author":{"login":"me"},"body":null}'
expect "文字列だけで紐づけが無ければ、読み直してから落ちる" 1 3 "$(pr '' '' me '`Closes #7` のように書く')"
expect "紐づけが遅れて付いたら通る" 0 2 "$(pr '' '' me 'Closes #7')" "$(pr "$link" '' me 'Closes #7')"
expect "ほかのリポの Issue は数えない" 1 3 "$(pr '{"number":7,"repository":{"name":"other","owner":{"login":"me"}}}' '' me 'Closes me/other#7')"
expect "no-issue ラベルは通る" 0 1 "$(pr '' '{"name":"no-issue"}' me '')"
expect "似た名前のラベルは通さない" 1 1 "$(pr '' '{"name":"no-issue-yet"}' me '')"
expect "dependabot は通る" 0 1 "$(pr '' '' app/dependabot 'Bump x')"
expect "紐づけが 2 つでも通る" 0 1 "$(pr "$link,$link" '' me '')"

echo
[ "$failures" -eq 0 ] && echo "OK: check-pr-issue" || { echo "NG: $failures 件" >&2; exit 1; }
