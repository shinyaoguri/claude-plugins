#!/usr/bin/env bash
# GitHub リポジトリ設定 (layer: github) の機械判定。gh api で cwd のリポの設定を取得し、
# 正本 repo-standards.json と突き合わせて JSON Lines で報告する。
# gh 不在・未認証・GitHub 外リポでは全項目 skip (層②③の監査は rs-audit-repo.sh が継続する)。
# 出力契約・正本の解決チェーンは rs-lib.sh 冒頭を参照。
set -uo pipefail
. "$(dirname "$0")/rs-lib.sh"
# 同梱スクリプトの置き場。下でリポのルートへ cd するので、相対の $0 を先に絶対パスにしておく
rs_dir=$(cd "$(dirname "$0")" && pwd)

parse_cadence_arg "$@"

manifest=$(resolve_standards) || { emit_manifest_missing; exit 0; }

# 前提が満たせないとき: layer=github の全項目を同じ理由で skip して正常終了。
# レポートのヘッダ材料になる _meta 行はこの経路でも欠かさない
skip_all() {
  local reason=$1
  jq -cn --arg reason "$reason" '{id:"_meta",layer:"github",skipped:true,reason:$reason}'
  while IFS=$'\t' read -r id level; do
    emit "$id" github "$level" skip "$reason"
  done < <(jq -r '.items[] | select(.layer == "github") | [.id, .level] | @tsv' "$manifest")
  exit 0
}

root=$(git rev-parse --show-toplevel 2>/dev/null) || skip_all "git リポジトリではない"
cd "$root"
command -v gh >/dev/null 2>&1 || skip_all "gh が無い (brew install gh)"
gh auth status >/dev/null 2>&1 || skip_all "gh 未認証 (gh auth login)"
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) \
  || skip_all "GitHub 上のリポジトリを特定できない (origin が github.com か・push 済みか確認)"
repo_json=$(gh api "repos/$repo" 2>/dev/null) || skip_all "repos/$repo を取得できない (トークン権限を確認)"

visibility=$(jq -r 'if .private then "private" else "public" end' <<<"$repo_json")
default_branch=$(jq -r .default_branch <<<"$repo_json")

jq -cn --arg repo "$repo" --arg vis "$visibility" --arg db "$default_branch" --arg manifest "$manifest" \
  '{id:"_meta",layer:"github",repo:$repo,visibility:$vis,default_branch:$db,manifest:$manifest}'

if [ "$(jq -r .archived <<<"$repo_json")" = "true" ]; then
  emit gh-archived github required skip "アーカイブ済みリポジトリのため GitHub 設定の監査を打ち切る"
  exit 0
fi

# ---- ruleset / classic protection の情報は複数の builtin で使うため一度だけ収集 ----
# enforcement=active な ruleset の本体を 1 行 1 JSON で保持し、branch / tag 両方の判定で使い回す
active_rulesets=""
if rids=$(gh api "repos/$repo/rulesets" --jq '.[] | select(.enforcement == "active") | .id' 2>/dev/null); then
  for rid in $rids; do
    rs=$(gh api "repos/$repo/rulesets/$rid" 2>/dev/null) || continue
    active_rulesets="$active_rulesets$(jq -c . <<<"$rs")"$'\n'
  done
fi

# ref_name の 1 パターンが既定ブランチに当たるか。GitHub の書き方は 3 通りある:
# ~DEFAULT_BRANCH / ~ALL (全ブランチ。署名必須を全ブランチへ掛ける形で使われる) / fnmatch の
# パターン (refs/heads/main・refs/heads/ma* など)。パターンは bash の [[ == ]] で照合する —
# fnmatch と違い * が / もまたぐので広めに当たるが、照合する相手は既定ブランチ 1 本だけなので、
# 既定ブランチ名に / を含み、かつ / をまたがない意図のパターンが書かれたときにしか差が出ない
ref_pattern_hits_default() {
  case "$1" in
    "~ALL" | "~DEFAULT_BRANCH") return 0 ;;
  esac
  # shellcheck disable=SC2053 # 右辺は glob として照合する
  [[ "refs/heads/$default_branch" == $1 ]]
}

