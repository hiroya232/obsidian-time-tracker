#!/usr/bin/env bash
set -euo pipefail

: "${GH_TOKEN:?}"
: "${ISSUE_NUMBER:?}"
: "${DEFAULT_BRANCH:?}"
: "${GITHUB_REPOSITORY:?}"
: "${GITHUB_ENV:?}"
: "${GITHUB_OUTPUT:?}"

branch="agent/issue-$ISSUE_NUMBER"
gh auth setup-git
git config user.name "agent-implement[bot]"
git config user.email "agent-implement[bot]@users.noreply.github.com"
git restore --source=HEAD --staged --worktree -- .
git fetch origin "$DEFAULT_BRANCH"
trusted_default_sha="$(git rev-parse "origin/$DEFAULT_BRANCH")"
printf 'TRUSTED_DEFAULT_SHA=%s\n' "$trusted_default_sha" >>"$GITHUB_ENV"
printf 'trusted_default_sha=%s\n' "$trusted_default_sha" >>"$GITHUB_OUTPUT"
if git fetch origin "$branch"; then
  git checkout -B "$branch" "origin/$branch"
  git rebase "$trusted_default_sha"
else
  git checkout -B "$branch" "origin/$DEFAULT_BRANCH"
fi
git restore --source=HEAD --staged --worktree -- .
mkdir -p .agent-input
printf '.agent-input/\n.agent-run/\n' >>.git/info/exclude
gh api "repos/$GITHUB_REPOSITORY/issues/$ISSUE_NUMBER" \
  --jq '"Title: " + .title + "\n\n" + (.body // "")' >.agent-input/issue.md
