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
fix_body_limit=3000
confirm_body_limit=3000

append_review_section() {
  local reviewer="$1" heading="$2"
  local fix_file="$run_dir/$reviewer-fix.md"
  local confirm_file="$run_dir/$reviewer-fix-confirm.md"

  printf '\n\n### %s Implementation Review\n\n' "$heading"
  append_capped "$run_dir/$reviewer-review.md" "$review_body_limit"
  if [[ -s "$confirm_file" ]]; then
    printf '\n\n#### Codex による修正内容\n\n'
    append_capped "$fix_file" "$fix_body_limit"
    printf '\n\n#### 指摘解消の確認\n\n'
    append_capped "$confirm_file" "$confirm_body_limit"
  fi
}

render_pr_body() {
  local output_file="$1"
  local raw_file="${output_file}.raw"
  local truncated_file="${output_file}.truncated"
  local footer_file="${output_file}.footer"
  local notice=$'\n\n[Output truncated at 60000 bytes; full output remains in workflow artifacts.]  \n\n'
  local notice_size footer_size head_limit body_size

  {
    if [[ -s "$run_dir/claude-fix-confirm.md" || -s "$run_dir/codex-fix-confirm.md" ]]; then
      printf '## 概要\n\nIssue #%s の要求を Final Implementation Plan に従って実装します。Claude Code と Codex の実装レビューは各 1 回実施しました。FAIL となったレビューの指摘は Codex が修正し、指摘を出したレビュアーが解消を確認しています。リポジトリの自動検証も成功しています。\n\n' "$ISSUE_NUMBER"
    else
      printf '## 概要\n\nIssue #%s の要求を Final Implementation Plan に従って実装します。Claude Code と Codex の実装レビュー、およびリポジトリの自動検証はすべて PASS しています。\n\n' "$ISSUE_NUMBER"
    fi
    printf '## 対応方針\n\n### Final Implementation Plan\n\n'
    append_capped "$run_dir/final-plan.md" "$plan_body_limit"
    printf '\n\n```mermaid\nflowchart LR\n  Issue[Issue #%s] --> Plan[Final Plan]\n  Plan --> Implementation[Codex implementation]\n  Implementation --> Checks[lint / test / build]\n  Checks --> Reviews[Claude and Codex reviews]\n  Reviews -->|PASS| Human[Human review and merge]\n  Reviews -->|FAIL| Fix[Codex fix] --> Checks\n```\n' "$ISSUE_NUMBER"
    printf '\n## 変更内容\n\n| 対象 | 変更 | 備考 |\n| --- | --- | --- |\n| Issue #%s | Final Plan に基づく実装 | 詳細は以下の修正前の実装概要と最終差分を参照 |\n\n### 修正前の実装概要\n\n' "$ISSUE_NUMBER"
    append_capped "$run_dir/implementation.md" "$implementation_body_limit"
    printf '\n\n## 検証\n\n- [x] リポジトリで定義されたチェック（未定義の項目は SKIP）\n'
    if [[ -s "$run_dir/claude-fix-confirm.md" ]]; then
      printf '%s\n' '- [x] Claude Code Implementation Review（FAIL → Codex が修正 → 指摘解消を確認 PASS）'
    else
      printf '%s\n' '- [x] Claude Code Implementation Review（PASS）'
    fi
    if [[ -s "$run_dir/codex-fix-confirm.md" ]]; then
      printf '%s\n' '- [x] Codex Implementation Review（FAIL → Codex が修正 → 指摘解消を確認 PASS）'
    else
      printf '%s\n' '- [x] Codex Implementation Review（PASS）'
    fi
    printf '\n> 実行結果（lint / test / build の実行・SKIPを含む）\n>\n'
    append_capped "$run_dir/checks.md" "$checks_body_limit" | sed 's/^/> /'
    append_review_section claude 'Claude Code'
    append_review_section codex 'Codex'
    printf '\n\n## リスク・影響範囲\n\n自動生成された変更のため、main へのマージ前に人間による差分とレビュー結果の確認が必要です。\n'
  } >"$raw_file"

  # コードフェンス内のコマンド出力やMermaid構文は変えずに、生成文を
  # リポジトリのMarkdown表記規約に合わせる。
  awk '
    /^```/ { fenced = !fenced; print; next }
    fenced || /^$/ { print; next }
    { print $0 "  " }
  ' "$raw_file" >"$output_file"
  printf '\n## 関連  \n\nCloses #%s  \n' "$ISSUE_NUMBER" >>"$output_file"

  body_size="$(wc -c <"$output_file")"
  if (( body_size > pr_body_limit )); then
    printf 'Generated pull request body exceeded %s bytes; truncating it.\n' "$pr_body_limit" >&2
    printf '## 関連  \n\nCloses #%s  \n' "$ISSUE_NUMBER" >"$footer_file"
    notice_size="$(printf '%s' "$notice" | wc -c)"
    footer_size="$(wc -c <"$footer_file")"
    head_limit=$((pr_body_limit - notice_size - footer_size))
    {
      utf8_head "$output_file" "$head_limit"
      printf '%s' "$notice"
      cat "$footer_file"
    } >"$truncated_file"
    mv "$truncated_file" "$output_file"
  fi

  rm -f -- "$raw_file" "$truncated_file" "$footer_file"
}

render_pr_body "$RUNNER_TEMP/agent-pr.md"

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
