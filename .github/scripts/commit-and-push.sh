#!/usr/bin/env bash
set -Eeuo pipefail

: "${ISSUE_NUMBER:?}"
: "${GITHUB_REPOSITORY:?}"
: "${GH_TOKEN:?}"
: "${AGENT_RESULT:?}"
: "${GITHUB_RUN_ID:?}"

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-publish-lib.sh"

record_push_state() {
  printf 'pushed=%s\n' "$1" >>"$GITHUB_OUTPUT"
}

push_error() {
  local status=$?
  # The parent shell reports command-substitution failures once.
  if (( BASH_SUBSHELL > 0 )); then
    exit "$status"
  fi
  set +e
  trap - ERR
  mkdir -p "$run_dir"
  {
    printf '失敗フェーズ: %s (exit %s)\n\n' "$phase" "$status"
    printf 'ログ: %s\n' "$run_url"
  } >"$run_dir/push-failure.md"
  record_push_state false
  exit "$status"
}

trap push_error ERR

if [[ "$AGENT_RESULT" != success ]] && ! have_implementation_diff; then
  phase="checking implementation diff"
  record_push_state false
  exit 0
fi

if [[ -s "$run_dir/stopped.md" ]]; then
  phase="checking stop marker"
  record_push_state false
  exit 0
fi

: "${TRUSTED_DEFAULT_SHA:?}"

# A completed runner summary takes precedence over failures in later workflow steps.
compute_agent_failed

actual_branch="$(git branch --show-current)"
phase="branch validation"
if [[ "$actual_branch" != "$branch" ]]; then
  printf 'Expected branch `%s`, but checked out `%s`; refusing to commit.\n' "$branch" "${actual_branch:-DETACHED HEAD}" >&2
  false
fi

phase="checking for a merged pull request"
merged_pr="$(gh pr list --repo "$GITHUB_REPOSITORY" --head "$branch" --state merged --json number --jq '.[0].number // empty')"
if [[ -n "$merged_pr" ]]; then
  mkdir -p "$run_dir"
  printf 'A pull request for `%s` is already merged (#%s); no commit or push was performed.\n' "$branch" "$merged_pr" >"$run_dir/stopped.md"
  record_push_state false
  exit 0
fi

phase="rendering pull request title"
render_pr_title "$run_dir/pr-title.txt"
pr_title="$(<"$run_dir/pr-title.txt")"

reject_generated_workflows() {
  local workflow_paths workflow_path
  workflow_paths="$(
    {
      git diff --name-only "$TRUSTED_DEFAULT_SHA" -- .github/workflows
      git ls-files --others --exclude-standard -- .github/workflows
    } | LC_ALL=C sort -u
  )"
  [[ -z "$workflow_paths" ]] && return 0

  mkdir -p "$run_dir"
  {
    printf 'Generated changes include GitHub Actions workflow files that are not published automatically:\n\n'
    while IFS= read -r workflow_path; do
      printf -- '- `%s`\n' "$workflow_path"
    done <<<"$workflow_paths"
    printf '\nNo commit or push was performed. Submit workflow changes through a manually reviewed pull request.\n'
  } >"$run_dir/stopped.md"
  record_push_state false
  exit 0
}

phase="preparing branch changes"
git config user.name "hiroya232"
git config user.email "42272538+hiroya232@users.noreply.github.com"
phase="configuring Git authentication"
gh auth setup-git
git reset --quiet -- .
phase="checking generated workflows"
reject_generated_workflows
# .agent-run と .agent-input は workflow が .git/info/exclude で無視させる。
# 無視済みディレクトリを除外 pathspec で名指しすると Git が
# 「ignored by .gitignore」として exit 1 を返すため、pathspec 除外は使わず index から外す。
# APM デプロイ成果物 (.claude/ 等) は consumer では追跡対象、aidd-template 自身では
# post-create.sh が .git/info/exclude で無視させる。どちらでも自動実装の diff には含めない。
git add -A
git reset --quiet -- .agent-run .agent-input
git reset --quiet -- .claude .codex .agents .mcp.json \
  .github/agents .github/instructions .github/prompts .github/hooks .github/skills
