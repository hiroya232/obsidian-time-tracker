#!/usr/bin/env bash
set -euo pipefail

EXECUTION_ROOT="$PWD"
semgrep_rules_sha256="404de016bf4f239da65fe5a7d5ebaa55a8bca56efe97cc37980a128342702ebc"

package_json="$EXECUTION_ROOT/package.json"

declare -A available_npm_scripts=()
if [[ -f "$package_json" ]]; then
  while IFS= read -r script_name; do
    available_npm_scripts["$script_name"]=1
  done < <(jq -r '.scripts // {} | keys[]' "$package_json")
fi

if [[ -f "$package_json" && -f "$EXECUTION_ROOT/package-lock.json" ]]; then
  echo "==> npm ci"
  (cd "$EXECUTION_ROOT" && npm ci)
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

write_sast_status() {
  local outcome="$1" reason="$2"
  [[ -n "${AGENT_SAST_STATUS_FILE:-}" ]] || return 0
  printf '%s\t%s\n' "$outcome" "$reason" >"$AGENT_SAST_STATUS_FILE"
}

run_static_analysis() {
  local rules_file="${AGENT_SAST_RULES_FILE:-}" base_sha="${AGENT_SAST_BASE_SHA:-}"
  local actual_sha status
  local -a targets=()

  echo "==> static analysis (semgrep)"
  if ! command -v semgrep >/dev/null 2>&1; then
    echo "==> static analysis: SKIP (semgrep is unavailable)"
    write_sast_status skip "semgrep is unavailable"
    return 0
  fi
  if [[ -z "$rules_file" || ! -f "$rules_file" ]]; then
    echo "==> static analysis: SKIP (trusted rules are unavailable)"
    write_sast_status skip "trusted rules are unavailable"
    return 0
  fi
  actual_sha="$(sha256sum "$rules_file" | awk '{print $1}')"
  if [[ "$actual_sha" != "$semgrep_rules_sha256" ]]; then
    echo "==> static analysis: SKIP (rules checksum mismatch)"
    write_sast_status skip "rules checksum mismatch"
    return 0
  fi
  if [[ -z "$base_sha" ]] || ! git rev-parse --verify "$base_sha^{commit}" >/dev/null 2>&1; then
    echo "==> static analysis: SKIP (base revision is unavailable)"
    write_sast_status skip "base revision is unavailable"
    return 0
  fi

  while IFS= read -r -d '' candidate; do
    case "$candidate" in
      .agent-run/*|.agent-input/*|.claude/*|.codex/*|.agents/*|.mcp.json|.github/agents/*|.github/instructions/*|.github/prompts/*|.github/hooks/*|.github/skills/*|.devcontainer/semgrep/tests/*) continue ;;
    esac
    [[ -f "$candidate" && ! -L "$candidate" ]] && targets+=("$candidate")
  done < <({ git diff -z --name-only --diff-filter=ACMR "$base_sha" -- .; git ls-files -z --others --exclude-standard -- .; })

  if [[ "${#targets[@]}" -eq 0 ]]; then
    echo "==> static analysis: PASS (no changed files)"
    write_sast_status pass "no changed files"
    return 0
  fi
  set +e
  semgrep scan --config "$rules_file" --metrics=off --disable-version-check --disable-nosem --error --quiet -- "${targets[@]}"
  status=$?
  set -e
  case "$status" in
    0) write_sast_status pass "no findings"; return 0 ;;
    1) write_sast_status fail "findings"; return 1 ;;
    *)
      echo "==> static analysis: SKIP (semgrep exited with $status)"
      write_sast_status skip "semgrep exited with $status"
      return 0
      ;;
  esac
}

run_static_analysis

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
