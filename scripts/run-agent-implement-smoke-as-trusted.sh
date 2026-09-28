#!/usr/bin/env bash
# trusted コピーから candidate を検査する起動経路だけを再現する。
# source override の解決結果は run-agent-implement-smoke.sh が検証する。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
tmpdir="$(mktemp -d)"
cleanup() { rm -rf "$tmpdir"; }
trap cleanup EXIT

git -C "$REPO_ROOT" archive HEAD | tar -x -C "$tmpdir"
AGENT_RUNNER_SOURCE="$REPO_ROOT/.github/scripts/agent-implement.sh" \
AGENT_PUBLISH_SOURCE="$REPO_ROOT/.github/scripts/publish-agent-results.sh" \
AGENT_PUBLISH_LIB_SOURCE="$REPO_ROOT/.github/scripts/agent-publish-lib.sh" \
AGENT_COMMIT_PUSH_SOURCE="$REPO_ROOT/.github/scripts/commit-and-push.sh" \
AGENT_WORKFLOW_SOURCE="$REPO_ROOT/.github/workflows/agent-implement.yml" \
AGENT_CHECK_TARGET_ROOT="$REPO_ROOT" \
  bash "$tmpdir/scripts/run-agent-implement-smoke.sh"
