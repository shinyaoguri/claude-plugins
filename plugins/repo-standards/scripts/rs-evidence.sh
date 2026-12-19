#!/usr/bin/env bash
# LLM 判定 (check.type == "llm") の材料をスクリプト側で先に集めて 1 本のテキストにまとめる。
#
#   bash rs-evidence.sh [id...]     # 省略時は正本の llm 項目すべて
#   bash rs-evidence.sh --intent    # このリポが明示している設計意図の材料 (項目共通)
#
# --intent は項目ごとでなくリポ全体で 1 回集める材料。標準の指摘を当てたときに
# リポ自身の設計意図と衝突しないかを判定するために使う (repo-audit の衝突判定)。
# 全項目で同じものを配れるので、1 回実行して使い回す。
#
# なぜスクリプトで集めるのか: LLM 判定のコストの大半は「材料を探す探索」であって
# 「材料を読む」ことではない。ls・git log・gh・jq で決定論的に取れるものを先に畳んで
# 渡せば、判定側はツールをほとんど呼ばずに済み、安いモデル 1 本で完結する。
#
# 秘密情報は値を出さない。.mcp.json / settings.json はキー名と「環境変数参照かリテラルか」
# だけを報告する (直書きの検出には値そのものは要らない。値を渡せば判定のためだけに
# 秘密をサブエージェントのコンテキストへ持ち出すことになる)。
#
# 出力はプレーンテキスト。1 項目 = 「### <id>」+ 判定観点 + 材料。
# 材料の集め方は id ごとの evidence_<id> 関数で、正本に無い / 未実装の id は
# 判定観点だけ出して材料収集を判定側に委ねる (rs-audit-repo.sh の builtin と同じ契約)。
set -uo pipefail
. "$(dirname "$0")/rs-lib.sh"

command -v jq >/dev/null 2>&1 || { echo "rs-evidence: jq が必要 (brew install jq)" >&2; exit 2; }

manifest=$(resolve_standards) || { echo "rs-evidence: 正本 repo-standards.json が見つからない" >&2; exit 2; }
root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "rs-evidence: git リポジトリではない" >&2; exit 2; }
cd "$root"

# 1 ファイルから取り込む上限。CLAUDE.md のように全文が判定精度に直結するものだけ
# 全文を渡し、それでも肥大したリポで青天井にならないよう頭を止める
MAX_LINES=200

# ---- 材料の収集 (id ごと) ----

adr_dir() {
  local p
  for p in docs/decisions docs/adr docs/architecture-decisions; do
    [ -d "$p" ] && { printf '%s\n' "$p"; return 0; }
  done
  return 1
}

evidence_adr_covers_decisions() {
  local dir f
  if ! dir=$(adr_dir); then
    echo "ADR ディレクトリが無い (adr-exists 側の指摘に委ねる → この項目は skip)"
    return
  fi
  echo "ADR 一覧 ($dir):"
  # 見出し・状態・4 節の有無まで畳む。全文を渡さずに (2)(3) の観点を判定できる粒度。
  # 文字数での切り詰めはしない (cut -c / awk substr はバイト単位で動く実装があり、
  # 日本語を途中で割ると壊れた UTF-8 が判定側へ流れる)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '  %s | %s | %s | 節: %s\n' \
      "$(basename "$f")" \
      "$(grep -m1 '^# ' "$f" | sed 's/^# //')" \
      "$(grep -m1 '状態' "$f" | sed 's/^[-* ]*//; s/\*\*//g')" \
      "$(grep -oE '\*\*(状態|文脈|決定|影響)\*\*' "$f" | tr -d '*' | sort -u | paste -sd/ -)"
  done < <(find "$dir" -maxdepth 1 -type f -name '*.md' ! -name 'README.md' | sort)
  echo
  echo "直近 30 コミット:"
  git log --oneline -30 2>/dev/null | sed 's/^/  /'
}

