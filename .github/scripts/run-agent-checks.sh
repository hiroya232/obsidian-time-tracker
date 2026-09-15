#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
if [[ -n "${AGENT_CHECK_TARGET_ROOT:-}" ]]; then
  EXECUTION_ROOT="$AGENT_CHECK_TARGET_ROOT"
else
  EXECUTION_ROOT="$PWD"
fi

package_json="$EXECUTION_ROOT/package.json"
if [[ -n "${AGENT_CHECK_TARGET_ROOT:-}" ]]; then
  package_json="$CHECK_ROOT/package.json"
fi

declare -A available_npm_scripts=()
if [[ -f "$package_json" ]]; then
  while IFS= read -r script_name; do
    available_npm_scripts["$script_name"]=1
  done < <(jq -r '.scripts // {} | keys[]' "$package_json")
fi

run_optional_npm_script() {
  local name="$1"
  if [[ -n "${available_npm_scripts[$name]:-}" ]]; then
    echo "==> npm run $name"
    (cd "$EXECUTION_ROOT" && npm run "$name")
  else
    echo "==> $name: SKIP (no root package.json script)"
  fi
}

run_optional_npm_script lint
run_optional_npm_script test
run_optional_npm_script build

echo "==> repository checks"
if [[ -n "${AGENT_CHECK_TARGET_ROOT:-}" ]]; then
  fast_checks_script="$CHECK_ROOT/scripts/run-fast-checks.sh"
else
  fast_checks_script="${AGENT_FAST_CHECKS_SCRIPT:-scripts/run-fast-checks.sh}"
fi
if [[ -f "$fast_checks_script" ]]; then
  bash "$fast_checks_script"
else
  echo "==> repository checks: SKIP (no scripts/run-fast-checks.sh)"
fi

smoke_script="$CHECK_ROOT/scripts/run-agent-implement-smoke.sh"
if [[ -f "$smoke_script" ]]; then
  echo "==> agent automation smoke test"
  AGENT_RUNNER_SOURCE="$EXECUTION_ROOT/.github/scripts/agent-implement.sh" \
    AGENT_WORKFLOW_SOURCE="$EXECUTION_ROOT/.github/workflows/agent-implement.yml" \
    AGENT_PUBLISH_SOURCE="$EXECUTION_ROOT/.github/scripts/publish-agent-results.sh" \
    bash "$smoke_script"
fi
