#!/usr/bin/env bash
# repo-standards プラグインの rs-core-sync.py のテスト。
# 一時 git リポジトリに AGENTS.md / CLAUDE.md を置き、状態・終了コード・書いた後の中身を検証する。
#
# ここで守るのは 2 つ:
#   区間の外 (リポ固有の規約) を 1 バイトも変えないこと
#   手で書き換えた写し (edited) と、正本が進んだだけの写し (stale) を取り違えないこと。
#   --verify は CI で使うので、取り違えると正本の更新だけで全リポの PR が赤くなる
#
#   bash scripts/test-rs-core-sync.sh
set -uo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
target="$repo_root/plugins/repo-standards/scripts/rs-core-sync.py"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failures=0
ok()   { echo "  [ok]   $1"; }
fail() { echo "  [FAIL] $1"; failures=$((failures + 1)); }
same() { if cmp -s "$2" "$3"; then ok "$1"; else fail "$1"; diff "$2" "$3" | head -10; fi; }

export REPO_CORE_MD="$tmp/core.md"
printf '## 共通の核\n\n1. 最初の版\n' > "$REPO_CORE_MD"

mk_repo() { local d="$tmp/$1"; mkdir -p "$d"; git -C "$d" init -q -b main; printf '%s\n' "$d"; }
run() { (cd "$1" && shift && python3 "$target" "$@" 2>"$tmp/err"); }
# expect <説明> <期待する状態> <期待する終了コード> <dir> [引数...]
expect() {
  local name=$1 want=$2 code=$3 out got; shift 3
  out=$(run "$@"); got=$?
  if [ "$out" = "$want" ] && [ "$got" = "$code" ]; then ok "$name"; else fail "$name: $out (exit $got)"; fi
}

echo "== 区間が無い AGENTS.md"
d=$(mk_repo plain)
printf '# 名前\n\n前文。\n\n```sh\n## コードの中の見出し\n```\n\n## 固有の節\n\n- 末尾に改行なし' > "$d/AGENTS.md"
printf '@AGENTS.md\n' > "$d/CLAUDE.md"
cp "$d/AGENTS.md" "$tmp/before"
expect "検査は missing で 1" missing 1 "$d"
expect "--verify も missing で 1" missing 1 "$d" --verify
same "検査は書かない" "$tmp/before" "$d/AGENTS.md"
expect "--write は current" current 0 "$d" --write
expect "書いた後の検査は current で 0" current 0 "$d"
sed '/repo-core:begin/,/repo-core:end/d' "$d/AGENTS.md" | cat -s > "$tmp/outside"
same "区間の外の文章が残る" "$tmp/before" "$tmp/outside"
first=$(grep -nE 'repo-core:begin|^## (固有|コード)' "$d/AGENTS.md" | cut -d: -f2- | cut -c1-20 | tr '\n' '/')
case "$first" in "## コード"*"<!-- repo-core:begin"*"## 固有"*) ok "コードブロックの ## を飛ばし、最初の見出しの前に入る" ;; *) fail "置き場所: $first" ;; esac
cp "$d/AGENTS.md" "$tmp/once"
run "$d" --write >/dev/null
same "2 回目の --write は何も変えない" "$tmp/once" "$d/AGENTS.md"

echo "== 手で書き換えた写し"
sed 's/最初の版/最初の版!/' "$tmp/once" > "$d/AGENTS.md"
expect "検査は edited で 1" edited 1 "$d"
expect "--verify も edited で 1" edited 1 "$d" --verify
run "$d" --write >/dev/null
same "--write で元に戻る" "$tmp/once" "$d/AGENTS.md"
printf '\n- 外に足した規約\n' >> "$d/AGENTS.md"
expect "区間の外を変えても current" current 0 "$d"

echo "== 正本が進んだ"
cp "$d/AGENTS.md" "$tmp/old"
printf '## 共通の核\n\n1. 次の版\n2. 足した項目\n' > "$REPO_CORE_MD"
expect "検査は stale で 1" stale 1 "$d"
expect "--verify は stale でも 0 (正本の更新で他リポの PR を落とさない)" stale 0 "$d" --verify
run "$d" --write >/dev/null
if grep -q '次の版' "$d/AGENTS.md" && ! grep -q '最初の版' "$d/AGENTS.md"; then ok "--write で追いつく"; else fail "--write で追いつく"; fi
sed '/repo-core:begin/,/repo-core:end/d' "$tmp/old" > "$tmp/o1"; sed '/repo-core:begin/,/repo-core:end/d' "$d/AGENTS.md" > "$tmp/o2"
same "差し替えで区間の外が 1 バイトも変わらない" "$tmp/o1" "$tmp/o2"

echo "== CRLF"
d=$(mk_repo crlf); printf '@AGENTS.md\n' > "$d/CLAUDE.md"; printf '# x\n\n## y\n' > "$d/AGENTS.md"
run "$d" --write >/dev/null; sed 's/$/\r/' "$d/AGENTS.md" > "$tmp/c" && cp "$tmp/c" "$d/AGENTS.md"
expect "改行コードだけの違いは edited にしない" current 0 "$d"