evidence_work_log_externalized() {
  local n
  n=$(git log --since='30 days ago' --oneline 2>/dev/null | wc -l | tr -d ' ')
  echo "直近 30 日のコミット数: $n"
  [ "$n" -eq 0 ] && { echo "→ 動いていないリポなので skip"; return; }
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    echo "open Issue:"
    gh issue list --state open --limit 20 --json number,title,comments \
      --jq '.[] | "  #\(.number) \(.title) (コメント \(.comments | length))"' 2>/dev/null \
      || echo "  (取得できず)"
    echo "open PR:"
    gh pr list --state open --limit 10 --json number,title --jq '.[] | "  #\(.number) \(.title)"' 2>/dev/null \
      || echo "  (取得できず)"
  else
    echo "(gh が無い / 未認証のため Issue・PR を確認できない)"
  fi
  echo "計画文書の候補:"
  # 候補が 1 つも無いのは正常なので終了ステータスは見ない (このスクリプトは set -e ではない)
  ls -1 ROADMAP.md docs/roadmap.md docs/plan.md 2>/dev/null | sed 's/^/  /'
  find docs -maxdepth 2 -type d 2>/dev/null | sed 's/^/  dir: /' | head -10
}

# 画面を持たないリポで証跡を要求すると「関係ない指摘」として無視する習慣がつくので、
# 判定側がまず「画面・描画を持つか」を見分けられる材料から並べる
evidence_pr_visual_evidence() {
  local hits
  echo "画面・描画を持つかの手がかり:"
  if [ -f README.md ]; then
    echo "--- README.md (先頭 15 行) ---"
    head -15 README.md | sed 's/^/  /'
  else
    echo "  README.md が無い"
  fi
  echo "  追跡下の画像ファイル: $(git ls-files | grep -icE '\.(png|jpe?g|gif|webp|svg)$') 件"
  echo
  echo "証跡を機械で回す仕組みの候補 (workflow の該当行):"
  if [ -d .github/workflows ]; then
    hits=$(grep -rniE 'gyazo|screenshot|visual-evidence|no-visual-change|shots' .github/workflows)
    if [ -n "$hits" ]; then printf '%s\n' "$hits" | head -20 | sed 's/^/  /'; else echo "  該当なし"; fi
  else
    echo "  .github/workflows が無い"
  fi
  echo
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    echo "直近のマージ済み PR (本文に画像があるか):"
    # 画像そのものは取りに行かない。判定に要るのは「証跡が置かれたか」だけで、
    # 画像を読むのはトークンが高いうえ判定を良くしない
    gh pr list --state merged --limit 10 --json number,title,body --jq \
      '.[] | "  #\(.number) \(.title) — 画像: " + (if ((.body // "") | test("!\\[|i\\.gyazo\\.com|user-attachments/assets|user-images\\.githubusercontent\\.com")) then "あり" else "なし" end)' \
      2>/dev/null || echo "  (取得できず)"
  else
    echo "(gh が無い / 未認証のためマージ済み PR を確認できない)"
  fi
}

# リポジトリ内が正しい置き場になる設計判断もあるので、材料は「内か外か」だけを出し、
# 良し悪しは判定側 (と、リポが書いている理由) に委ねる
evidence_docs_images_external() {
  local internal external
  internal=$(git grep -I -h -oE '!\[[^]]*\]\([^)]+\)' -- '*.md' | grep -vE '\((https?|data):')
  external=$(git grep -I -h -oE '!\[[^]]*\]\(https?://[^)]+\)' -- '*.md')
  if [ -z "$internal" ] && [ -z "$external" ]; then
    echo "Markdown 本文に画像記法が無い (対象外)"
    return
  fi
  echo "本文がリポジトリ内を指す画像記法 (先頭 20):"
  if [ -n "$internal" ]; then printf '%s\n' "$internal" | head -20 | sed 's/^/  /'; else echo "  該当なし"; fi
  echo "本文が外部 URL を指す画像記法: $(printf '%s' "$external" | grep -c . | tr -d ' ') 件"
  echo
  echo "追跡下の画像ファイル (先頭 20):"
  git ls-files | grep -iE '\.(png|jpe?g|gif|webp|svg)$' | head -20 | sed 's/^/  /'
}

