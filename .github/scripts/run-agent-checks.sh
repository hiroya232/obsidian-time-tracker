#!/usr/bin/env bash
set -euo pipefail

EXECUTION_ROOT="$PWD"

package_json="$EXECUTION_ROOT/package.json"
package_lock="$EXECUTION_ROOT/package-lock.json"
pnpm_lock="$EXECUTION_ROOT/pnpm-lock.yaml"

declare -A available_npm_scripts=()
if [[ -f "$package_json" ]]; then
  while IFS= read -r script_name; do
    available_npm_scripts["$script_name"]=1
  done < <(jq -r '.scripts // {} | keys[]' "$package_json")
fi

# ロックファイルから使う package manager を決める。ロックファイルが無ければ npm 扱いで、依存はインストールしない。
package_manager="npm"
if [[ -f "$package_json" ]]; then
  if [[ -f "$package_lock" && -f "$pnpm_lock" ]]; then
    echo "==> error: package-lock.json と pnpm-lock.yaml が両方あり、npm と pnpm のどちらを使うか決められない。使わない方のロックファイルを削除すること" >&2
    exit 1
  elif [[ -f "$pnpm_lock" ]]; then
    package_manager="pnpm"
    if ! command -v pnpm >/dev/null 2>&1; then
      echo "==> error: pnpm-lock.yaml があるが pnpm が見つからない。mise.toml で pnpm を導入すること（package.json の packageManager は Corepack 経由で版を選ぶだけであり pnpm を導入しない）" >&2
      exit 1
    fi
    echo "==> pnpm install --frozen-lockfile"
    (cd "$EXECUTION_ROOT" && pnpm install --frozen-lockfile)
  elif [[ -f "$package_lock" ]]; then
    echo "==> npm ci"
    (cd "$EXECUTION_ROOT" && npm ci)
  fi
fi

run_optional_script() {
  local name="$1"
  if [[ -n "${available_npm_scripts[$name]:-}" ]]; then
    echo "==> $package_manager run $name"
    (cd "$EXECUTION_ROOT" && "$package_manager" run "$name")
  else
    echo "==> $name: SKIP (no root package.json script)"
  fi
}

run_optional_script lint
run_optional_script test
run_optional_script build

echo "==> repository checks"
fast_checks_script="$EXECUTION_ROOT/scripts/run-fast-checks.sh"
if [[ -f "$fast_checks_script" ]]; then
  bash "$fast_checks_script"
else
  echo "==> repository checks: SKIP (no scripts/run-fast-checks.sh)"
fi

echo "==> claude workflow checks"
bash "$EXECUTION_ROOT/.github/scripts/check-claude-workflow.sh"