echo "== 印が壊れている"
d=$(mk_repo broken); printf '@AGENTS.md\n' > "$d/CLAUDE.md"
printf '# x\n\n<!-- repo-core:begin sha256=000000000000 -->\n本文\n\n## 固有\n' > "$d/AGENTS.md"; cp "$d/AGENTS.md" "$tmp/b"
expect "検査は broken で 1" broken 1 "$d"
expect "--write も broken で 1" broken 1 "$d" --write
same "--write は触らない" "$tmp/b" "$d/AGENTS.md"

echo "== 規約ファイルの形"
d=$(mk_repo claude-only); printf '# CLAUDE.md\n\n## 検証\n\nmake test\n' > "$d/CLAUDE.md"
expect "CLAUDE.md だけのリポは missing" missing 1 "$d"
run "$d" --write >/dev/null
if [ "$(cat "$d/CLAUDE.md")" = "@AGENTS.md" ] && grep -q 'make test' "$d/AGENTS.md" && [ "$(head -1 "$d/AGENTS.md")" = "# AGENTS.md" ]; then ok "中身が AGENTS.md へ移る"; else fail "中身が AGENTS.md へ移る"; fi

d=$(mk_repo linked); printf '# 規約\n\n## 検証\n\nmake test\n' > "$d/CLAUDE.md"; ln -s CLAUDE.md "$d/AGENTS.md"
run "$d" --write >/dev/null
if [ ! -L "$d/AGENTS.md" ] && grep -q 'make test' "$d/AGENTS.md" && [ "$(cat "$d/CLAUDE.md")" = "@AGENTS.md" ]; then ok "symlink の向きが入れ替わる"; else fail "symlink の向きが入れ替わる"; fi
expect "入れ替えた後は current" current 0 "$d"

d=$(mk_repo relinked); printf '# 規約\n\n## 検証\n' > "$d/AGENTS.md"; ln -s AGENTS.md "$d/CLAUDE.md"
run "$d" --write >/dev/null
if [ -L "$d/CLAUDE.md" ] && [ ! -s "$tmp/err" ]; then ok "CLAUDE.md → AGENTS.md の symlink はそのまま"; else fail "CLAUDE.md → AGENTS.md の symlink"; fi

d=$(mk_repo none)
run "$d" --write >/dev/null
if [ "$(head -1 "$d/AGENTS.md")" = "# none" ] && [ "$(cat "$d/CLAUDE.md")" = "@AGENTS.md" ]; then ok "何も無いリポに 2 つとも作る"; else fail "何も無いリポ"; fi
expect "作った後は current" current 0 "$d"

d=$(mk_repo apart); printf '# a\n' > "$d/AGENTS.md"; printf '# c\n\n独自\n' > "$d/CLAUDE.md"
run "$d" --write >/dev/null
if grep -q '取り込んでいない' "$tmp/err" && grep -q '独自' "$d/CLAUDE.md"; then ok "取り込みの無い CLAUDE.md は書き換えず名指しする"; else fail "取り込みの無い CLAUDE.md"; fi

echo "== 規約の正本をほかのリポに置くリポ"
d=$(mk_repo child); printf '@AGENTS.md\n' > "$d/CLAUDE.md"
printf '# AGENTS.md\n\n正典は [親](https://github.com/o/parent/blob/main/AGENTS.md)。\n\n## 違うこと\n' > "$d/AGENTS.md"; cp "$d/AGENTS.md" "$tmp/r"
expect "検査は reference で 0" reference 0 "$d"
expect "--write も reference で 0" reference 0 "$d" --write
same "--write は写しを足さない" "$tmp/r" "$d/AGENTS.md"
{ printf '# a\n'; for _ in $(seq 30); do echo; done; echo '参考: https://github.com/o/parent/blob/main/AGENTS.md'; } > "$d/AGENTS.md"
expect "本文の途中のただのリンクは宣言と読まない" missing 1 "$d"

echo "== 使い方"
run "$d" --bogus >/dev/null; [ $? -eq 2 ] && ok "不明な引数は 2" || fail "不明な引数"
(cd "$tmp" && python3 "$target" >/dev/null 2>&1); [ $? -eq 2 ] && ok "git の外は 2" || fail "git の外"

echo "== 同梱の正本"
unset REPO_CORE_MD
d=$(mk_repo real)
expect "同梱の core.md で書ける" current 0 "$d" --write
[ "$(wc -c < "$d/AGENTS.md")" -lt 6000 ] && ok "核は 6,000 バイト未満 (Codex の 32 KiB を食わない)" || fail "核が大きすぎる: $(wc -c < "$d/AGENTS.md")"

echo
[ "$failures" -eq 0 ] && echo "OK: rs-core-sync" || { echo "NG: $failures 件" >&2; exit 1; }