# 共通の核の区間を 1 行に畳む。写しなので、質の判定の材料にも行数にも入れない (ADR 0259)
without_core() {
  awk '/^<!-- repo-core:begin/ {print "(共通の核の写し。正本は repo-standards プラグイン。判定の対象外)"; skip=1}
       !skip {print}
       /^<!-- repo-core:end -->/ {skip=0}' "$1"
}

# CLAUDE.md の行頭の @<パス> (Claude Code の取り込み) が指す先を、1 段だけ出す。
# 本文を AGENTS.md に置き、CLAUDE.md は `@AGENTS.md` の 1 行だけというリポがあり、CLAUDE.md
# だけを渡すと判定側は空の規約を見ることになる。リポの外 (絶対パス・..・~) は読まない —
# 材料はサブエージェントへ渡るので、リポに無いものを持ち出さない
print_claude_md_imports() {
  local p
  while IFS= read -r p; do
    case "$p" in /* | "~"* | *..*) continue ;; esac
    [ -f "$p" ] && [ ! -L "$p" ] || continue
    echo "--- 取り込み先: $p ($(without_core "$p" | wc -l | tr -d ' ') 行、全文は先頭 $MAX_LINES 行) ---"
    without_core "$p" | head -"$MAX_LINES"
  done < <(sed -nE 's/^@([^[:space:]]+)[[:space:]]*$/\1/p' CLAUDE.md)
}

evidence_claude_md_quality() {
  if [ ! -f CLAUDE.md ] && [ -f AGENTS.md ]; then
    echo "CLAUDE.md は無く、AGENTS.md が規約を持つ: $(without_core AGENTS.md | wc -l | tr -d ' ') 行 (先頭 $MAX_LINES 行)"
    without_core AGENTS.md | head -"$MAX_LINES"
    return
  fi
  [ -f CLAUDE.md ] || { echo "CLAUDE.md が無い (claude-md-exists 側の指摘に委ねる)"; return; }
  echo "CLAUDE.md: $(wc -l < CLAUDE.md | tr -d ' ') 行 / $(wc -c < CLAUDE.md | tr -d ' ') バイト"
  echo "--- 本文 (先頭 $MAX_LINES 行) ---"
  head -"$MAX_LINES" CLAUDE.md
  print_claude_md_imports
}

evidence_claude_skills_placement() {
  local f
  [ -d .claude/skills ] || { echo ".claude/skills/ が無い (対象外)"; return; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    echo "--- $f ($(wc -l < "$f" | tr -d ' ') 行) ---"
    # frontmatter (description が起動判定の正本) と見出しだけ。本文は判定に不要。
    # BSD sed は 1,/re/{n,$p} 形式のネストしたアドレスを解釈しないので awk で書く
    awk 'NR==1 && $0=="---" {inside=1; next} inside && $0=="---" {exit} inside' "$f"
    grep -E '^#{1,3} ' "$f" | head -20
  done < <(find .claude/skills -maxdepth 2 -name 'SKILL.md' | sort)
}

evidence_claude_permissions_curated() {
  if [ -f .claude/settings.json ]; then
    echo ".claude/settings.json の permissions:"
    jq -r '.permissions // {} | to_entries[] | "  \(.key): \(.value | join(", "))"' \
      .claude/settings.json 2>/dev/null || echo "  (JSON として読めない)"
  else
    echo ".claude/settings.json が無い (permissions 未整備)"
  fi
  echo "このリポで実際に使うコマンドの手がかり:"
  jq -r '.scripts // {} | to_entries[] | "  npm run \(.key)"' package.json 2>/dev/null | head -10
  grep -hoE '^[a-z][a-z0-9_-]*:' Makefile 2>/dev/null | sed 's/:$//;s/^/  make /' | head -10
  find .github/workflows -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) 2>/dev/null \
    | xargs grep -hoE 'run: .*' 2>/dev/null | sed 's/^/  CI /' | sort -u | head -15
}

evidence_claude_mcp_config_sane() {
  [ -f .mcp.json ] || { echo ".mcp.json が無い (対象外)"; return; }
  echo "サーバ一覧 (値は出さず、参照形式だけ報告する):"
  # env の各値が ${VAR} 形式か、リテラル直書きかだけを判定して渡す。
  # 直書きの検出に値そのものは不要で、渡せば秘密の持ち出しになる
  jq -r '
    .mcpServers // {} | to_entries[]
    | "  \(.key): command=\(.value.command // .value.url // "?")"
      + ((.value.env // {}) | to_entries
         | map("\n    env \(.key) = " + (if (.value|tostring) | test("^\\$\\{?[A-Za-z_]") then "環境変数参照" else "リテラル直書き" end))
         | join(""))
  ' .mcp.json 2>/dev/null || echo "  (JSON として読めない)"
}

# ---- --intent: リポが明示している設計意図の材料 (項目共通) ----

# 「意図」として扱うのはリポにコミットされた明示的な記述だけ。コードの雰囲気や
# 慣習から推測した意図は、後から誰も検証できないので材料に載せない
emit_intent() {
  local f p
  echo "### リポの設計意図 (この材料に書かれていることだけを意図として扱う)"
  echo
  echo "リポ種別の marker:"
  for p in Package.swift package.json pyproject.toml go.mod Cargo.toml Gemfile \
           .claude-plugin/marketplace.json; do
    [ -e "$p" ] && echo "  $p"
  done
  echo
  for f in CLAUDE.md CONTRIBUTING.md; do
    if [ -f "$f" ]; then
      echo "--- $f ($(wc -l < "$f" | tr -d ' ') 行、全文は先頭 $MAX_LINES 行) ---"
      head -"$MAX_LINES" "$f"
      [ "$f" = CLAUDE.md ] && print_claude_md_imports
    else
      echo "--- $f は無い ---"
    fi
    echo
  done
  if [ -f README.md ]; then
    echo "--- README.md の見出し ($(wc -l < README.md | tr -d ' ') 行) ---"
    grep -E '^#{1,3} ' README.md | head -30
  else
    echo "--- README.md は無い ---"
  fi
  echo
  if p=$(adr_dir); then
    echo "--- ADR で確定している設計判断 ($p) ---"
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      printf '  %s | %s\n' "$(basename "$f")" "$(grep -m1 '^# ' "$f" | sed 's/^# //')"
    done < <(find "$p" -maxdepth 1 -type f -name '*.md' ! -name 'README.md' | sort)
  else
    echo "--- ADR は無い ---"
  fi
  echo
  echo "--- リポ内で as-code 管理されている設定 ---"
  for p in .github/repo-settings.json .github/workflows .claude/settings.json .mcp.json; do
    [ -e "$p" ] && echo "  $p"
  done
}

# ---- 出力 ----

if [ "${1:-}" = "--intent" ]; then
  emit_intent
  exit 0
fi

ids=("$@")
if [ ${#ids[@]} -eq 0 ]; then
  while IFS= read -r id; do ids+=("$id"); done \
    < <(jq -r '.items[] | select((.check.type // "") == "llm") | .id' "$manifest")
fi

for id in "${ids[@]}"; do
  prompt=$(jq -r --arg id "$id" '.items[] | select(.id == $id) | .check.prompt // ""' "$manifest")
  printf '### %s\n' "$id"
  if [ -n "$prompt" ]; then
    printf '判定観点: %s\n\n' "$prompt"
  else
    printf '判定観点: (正本に %s が無い — 判定不能として skip する)\n\n' "$id"
    continue
  fi
  fn="evidence_$(printf '%s' "$id" | tr '-' '_')"
  if declare -F "$fn" >/dev/null; then
    "$fn"
  else
    echo "(この項目の材料収集は rs-evidence.sh に未実装。判定側が自分で読むこと)"
  fi
  printf '\n'
done

exit 0