# ruleset が既定ブランチを対象にしているか (include のどれかに当たり、exclude のどれにも当たらない)
ruleset_targets_default() {
  local rs=$1 p hit=1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    ref_pattern_hits_default "$p" && { hit=0; break; }
  done < <(jq -r '.conditions.ref_name.include // [] | .[]' <<<"$rs")
  [ "$hit" -eq 0 ] || return 1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    ref_pattern_hits_default "$p" && return 1
  done < <(jq -r '.conditions.ref_name.exclude // [] | .[]' <<<"$rs")
  return 0
}

# default branch を対象にした ruleset の rules[].type を集める
ruleset_rule_types=""
while IFS= read -r rs; do
  [ -n "$rs" ] || continue
  if ruleset_targets_default "$rs"; then
    ruleset_rule_types="$ruleset_rule_types $(jq -r '[.rules[].type] | join(" ")' <<<"$rs")"
  fi
done <<<"$active_rulesets"
classic_json=$(gh api "repos/$repo/branches/$default_branch/protection" 2>/dev/null) || classic_json=""

has_rule() { case " $ruleset_rule_types " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

# ---- builtin 検査 (正本の check.name から呼ばれる) ----

builtin_main_branch_protected() { # ruleset か classic protection のどちらか成立で ok
  if has_rule deletion && has_rule non_fast_forward; then echo ok; return; fi
  if [ -n "$classic_json" ] && jq -e \
    '((.allow_deletions.enabled // false) | not) and ((.allow_force_pushes.enabled // false) | not)' \
    >/dev/null <<<"$classic_json"; then echo ok; return; fi
  echo fail
}

builtin_main_pr_required() {
  if has_rule pull_request; then echo ok; return; fi
  if [ -n "$classic_json" ] && jq -e '.required_pull_request_reviews' >/dev/null 2>&1 <<<"$classic_json"; then
    echo ok; return
  fi
  echo fail
}

builtin_required_checks_configured() {
  # .yml / .yaml 両対応 (片方だけの glob では取りこぼす。rs-audit-repo.sh の workflow_files と同じ理由)
  # CI が無いのは「恒久的に対象外」ではなく前提未達 (ci-workflow-exists 待ち)。skip に落とすと
  # CI を後から足したときに required 項目を拾い直す契機が無くなる (issue #97 / ADR 0019)
  { compgen -G ".github/workflows/*.yml" || compgen -G ".github/workflows/*.yaml"; } >/dev/null \
    || { echo "blocked:CI workflow がまだ無い (ci-workflow-exists 待ち)"; return; }
  if has_rule required_status_checks; then echo ok; return; fi
  if [ -n "$classic_json" ] && jq -e '.required_status_checks' >/dev/null 2>&1 <<<"$classic_json"; then
    echo ok; return
  fi
  echo fail
}

builtin_vulnerability_alerts_enabled() { # 204=有効 / 404=無効
  local err
  if err=$(gh api "repos/$repo/vulnerability-alerts" 2>&1 >/dev/null); then echo ok; return; fi
  case "$err" in *403*) echo "skip:トークン権限不足 (HTTP 403)" ;; *) echo fail ;; esac
}

builtin_automated_security_fixes_enabled() {
  local enabled
  enabled=$(gh api "repos/$repo/automated-security-fixes" --jq .enabled 2>/dev/null) \
    || { echo "skip:取得できない (トークン権限を確認)"; return; }
  [ "$enabled" = "true" ] && echo ok || echo fail
}

builtin_actions_default_permissions_read() {
  local perm
  perm=$(gh api "repos/$repo/actions/permissions/workflow" --jq .default_workflow_permissions 2>/dev/null) \
    || { echo "skip:取得できない (トークン権限を確認)"; return; }
  [ "$perm" = "read" ] && echo ok || echo fail
}

# 署名必須・直線履歴も ruleset と classic protection のどちらで設定していても成立とみなす
# (ruleset だけを見ると classic 運用のリポで恒常的に誤検知する)
builtin_main_signatures_required() {
  if has_rule required_signatures; then echo ok; return; fi
  if [ -n "$classic_json" ] \
    && jq -e '.required_signatures.enabled // false' >/dev/null <<<"$classic_json"; then
    echo ok; return
  fi
  echo fail
}

