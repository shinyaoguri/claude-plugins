#!/usr/bin/env bash
# 開発規約の共通の核のうち、GitHub の設定で止めるものを 1 つのリポに当てる (ADR 0259)。要 gh / jq。
#
#   rs-core-apply.sh <owner/repo>            # 足りないものを表示するだけ (何か足りなければ exit 1)
#   rs-core-apply.sh <owner/repo> --apply    # 当てる。当てる前の設定を保存し、戻し方を出す
#
#   --check <名前>   必須チェックに足す CI ジョブ名 (繰り返せる)。既定ブランチの最新コミットか、
#                    直近の PR で報告された名前でなければ止まる (綴りを誤ると PR が全部止まるため)
#   --no-core-check  repo-core / check を必須にしない (PR で CI が走らない bot があるリポ)
#   --no-pr-rule     PR 必須を入れない (bot が既定ブランチへ直接 push するリポ)。必須チェックも入れない
#
# **既存の ruleset と classic 保護には触らない。** GitHub は重なった ruleset のうち厳しい方を効かせるので、
# repo-core という ruleset を足すだけで最低限が揃う。ほかの ruleset がすでに全部を満たしていれば、足さない。
#
# 設定を定義ファイルで管理するリポ (.github/repo-settings.json・.github/rulesets/) では、その定義を
# 直すのが先になる (ADR 0008)。ここで当てた値は、次にその定義を当てたときに戻されうる。
set -uo pipefail

usage() { sed -n '4,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "NG: $*" >&2; exit 1; }

repo="" apply=0 core_check=1 pr_rule=1
checks=()
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) apply=1 ;;
    --no-core-check) core_check=0 ;;
    --no-pr-rule) pr_rule=0 ;;
    --check) [ -n "${2:-}" ] || usage; checks+=("$2"); shift ;;
    -*) usage ;;
    *) [ -z "$repo" ] || usage; repo=$1 ;;
  esac
  shift