phase="collecting changed file categories"
sensitive_files="$run_dir/changed-sensitive.txt"
test_files="$run_dir/changed-tests.txt"
deleted_tests="$run_dir/deleted-tests.txt"
git diff --cached --name-only "$TRUSTED_DEFAULT_SHA" -- \
  package.json package-lock.json npm-shrinkwrap.json .npmrc apm.yml apm.lock.yaml \
  '.devcontainer/**' '.github/**' 'scripts/**' '.eslintrc*' 'eslint.config.*' '.prettierrc*' \
  'jest.config.*' 'vitest.config.*' 'tsconfig*.json' 'biome.json*' '.dockerignore' 'Dockerfile*' \
  '.claude/**' '.codex/**' '.agents/**' '.mcp.json' >"$sensitive_files" || true
git diff --cached --name-only "$TRUSTED_DEFAULT_SHA" -- \
  'test/**' 'tests/**' '**/__tests__/**' '*.test.*' '*.spec.*' '**/*.test.*' '**/*.spec.*' >"$test_files" || true
git diff --cached --name-only --diff-filter=D "$TRUSTED_DEFAULT_SHA" -- \
  'test/**' 'tests/**' '**/__tests__/**' '*.test.*' '*.spec.*' '**/*.test.*' '**/*.spec.*' >"$deleted_tests" || true
if git diff --cached --quiet; then
  phase="creating fallback commit"
  if [[ "$(git rev-parse HEAD)" != "$TRUSTED_DEFAULT_SHA" ]]; then
    git log -1 --format=%B >"$RUNNER_TEMP/agent-existing-commit-message.txt"
    strip_gate_failure_trailer \
      <"$RUNNER_TEMP/agent-existing-commit-message.txt" \
      >"$RUNNER_TEMP/agent-stripped-commit-message.txt"
    split_attribution_trailer body \
      <"$RUNNER_TEMP/agent-stripped-commit-message.txt" \
      >"$RUNNER_TEMP/agent-commit-message.txt"
    trailers="$(split_attribution_trailer trailers <"$RUNNER_TEMP/agent-stripped-commit-message.txt")"
    if [[ "$agent_failed" == true ]]; then
      render_gate_failure_trailer >>"$RUNNER_TEMP/agent-commit-message.txt"
    fi
    # Preserve attribution from Claude and all unrelated terminal trailers.
    trailers="$(printf 'subject\n\n%s\n' "$trailers" | git interpret-trailers --parse)"
    for required in 'Co-Authored-By: Codex <noreply@openai.com>' 'Generated-By: agent-implement'; do
      if ! grep -Fxq "$required" <<<"$trailers"; then
        trailers="${trailers:+$trailers$'\n'}$required"
      fi
    done
    printf '\n%s\n\n' "$trailers" >>"$RUNNER_TEMP/agent-commit-message.txt"
    identity='hiroya232 <42272538+hiroya232@users.noreply.github.com>'
    if ! cmp -s "$RUNNER_TEMP/agent-existing-commit-message.txt" "$RUNNER_TEMP/agent-commit-message.txt" ||
      [[ "$(git log -1 --format='%an <%ae>')" != "$identity" ]] ||
      [[ "$(git log -1 --format='%cn <%ce>')" != "$identity" ]]; then
      phase="normalizing attribution and gate result in existing commit message"
      git -c core.hooksPath=/dev/null commit --amend --reset-author --no-verify -F "$RUNNER_TEMP/agent-commit-message.txt"
    else
      printf 'No new changes to commit; the existing commit message already reflects the gate result.\n'
    fi
  else
    printf 'No new changes to commit; updating the existing branch without an empty commit.\n'
  fi
else
  phase="creating implementation commit"
  {
    printf '%s\n' "$pr_title"
    if [[ "$agent_failed" == true ]]; then
      render_gate_failure_trailer
    fi
    render_attribution_trailer
  } >"$RUNNER_TEMP/agent-commit-message.txt"
  git -c core.hooksPath=/dev/null commit --no-verify -F "$RUNNER_TEMP/agent-commit-message.txt"
fi
phase="pushing implementation branch"
git -c core.hooksPath=/dev/null push --no-verify --force-with-lease --set-upstream origin "HEAD:$branch"

trap - ERR
record_push_state true
