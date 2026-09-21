#!/usr/bin/env bash
set -euo pipefail

: "${GH_TOKEN:?}"
: "${ISSUE_NUMBER:?}"
: "${DEFAULT_BRANCH:?}"
: "${GITHUB_REPOSITORY:?}"
: "${GITHUB_ENV:?}"

branch="agent/issue-$ISSUE_NUMBER"
default_branch="$DEFAULT_BRANCH"
gh auth setup-git
git config user.name "agent-implement[bot]"
git config user.email "agent-implement[bot]@users.noreply.github.com"
git restore --source=HEAD --staged --worktree -- .
git fetch origin "$default_branch"
trusted_default_sha="$(git rev-parse "origin/$default_branch")"
printf 'TRUSTED_DEFAULT_SHA=%s\n' "$trusted_default_sha" >>"$GITHUB_ENV"
if git fetch origin "$branch"; then
  git checkout -B "$branch" "origin/$branch"
  git rebase "$trusted_default_sha"
else
  git checkout -B "$branch" "origin/$default_branch"
fi
git restore --source=HEAD --staged --worktree -- .
mkdir -p .agent-input
printf '.agent-input/\n.agent-run/\n' >>.git/info/exclude
gh api "repos/$GITHUB_REPOSITORY/issues/$ISSUE_NUMBER" \
  --jq '"Title: " + .title + "\n\n" + (.body // "")' >.agent-input/issue.md
