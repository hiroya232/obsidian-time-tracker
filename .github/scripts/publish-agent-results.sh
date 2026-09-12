#!/usr/bin/env bash
set -euo pipefail

: "${ISSUE_NUMBER:?}"
: "${GITHUB_REPOSITORY:?}"
: "${GH_TOKEN:?}"
: "${AGENT_RESULT:?}"
: "${DEFAULT_BRANCH:?}"

run_dir=.agent-run
branch="agent/issue-$ISSUE_NUMBER"

comment_artifact() {
  local heading="$1" file="$2"
  [[ -s "$file" ]] || return 0
  { printf '## %s\n\n' "$heading"; utf8_head "$file" 60000; } >"$RUNNER_TEMP/agent-comment.md"
  if ! gh issue comment "$ISSUE_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$RUNNER_TEMP/agent-comment.md"; then
    printf 'Warning: failed to post the `%s` issue comment.\n' "$heading" >&2
  fi
  return 0
}

utf8_head() {
  local file="$1" limit="$2"
  python3 - "$file" "$limit" <<'PY'
from pathlib import Path
import sys

path, limit = sys.argv[1], int(sys.argv[2])
with Path(path).open("rb") as source:
    data = source.read(limit)
    truncated = source.read(1) != b""
if truncated:
    data = data[:limit].decode("utf-8", errors="ignore").encode("utf-8")
sys.stdout.buffer.write(data)
PY
}

append_capped() {
  local file="$1" limit="$2" size
  [[ -s "$file" ]] || return 0
  utf8_head "$file" "$limit"
  size="$(wc -c <"$file")"
  if (( size > limit )); then
    printf '\n\n[Output truncated at %s bytes; full output remains in workflow artifacts.]\n' "$limit"
  fi
}

comment_artifact "Claude implementation plan" "$run_dir/plan.md"
comment_artifact "Codex plan review" "$run_dir/plan-review.md"
comment_artifact "Final implementation plan" "$run_dir/final-plan.md"

if [[ "$AGENT_RESULT" != success ]]; then
  if [[ ! -s "$run_dir/failure.md" ]]; then
    mkdir -p "$run_dir"
    printf 'The workflow failed before an AI phase produced diagnostics. Inspect the GitHub Actions job.\n' >"$run_dir/failure.md"
  fi
  comment_artifact "Agent workflow failed" "$run_dir/failure.md"
  exit 0
fi

actual_branch="$(git branch --show-current)"
if [[ "$actual_branch" != "$branch" ]]; then
  printf 'Expected branch `%s`, but checked out `%s`; refusing to commit.\n' "$branch" "${actual_branch:-DETACHED HEAD}" >&2
  exit 1
fi

existing_pr="$(gh pr list --repo "$GITHUB_REPOSITORY" --head "$branch" --state all --json number,state --jq '.[0].number // empty')"
if [[ -n "$existing_pr" ]]; then
  pr_state="$(gh pr view "$existing_pr" --repo "$GITHUB_REPOSITORY" --json state --jq .state)"
  if [[ "$pr_state" == MERGED ]]; then
    mkdir -p "$run_dir"
    printf 'A pull request for `%s` is already merged; no commit or push was performed.\n' "$branch" >"$run_dir/failure.md"
    comment_artifact "Agent workflow stopped" "$run_dir/failure.md"
    exit 0
  fi
fi

pr_body_limit=60000
plan_body_limit=8000
implementation_body_limit=10000
checks_body_limit=8000
review_body_limit=8000

