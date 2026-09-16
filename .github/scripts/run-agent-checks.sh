#!/usr/bin/env bash
set -euo pipefail

EXECUTION_ROOT="$PWD"

package_json="$EXECUTION_ROOT/package.json"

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
fast_checks_script="$EXECUTION_ROOT/scripts/run-fast-checks.sh"
if [[ -f "$fast_checks_script" ]]; then
  bash "$fast_checks_script"
else
  echo "==> repository checks: SKIP (no scripts/run-fast-checks.sh)"
fi

smoke_script="$EXECUTION_ROOT/scripts/run-agent-implement-smoke.sh"
if [[ -f "$smoke_script" ]]; then
  echo "==> agent automation smoke test"
  bash "$smoke_script"
fi
