#!/usr/bin/env bash
set -euo pipefail

: "${GITHUB_WORKSPACE:?}"
: "${RUNNER_TEMP:?}"
: "${GITHUB_ENV:?}"

if [[ -z "$GITHUB_APM_PAT" ]]; then
  echo "::error::GitHub App installation token is unavailable; refusing to start the DevContainer." >&2
  exit 1
fi
devcontainer up --workspace-folder "$GITHUB_WORKSPACE" \
  --remote-env "APM_GIT_PROTOCOL=https" \
  --remote-env "GITHUB_APM_PAT=$GITHUB_APM_PAT" \
  --remote-env "GIT_TERMINAL_PROMPT=0" | tee "$RUNNER_TEMP/devcontainer-up.json"
agent_container_id="$(tail -n 1 "$RUNNER_TEMP/devcontainer-up.json" | jq -er .containerId)"
printf 'AGENT_CONTAINER_ID=%s\n' "$agent_container_id" >>"$GITHUB_ENV"
