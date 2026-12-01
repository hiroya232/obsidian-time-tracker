#!/usr/bin/env bash
# llm-test ワークフローの結果を、warning アノテーションと PR の Sticky Comment で知らせる。
# 使い方: llm-test-report.sh <test:llm の終了コード> <test:llm が書いた結果の JSON>
# 判定のぶれによるアサーション失敗だけなら（タスクの終了コードによらず）0 で終わり、それ以外の失敗は 1 で終わってジョブを失敗させる。
set -euo pipefail

status=$1
result=$2
marker='<!-- llm-test-report -->'

# 結果ファイルが無いのは、タスクが途中で落ちたか、取り決めを満たしていないため。
if [[ ! -s $result ]]; then
  echo "::error title=llm test error::結果ファイルが無い。test:llm が LLM_TEST_RESULT のパスに結果を書いているか確認する。"
  exit 1
fi
if ! jq -e '(.assertionFailures | type) == "array" and (.otherFailures | type) == "array"' "$result" >/dev/null; then
  echo "::error title=llm test error::結果ファイルに assertionFailures・otherFailures の配列が無い。"
  exit 1
fi
assertion_count=$(jq '.assertionFailures | length' "$result")
other_count=$(jq '.otherFailures | length' "$result")

# 終了コードを返さないタスクもあるので、結果ファイルの失敗も終了コードと別に見る。
if [[ $other_count -ne 0 || ($status -ne 0 && $assertion_count -eq 0) ]]; then
  echo "::error title=llm test error::判定のぶれ以外の理由で失敗した。ログを確認する。"
  exit 1
fi

if [[ $assertion_count -ne 0 ]]; then
  jq -r '.assertionFailures[] | "::warning title=llm test failed::\(.name | gsub("\n"; " ")): \(.message | gsub("\n"; " "))"' "$result"
fi

# PR 以外（手動実行）では、コメントする先が無い。
if [[ -z ${PR_NUMBER:-} ]]; then
  exit 0
fi

# GitHub API の一時的な失敗で、判定のぶれだけの結果をジョブの失敗にしない。
comment_failed() {
  echo "::warning title=llm test report::PR へのコメントに失敗した。"
  exit 0
}

# 実行中に新しいコミットが push されていたら、古い結果でコメントを上書きしない。
latest_sha=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$PR_NUMBER" --jq .head.sha) || comment_failed
if [[ $latest_sha != "$HEAD_SHA" ]]; then
  echo "PR の最新コミット $latest_sha は評価したコミット $HEAD_SHA と違うため、コメントしない。"
  exit 0
fi

comment_id=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" \
  --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"$marker\"))) | .id" | head -n 1) || comment_failed

run_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

if [[ $assertion_count -eq 0 ]]; then
  if [[ -z $comment_id ]]; then
    exit 0
  fi
  body=$(printf '%s\n### ✅ LLM テストの失敗は解消した\n\n- 評価したコミット: %s\n- 実行結果: %s\n' \
    "$marker" "$HEAD_SHA" "$run_url")
else
  rows=$(jq -r '.assertionFailures[] | [.name, (.expected | if . == null then "-" end), (.actual | if . == null then "-" end), .message]
    | map(tostring | gsub("\\|"; "\\|") | gsub("\n"; " ")) | "| \(.[0]) | \(.[1]) | \(.[2]) | \(.[3]) |"' "$result")
  body=$(printf '%s\n### ⚠️ LLM テストが失敗した（非ブロッキング）\n\nLLM の判定は結果がぶれるため、このテストは失敗してもチェックを成功扱いにしている。\n\n- 評価したコミット: %s\n- 実行結果: %s\n\n| テスト | 期待値 | 実測値 | メッセージ |\n| --- | --- | --- | --- |\n%s\n' \
    "$marker" "$HEAD_SHA" "$run_url" "$rows")
fi

if [[ -n $comment_id ]]; then
  gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$comment_id" -f body="$body" >/dev/null || comment_failed
else
  gh api --method POST "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" -f body="$body" >/dev/null || comment_failed
fi