done
[[ "$repo" == */* ]] || usage
[ "$pr_rule" -eq 1 ] || [ "${#checks[@]}" -eq 0 ] || die "--no-pr-rule と --check は一緒に使えない"
command -v gh >/dev/null && command -v jq >/dev/null || die "gh と jq が要る"

# ---- 現状 ----
current=$(gh api "repos/$repo") || die "repos/$repo を読めない"
[ "$(jq -r '.permissions.admin // false' <<<"$current")" = true ] || die "$repo の admin 権限が無い"
[ "$(jq -r .archived <<<"$current")" = false ] || die "$repo はアーカイブ済み"
branch=$(jq -r .default_branch <<<"$current")
list=$(gh api "repos/$repo/rulesets?includes_parents=false") || die "ruleset を読めない"
effective=$(gh api "repos/$repo/rules/branches/$branch") || die "$branch に効いている規則を読めない"
own_id=$(jq -r 'first(.[] | select(.name == "repo-core") | .id) // empty' <<<"$list")
own="null"
if [ -n "$own_id" ]; then own=$(gh api "repos/$repo/rulesets/$own_id") || die "ruleset repo-core を読めない"; fi

todo=()
need() { todo+=("$1"); echo "不足: $1"; }

# ---- マージ設定と秘密の検査 ----
want_repo='{"allow_squash_merge":true,"allow_merge_commit":false,"allow_rebase_merge":false,
  "squash_merge_commit_title":"PR_TITLE","squash_merge_commit_message":"PR_BODY",
  "delete_branch_on_merge":true,"allow_auto_merge":true}'
patch=$(jq -c --argjson w "$want_repo" '. as $c | $w | with_entries(select($c[.key] != .value))' <<<"$current")
before=$(jq -c --argjson p "$patch" '. as $c | $p | with_entries(.value = $c[.key])' <<<"$current")
if [ "$(jq -r .private <<<"$current")" = false ]; then
  for k in secret_scanning secret_scanning_push_protection; do
    have=$(jq -r --arg k "$k" '.security_and_analysis[$k].status // "disabled"' <<<"$current")
    [ "$have" = enabled ] && continue
    patch=$(jq -c --arg k "$k" '.security_and_analysis[$k].status = "enabled"' <<<"$patch")
    before=$(jq -c --arg k "$k" --arg v "$have" '.security_and_analysis[$k].status = $v' <<<"$before")
  done
fi
[ "$patch" = "{}" ] || need "リポジトリ設定 $patch"

gh api "repos/$repo/vulnerability-alerts" >/dev/null 2>&1; alerts=$?
[ "$alerts" -eq 0 ] || need "脆弱性アラート"

# ---- ラベル ----
labels=$(gh label list -R "$repo" --limit 200 --json name --jq '.[].name') || die "ラベルを読めない"
missing_labels=()
for l in "status: in progress" "no-issue"; do
  grep -qxF "$l" <<<"$labels" || { missing_labels+=("$l"); need "ラベル「$l」"; }
done

# ---- ruleset ----
if [ "$pr_rule" -eq 1 ]; then
  if [ "${#checks[@]}" -gt 0 ]; then
    # 直近の PR の先端も見る。既定ブランチでは走らない (pull_request だけの) ジョブがあるため
    seen=$(
      { echo "$branch"; gh api "repos/$repo/pulls?state=all&per_page=5" --jq '.[].head.sha'; } | while IFS= read -r ref; do
        gh api "repos/$repo/commits/$ref/check-runs?per_page=100" --jq '.check_runs[].name' 2>/dev/null
      done | sort -u
    )
    for c in "${checks[@]}"; do
      grep -qxF -- "$c" <<<"$seen" || die "必須チェック「$c」が、最近の CI に無い。報告されない名前を必須にすると PR が全部止まる。あるもの: $(paste -sd, - <<<"$seen")"
    done
  fi
  if [ "$core_check" -eq 1 ]; then
    if gh api "repos/$repo/contents/.github/workflows/repo-core.yml?ref=$branch" >/dev/null 2>&1; then
      checks+=("repo-core / check")
    else
      echo "注意: $branch に .github/workflows/repo-core.yml が無いので、repo-core / check は必須にしない (置いてから打ち直す)"
    fi
  fi
fi

contexts=$(printf '%s\n' ${checks[@]+"${checks[@]}"} | jq -Rnc '[inputs | select(. != "")] | unique')
# すでに repo-core で必須にしたものは残す (--check を付け忘れた打ち直しで、静かに外れないように)
[ "$pr_rule" -eq 0 ] || contexts=$(jq -c --argjson own "$own" '. + [$own.rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | unique' <<<"$contexts")
rules=$(jq -nc --argjson ctx "$contexts" --argjson pr "$pr_rule" '
  [ {type:"deletion"}, {type:"non_fast_forward"}, {type:"required_linear_history"}, {type:"required_signatures"} ]
  + (if $pr == 1 then [{type:"pull_request", parameters:{
      required_approving_review_count:0, dismiss_stale_reviews_on_push:false, require_code_owner_review:false,
      require_last_push_approval:false, required_review_thread_resolution:false, allowed_merge_methods:["squash"]}}] else [] end)
  + (if ($ctx | length) > 0 then [{type:"required_status_checks", parameters:{
      strict_required_status_checks_policy:false, do_not_enforce_on_create:false,
      required_status_checks:[$ctx[] | {context:.}]}}] else [] end)')
ruleset=$(jq -nc --argjson rules "$rules" '{name:"repo-core", target:"branch", enforcement:"active", bypass_actors:[],
  conditions:{ref_name:{include:["~DEFAULT_BRANCH"], exclude:[]}}, rules:$rules}')

# 満たしているかは、種類と必須チェックの名前で見る (承認数などの細部は、既存の ruleset の流儀に任せる)
shape='def shape: {types: ([.[].type] | unique),
  ctx: ([.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | unique)};'
covered=$(jq -n --argjson have "$effective" --argjson want "$rules" --argjson own "${own_id:-0}" "$shape"'
  ($want | shape) as $w | ([$have[] | select(.ruleset_id != $own)] | shape) as $h
  | (($w.types - $h.types) + ($w.ctx - $h.ctx)) | length == 0')
same=$(jq -n --argjson own "$own" --argjson want "$ruleset" "$shape"'
  $own != null and $own.enforcement == "active" and $own.conditions == $want.conditions
  and ($own.rules | shape) == ($want.rules | shape)')
rs_action=none
if [ "$same" != true ] && { [ -n "$own_id" ] || [ "$covered" != true ]; }; then
  rs_action=$([ -n "$own_id" ] && echo update || echo create)
  need "ruleset repo-core ($(jq -r '[.rules[].type] | join(" ")' <<<"$ruleset")、必須チェック: $(jq -r 'if length == 0 then "なし" else join(", ") end' <<<"$contexts"))"
fi
[ "$(jq -r 'length' <<<"$contexts")" -gt 0 ] || [ "$pr_rule" -eq 0 ] || jq -e 'any(.[]; .type == "required_status_checks")' <<<"$effective" >/dev/null \
  || echo "注意: ruleset に必須チェックが 1 つも無い。auto-merge は CI を待たずに merge する (classic 保護の分はここでは見ていない)"

# ---- 結果 ----
if [ "${#todo[@]}" -eq 0 ]; then echo "OK: $repo は揃っている"; exit 0; fi
if [ "$apply" -eq 0 ]; then echo "当てるには --apply を付ける"; exit 1; fi

# ---- 適用 ----
state="${XDG_STATE_HOME:-$HOME/.local/state}/repo-core"
mkdir -p "$state" || die "$state を作れない"
saved="$state/${repo/\//__}-$(date +%Y%m%d-%H%M%S)"
printf '%s\n' "$before" > "$saved.repo.json" || die "適用前の設定を保存できない"
[ "$own" = null ] || jq '{name,target,enforcement,bypass_actors,conditions,rules}' <<<"$own" > "$saved.ruleset.json" || die "適用前の ruleset を保存できない"

undo=()
fail=0
step() { # <説明> <戻し方> <gh の引数...>
  local name=$1 back=$2 out; shift 2
  if out=$("$@" 2>&1); then echo "適用: $name"; [ -z "$back" ] || undo+=("$back")
  else echo "NG: $name — $(tail -1 <<<"$out")" >&2; fail=1; fi
}
[ "$patch" = "{}" ] || step "リポジトリ設定" "gh api -X PATCH repos/$repo --input $saved.repo.json" \
  gh api -X PATCH "repos/$repo" --input - <<<"$patch"
[ "$alerts" -eq 0 ] || step "脆弱性アラート" "gh api -X DELETE repos/$repo/vulnerability-alerts" \
  gh api -X PUT "repos/$repo/vulnerability-alerts"
for l in ${missing_labels[@]+"${missing_labels[@]}"}; do
  case "$l" in
    no-issue) color=ededed desc="閉じる Issue が無い例外の PR" ;;
    *) color=fbca04 desc="着手中。merge か中断で外す" ;;
  esac
  step "ラベル「$l」" "" gh label create "$l" -R "$repo" --color "$color" --description "$desc"
done
case "$rs_action" in
  create) step "ruleset repo-core を追加" "gh api -X DELETE repos/$repo/rulesets/\$(gh api repos/$repo/rulesets --jq '.[] | select(.name == \"repo-core\") | .id')" \
      gh api -X POST "repos/$repo/rulesets" --input - <<<"$ruleset" ;;
  update) step "ruleset repo-core を更新" "gh api -X PUT repos/$repo/rulesets/$own_id --input $saved.ruleset.json" \
      gh api -X PUT "repos/$repo/rulesets/$own_id" --input - <<<"$ruleset" ;;
esac
if [ "${#undo[@]}" -gt 0 ]; then echo "戻すには:"; printf '  %s\n' "${undo[@]}"; fi
exit "$fail"