{
  printf '## 概要\n\nIssue #%s の要求を Final Implementation Plan に従って実装します。Claude Code と Codex の実装レビュー、およびリポジトリの自動検証はすべて PASS しています。\n\n' "$ISSUE_NUMBER"
  printf '## 対応方針\n\n### Final Implementation Plan\n\n'
  append_capped "$run_dir/final-plan.md" "$plan_body_limit"
  printf '\n\n```mermaid\nflowchart LR\n  Issue[Issue #%s] --> Plan[Final Plan]\n  Plan --> Implementation[Codex implementation]\n  Implementation --> Checks[lint / test / build]\n  Checks --> Reviews[Claude and Codex reviews]\n  Reviews --> Human[Human review and merge]\n```\n' "$ISSUE_NUMBER"
  printf '\n## 変更内容\n\n| 対象 | 変更 | 備考 |\n| --- | --- | --- |\n| Issue #%s | Final Plan に基づく実装 | 詳細は以下の実装概要を参照 |\n\n### 実装概要\n\n' "$ISSUE_NUMBER"
  append_capped "$run_dir/implementation.md" "$implementation_body_limit"
  printf '\n\n## 検証\n\n- [x] リポジトリで定義されたチェック（未定義の項目は SKIP）\n- [x] Claude Code Implementation Review\n- [x] Codex Implementation Review\n\n> 実行結果（lint / test / build の実行・SKIPを含む）\n>\n'
  append_capped "$run_dir/checks.md" "$checks_body_limit" | sed 's/^/> /'
  printf '\n\n### Claude Code Implementation Review\n\n'
  append_capped "$run_dir/claude-review.md" "$review_body_limit"
  printf '\n\n### Codex Implementation Review\n\n'
  append_capped "$run_dir/codex-review.md" "$review_body_limit"
  printf '\n\n## リスク・影響範囲\n\n自動生成された変更のため、main へのマージ前に人間による差分とレビュー結果の確認が必要です。\n'
  printf '\n## 関連\n\nCloses #%s\n' "$ISSUE_NUMBER"
} >"$RUNNER_TEMP/agent-pr.md"

# コードフェンス内のコマンド出力やMermaid構文は変えずに、生成文を
# リポジトリのMarkdown表記規約に合わせる。
awk '
  /^```/ { fenced = !fenced; print; next }
  fenced || /^$/ { print; next }
  { print $0 "  " }
' "$RUNNER_TEMP/agent-pr.md" >"$RUNNER_TEMP/agent-pr-formatted.md"
mv "$RUNNER_TEMP/agent-pr-formatted.md" "$RUNNER_TEMP/agent-pr.md"

body_size="$(wc -c <"$RUNNER_TEMP/agent-pr.md")"
if (( body_size > pr_body_limit )); then
  printf 'Generated pull request body exceeded %s bytes; truncating it.\n' "$pr_body_limit" >&2
  utf8_head "$RUNNER_TEMP/agent-pr.md" "$pr_body_limit" >"$RUNNER_TEMP/agent-pr-truncated.md"
  mv "$RUNNER_TEMP/agent-pr-truncated.md" "$RUNNER_TEMP/agent-pr.md"
fi

git config user.name "agent-implement[bot]"
git config user.email "agent-implement[bot]@users.noreply.github.com"
gh auth setup-git
git reset --quiet -- .
git add -A -- ':!.agent-run' ':!.agent-input'
if git diff --cached --quiet; then
  printf 'No new changes to commit; updating the existing branch without an empty commit.\n'
else
  git -c core.hooksPath=/dev/null commit --no-verify -m "Implement issue #$ISSUE_NUMBER"
fi
git -c core.hooksPath=/dev/null push --no-verify --force-with-lease --set-upstream origin "HEAD:$branch"

if [[ -n "$existing_pr" ]]; then
  [[ "$pr_state" == OPEN ]] || gh pr reopen "$existing_pr" --repo "$GITHUB_REPOSITORY"
  gh pr edit "$existing_pr" --repo "$GITHUB_REPOSITORY" \
    --title "feat: implement issue #$ISSUE_NUMBER" \
    --body-file "$RUNNER_TEMP/agent-pr.md"
  pr_url="$(gh pr view "$existing_pr" --repo "$GITHUB_REPOSITORY" --json url --jq .url)"
else
  pr_url="$(gh pr create --repo "$GITHUB_REPOSITORY" --base "$DEFAULT_BRANCH" --head "$branch" \
    --title "feat: implement issue #$ISSUE_NUMBER" --body-file "$RUNNER_TEMP/agent-pr.md")"
fi
printf 'Pull request ready for human review: %s\n' "$pr_url" >"$RUNNER_TEMP/agent-success.md"
comment_artifact "Agent workflow completed" "$RUNNER_TEMP/agent-success.md"
