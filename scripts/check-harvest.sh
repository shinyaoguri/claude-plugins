#!/usr/bin/env bash
# 取り込み台帳 (harvest-ledger.json) の検査。要 jq と gh (認証済み or GH_TOKEN)。
#
# 開発のやり方は、このリポでなく実際に開発しているリポ (mokume など) で育つ。台帳は取り込み元ごとに
# 「どこを見るか (watch)」と「どこまで読んだか (reviewed_against)」を持ち、ここで遅れを検知する。
# 検知を消せるのは、台帳を進める PR (harvest スキルの見直し) だけ (ADR 0034)。
#
#   読み残し        watch に当たる変更が reviewed_against の後にあり、最も古いものから grace_days を過ぎた
#   分岐したコピー  2 つ以上の取り込み元に同名の .claude/skills/<name>/ があり、decisions に skill:<name> が無い
#   前提が崩れた    reviewed_against が既定ブランチの祖先でない (force push 等)・台帳や応答が読めない
#
# **PR CI では流さない。週次の freshness だけ。** 取り込み元への push でこのリポの PR が赤くなっては
# いけない (ADR 0027 決定 2 と同じ理由)。
#
# 台帳の在処は $HARVEST_LEDGER (テストと手元の確認用) → 無ければリポ直下。
# 現在時刻は $HARVEST_NOW (epoch 秒。テスト用) → 無ければ実時刻。
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

ledger_file=${HARVEST_LEDGER:-harvest-ledger.json}
fail=0

ng() {
  echo "NG: $*" >&2
  fail=1
}

if ! ledger=$(jq -e . "$ledger_file" 2>/dev/null); then
  echo "NG: 台帳 $ledger_file を読めない" >&2
  exit 1
fi
if ! jq -e '(.grace_days | type == "number") and (.sources | type == "object" and length > 0)
    and ([.sources[] | (.watch | type == "array") and (.reviewed_against | type == "string")] | all)
    and (.decisions | type == "array")' <<<"$ledger" >/dev/null; then
  echo "NG: 台帳の形が想定と違う (grace_days / sources[].watch / sources[].reviewed_against / decisions)" >&2
  exit 1
fi

grace_days=$(jq -r '.grace_days' <<<"$ledger")
now=${HARVEST_NOW:-$(date +%s)}

# pending は追跡先の Issue が無いと「決めない」の言い換えになる
if bad=$(jq -r '.decisions[] | select(.verdict == "pending" and ((.ref // "") == "")) | .subject' <<<"$ledger") && [ -n "$bad" ]; then
  while IFS= read -r s; do ng "decisions の $s は pending なのに ref (追跡する Issue) が無い"; done <<<"$bad"
fi
if bad=$(jq -r '.decisions[] | select(.verdict | IN("plugin", "template", "stay", "reject", "pending") | not) | "\(.subject) (\(.verdict))"' <<<"$ledger") && [ -n "$bad" ]; then
  while IFS= read -r s; do ng "decisions の $s の verdict が plugin / template / stay / reject / pending のどれでもない"; done <<<"$bad"
fi

skills_seen=""

while IFS= read -r repo; do
  src=$(jq -c --arg r "$repo" '.sources[$r]' <<<"$ledger")
  cursor=$(jq -r '.reviewed_against' <<<"$src")

  if ! branch=$(gh api "repos/$repo" --jq '.default_branch' 2>/dev/null) || [ -z "$branch" ]; then
    ng "$repo を読めない (リネーム・削除・非公開化を確認)"
    continue
  fi

  # 台帳の位置が既定ブランチの祖先でなければ、以降の比較が意味を持たない
  if ! status=$(gh api "repos/$repo/compare/$cursor...$branch" --jq '.status' 2>/dev/null) ||
    ! [[ "$status" == ahead || "$status" == identical ]]; then
    ng "$repo の reviewed_against ($cursor) が $branch の履歴に無い (force push か SHA の誤り。harvest で読み直して台帳を進める)"
    continue
  fi

  if [ "$status" = ahead ]; then
    if ! since=$(gh api "repos/$repo/commits/$cursor" --jq '.commit.committer.date' 2>/dev/null) || [ -z "$since" ]; then
      ng "$repo の reviewed_against ($cursor) の日付を読めない"
      continue
    fi
    # watch の各パスについて、台帳の位置より後のコミットを集める。since は日付で切るので、
    # 同時刻の台帳のコミット自身は SHA で外す (gh の --jq は --arg を取らないので、16 進の SHA を
    # 検査してから式へ埋め込む)
    if ! [[ "$cursor" =~ ^[0-9a-f]{7,40}$ ]]; then
      ng "$repo の reviewed_against ($cursor) が SHA の形でない"
      continue
    fi
    unread=""
    while IFS= read -r path; do
      if ! got=$(gh api "repos/$repo/commits?sha=$branch&path=${path%/}&since=$since&per_page=100" \
        --jq ".[] | select(.sha | startswith(\"$cursor\") | not) | \"\\(.commit.committer.date) \\(.sha[0:7])\"" 2>/dev/null); then
        ng "$repo の $path の履歴を読めない"
        continue 2
      fi
      [ -n "$got" ] && unread+="$got $path"$'\n'
    done < <(jq -r '.watch[]' <<<"$src")

    if [ -n "$unread" ]; then
      oldest=$(sort <<<"${unread%$'\n'}" | head -1)
      oldest_date=${oldest%% *}
      age=$(jq -nr --arg d "$oldest_date" --argjson now "$now" '(($now - ($d | fromdateiso8601)) / 86400) | floor')
      count=$(sort -u -k2,2 <<<"${unread%$'\n'}" | wc -l | tr -d ' ')
      if [ "$age" -gt "$grace_days" ]; then
        ng "$repo に読み残しがある: watch に当たるコミット $count 件、最も古いのは $age 日前 ($oldest)。grace_days は $grace_days 日。harvest スキルで読んで台帳を進める"
      else
        echo "info: $repo に読み残し $count 件 (最も古いのは $age 日前。grace_days $grace_days 日以内)"
      fi
    fi
  fi

  # 同名スキルの突き合わせ用に、取り込み元が持つリポ固有スキルを集める (無ければ 404 で空)
  names=$(gh api "repos/$repo/contents/.claude/skills?ref=$branch" --jq '.[] | select(.type == "dir") | .name' 2>/dev/null || true)
  while IFS= read -r n; do
    [ -n "$n" ] && skills_seen+="$n $repo"$'\n'
  done <<<"$names"
done < <(jq -r '.sources | keys[]' <<<"$ledger")

# 2 つ以上の取り込み元にある同名スキルは、コピーされて分岐している疑いが強い
if [ -n "$skills_seen" ]; then
  while IFS= read -r name; do
    if ! jq -e --arg s "skill:$name" 'any(.decisions[]; .subject == $s)' <<<"$ledger" >/dev/null; then
      where=$(awk -v n="$name" '$1 == n { print $2 }' <<<"${skills_seen%$'\n'}" | paste -sd ' ' -)
      ng "同名のスキル $name が複数の取り込み元にある ($where)。decisions に skill:$name の判断が無い"
    fi
  done < <(awk '{ print $1 }' <<<"${skills_seen%$'\n'}" | sort | uniq -d)
fi

if [ "$fail" -eq 0 ]; then
  echo "OK: 取り込み台帳に遅れ・未判断の分岐は無い"
fi
exit "$fail"