builtin_main_linear_history() {
  if has_rule required_linear_history; then echo ok; return; fi
  if [ -n "$classic_json" ] \
    && jq -e '.required_linear_history.enabled // false' >/dev/null <<<"$classic_json"; then
    echo ok; return
  fi
  echo fail
}

# タグを打つリポだけの関心事。リリース済みタグの改変・削除を止める。
# ruleset は冒頭で収集済みの active_rulesets を使い回す (再取得しない)
builtin_tag_protection() {
  local n rs
  n=$(gh api "repos/$repo/tags" --jq 'length' 2>/dev/null) || { echo "skip:取得できない"; return; }
  [ "$n" -gt 0 ] 2>/dev/null || { echo "skip:タグが無い (リリースしないリポは対象外)"; return; }
  while IFS= read -r rs; do
    [ -n "$rs" ] || continue
    [ "$(jq -r .target <<<"$rs")" = "tag" ] || continue
    if jq -e '[.rules[].type] | index("deletion") and index("non_fast_forward")' >/dev/null <<<"$rs"; then
      echo ok; return
    fi
  done <<<"$active_rulesets"
  echo fail
}

# 30 日以上動いていないリモートブランチ。ローカルの追跡 ref でなく GitHub に直接聞く
# — fetch の鮮度でマシンごとに結論が変わるのを避けるため (ADR 0026)。GraphQL 1 回で
# 全ブランチの最終コミット日時が取れる (REST だとブランチごとに 1 回要る)
builtin_no_stale_branches() {
  local owner name json cutoff stale
  owner=${repo%%/*}; name=${repo##*/}
  json=$(gh api graphql -f owner="$owner" -f name="$name" -f query='
    query($owner:String!, $name:String!) {
      repository(owner:$owner, name:$name) {
        defaultBranchRef { name }
        refs(refPrefix:"refs/heads/", first:100,
             orderBy:{field:TAG_COMMIT_DATE, direction:DESC}) {
          nodes { name target { ... on Commit { committedDate } } }
        }
      }
    }' 2>/dev/null) || { echo "skip:ブランチ一覧を取得できない (トークン権限を確認)"; return; }

  cutoff=$(( $(date +%s) - 30 * 86400 ))
  stale=$(jq -r --argjson cutoff "$cutoff" '
    .data.repository as $r
    | $r.defaultBranchRef.name as $def
    | $r.refs.nodes[]
    | select(.name != $def and .target.committedDate != null)
    | select((.target.committedDate | fromdateiso8601) < $cutoff)
    | .name' <<<"$json" | tr "\n" " ")

  [ -z "${stale// /}" ] && { echo ok; return; }
  echo "fail:30 日以上更新の無いリモートブランチ: ${stale% }"
}

# ---- 作業キュー (着手できる / 作業中 / 議論が要る を印 2 つで表す。claude-plugins#242) ----
# 印の名前は rs-work-queue-marks.sh が決める (リポの宣言 .github/work-queue.json で変えられる)。
# 色・説明は見ない — 判定に効かず、揃えても得るものが無い (#242 の結論)

# 2 つの印がラベルとして実在するか。Issues が無効なら前提の標準項目が未達 (ADR 0019)
builtin_work_queue_marks_exist() {
  local marks name missing="" names=""
  [ "$(jq -r '.has_issues' <<<"$repo_json")" = "false" ] && { echo "blocked:gh-issues-enabled (Issues が無効)"; return; }
  marks=$(bash "$rs_dir/rs-work-queue-marks.sh" 2>/dev/null) || { echo "skip:印の名前を解決できない"; return; }
  for key in triaged in_progress; do
    name=$(jq -r ".$key.name" <<<"$marks")
    names="$names「$name」"
    # --search で絞ってから完全一致 (ラベルの多いリポで --limit の外を見落とさない)
    found=$(gh label list --search "$name" --limit 100 --json name \
      --jq ".[] | select(.name == \"$name\") | .name" 2>/dev/null) || { echo "skip:ラベル一覧を取得できない (トークン権限を確認)"; return; }
    [ -n "$found" ] || missing="$missing「$name」"
  done
  [ -z "$missing" ] && { echo "ok:$names"; return; }
  echo "fail:無い印: $missing"
}

# 着手印だけ残った Issue (open PR も番号を含む worktree・枝も無く、窓より前から動きが無い)。
# 分類は rs-work-queue.sh に任せ、ここは dropped を数えるだけ。読めなかったものがあれば判定しない
builtin_work_queue_no_dropped() {
  local out meta dropped
  out=$(bash "$rs_dir/rs-work-queue.sh" 2>/dev/null) || { echo "skip:作業キューを分類できない"; return; }
  meta=$(jq -c 'select(.kind == "_meta")' <<<"$out")
  [ "$(jq -r '.sources.gh' <<<"$meta")" = "true" ] || { echo "skip:gh で Issue を読めない"; return; }
  [ "$(jq -r '.marks.in_progress.exists' <<<"$meta")" = "true" ] || { echo "blocked:gh-work-queue-marks (着手印「$(jq -r '.marks.in_progress.name' <<<"$meta")」が無い)"; return; }
  if jq -e '.incomplete | index("issues") or index("prs")' <<<"$meta" >/dev/null; then
    echo "skip:Issue か PR の一覧を読めず、印だけ残ったかを確かめられない"; return
  fi
  dropped=$(jq -r 'select(.kind == "issue" and .state == "dropped") | "#\(.number)"' <<<"$out" | tr '\n' ' ')
  if [ -n "${dropped// /}" ]; then
    echo "fail:着手印だけ残った Issue: ${dropped% }"; return
  fi
  echo "ok:$(jq -r '.counts | "ready \(.ready) / busy \(.busy) / discuss \(.discuss)"' <<<"$meta")$(jq -r 'if (.incomplete | index("issues-capped")) then " (Issue が多く先頭 200 件だけ見た)" else "" end' <<<"$meta")"
}

# ---- 項目ループ ----

while IFS= read -r item; do
  # cadence フィルタ (--cadence 指定時のみ絞る。既定は全件)
  if [ -n "$cadence_filter" ] && [ "$(jq -r '.cadence // "bootstrap"' <<<"$item")" != "$cadence_filter" ]; then
    continue
  fi

  id=$(jq -r .id <<<"$item")
  level=$(jq -r .level <<<"$item")
  why=$(jq -r .why <<<"$item")
  fix=$(jq -r '.fix // ""' <<<"$item")
  fix=${fix//\{repo\}/$repo}
  fix_kind=$(jq -r '.fix_kind // ""' <<<"$item")
  ctype=$(jq -r .check.type <<<"$item")

  emit_visibility_skip "$id" github "$level" "$item" "$visibility" && continue

  case "$ctype" in
    gh_api)
      endpoint=$(jq -r .check.endpoint <<<"$item")
      endpoint=${endpoint//\{repo\}/$repo}
      expect=$(jq -r .check.expect <<<"$item")
      jq_expr=$(jq -r .check.jq <<<"$item")
      if [ "$endpoint" = "repos/$repo" ]; then
        body=$repo_json
      elif ! body=$(gh api "$endpoint" 2>/dev/null); then
        emit "$id" github "$level" skip "$endpoint を取得できない (トークン権限を確認)"
        continue
      fi
      actual=$(jq -r "$jq_expr" <<<"$body" 2>/dev/null) || actual="(jq 評価エラー)"
      if [ "$actual" = "$expect" ]; then
        emit "$id" github "$level" ok "値: $actual"
      else
        emit "$id" github "$level" "$(fail_status "$level")" "期待 $expect / 実際 $actual — $why" "$fix" "$fix_kind"
      fi
      ;;
    builtin)
      emit_builtin_result "$id" github "$level" "$(jq -r .check.name <<<"$item")" "$why" "$fix" "$fix_kind"
      ;;
    *)
      emit "$id" github "$level" skip "check.type '$ctype' はこのスクリプトの対象外"
      ;;
  esac
done < <(jq -c '.items[] | select(.layer == "github")' "$manifest")

exit 0
