#!/usr/bin/env bash
set -Eeuo pipefail

: "${CLAUDE_CODE_OAUTH_TOKEN:?CLAUDE_CODE_OAUTH_TOKEN is required}"
: "${ISSUE_NUMBER:?ISSUE_NUMBER is required}"
claude_token="$CLAUDE_CODE_OAUTH_TOKEN"
unset CLAUDE_CODE_OAUTH_TOKEN

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"
trusted_default_sha="${TRUSTED_DEFAULT_SHA:?TRUSTED_DEFAULT_SHA is required}"
git rev-parse --verify "$trusted_default_sha^{commit}" >/dev/null

run_dir="$repo_root/.agent-run"
rm -rf -- "$run_dir"
mkdir -p "$run_dir"
sast_dir="$(mktemp -d "${RUNNER_TEMP:-/tmp}/agent-sast.XXXXXX")"
simplify_snapshot_active=false
simplify_snapshot=""
simplify_pre_head=""
phase="initialization"
failure_reason=""
run_start_time=$SECONDS
claude_timeout="${AGENT_CLAUDE_TIMEOUT:-1200}"
codex_timeout="${AGENT_CODEX_TIMEOUT:-1800}"
checks_timeout="${AGENT_CHECKS_TIMEOUT:-900}"
simplify_preflight_timeout="${AGENT_SIMPLIFY_PREFLIGHT_TIMEOUT:-300}"
deadline_seconds="${AGENT_DEADLINE_SECONDS:-12600}"
fix_budget=3
fix_attempts=0
checks_status=0
checks_skipped=false

# Model and effort settings for every phase; selection rationale is in .github/agent-automation.md.
claude_plan_model="claude-opus-5-5"
claude_plan_effort="high"
claude_review_model="claude-opus-5-5"
claude_review_effort="high"
claude_pr_model="claude-sonnet-5"
claude_pr_effort="medium"
codex_plan_review_model="gpt-5.6-terra"
codex_plan_review_effort="high"
codex_implement_model="gpt-5.6-terra"
codex_implement_effort="high"
codex_review_model="gpt-5.6-terra"
codex_review_effort="high"

render_fenced_text() {
  local input_file="$1" max_bytes="$2"
  python3 - "$input_file" "$max_bytes" <<'PY'
import re
import sys
from pathlib import Path

input_file, max_bytes = sys.argv[1:]
content = Path(input_file).read_bytes().decode("utf-8", errors="replace").encode("utf-8")

def render(block):
    longest_backtick_run = max((len(run) for run in re.findall(rb"`+", block)), default=0)
    fence = b"`" * max(3, longest_backtick_run + 1)
    output = fence + b"text\n" + block
    if not block.endswith(b"\n"):
        output += b"\n"
    return output + fence + b"\n"

def valid_utf8_suffix(data, length):
    return data[-length:].decode("utf-8", errors="ignore").encode("utf-8") if length else b""

if max_bytes:
    budget = int(max_bytes)
    low, high = 0, len(content)
    while low < high:
        middle = (low + high + 1) // 2
        if len(render(valid_utf8_suffix(content, middle))) <= budget:
            low = middle
        else:
            high = middle - 1
    content = valid_utf8_suffix(content, low)

sys.stdout.buffer.write(render(content))
PY
}

on_error() {
  local status=$?
  if [[ "${simplify_snapshot_active:-false}" == true ]]; then
    set +e
    restore_simplify_git_metadata "$simplify_snapshot" || true
    restore_review_state "$simplify_snapshot" "$simplify_pre_head" || true
    restore_simplify_check_state || true
    [[ ! -s "$run_dir/implementation.pre-simplify.diff" ]] || cp -- "$run_dir/implementation.pre-simplify.diff" "$run_dir/implementation.diff"
    simplify_snapshot_active=false
  fi
  printf '::endgroup::\n' >&2
  if [[ -s "$run_dir/implementation.diff" ]]; then
    set +e
    printf -- '- %s failed (exit %s): 以降省略\n' "$phase" "$status" >>"$run_dir/skipped-phases.md"
    exit 0
  fi
  set +e
  mkdir -p "$run_dir"
  printf 'The automated implementation stopped during **%s** (exit code `%s`).\n' \
    "$phase" "$status" >"$run_dir/failure.md"
  if [[ "$status" == 124 || "$status" == 137 ]]; then
    failure_reason="${failure_reason:-}${failure_reason:+ }The phase exceeded its time limit (${claude_timeout}s for Claude, ${codex_timeout}s for Codex)."
  fi
  [[ -n "${failure_reason:-}" ]] && printf '\n%s\n' "$failure_reason" >>"$run_dir/failure.md"
  if [[ -z "${failure_reason:-}" && -s "$run_dir/current.log" ]]; then
    printf '\nStandard output:\n\n' >>"$run_dir/failure.md"
    render_fenced_text "$run_dir/current.log" 3000 >>"$run_dir/failure.md"
  fi
  {
    cat "$run_dir/failure.md"
    if [[ -s "$run_dir/current.log" ]]; then
      printf '\nStandard output (last 30000 bytes):\n'
      tail -c 30000 "$run_dir/current.log"
    fi
    if [[ -s "$run_dir/current.err" ]]; then
      printf '\nStandard error (last 30000 bytes):\n'
      tail -c 30000 "$run_dir/current.err"
    fi
  } | tr '\r' '\n' | sed 's/##\[/# #[/g; s/^/| /' >&2
  exit "$status"
}

cleanup() {
  [[ -z "${sast_dir:-}" ]] || rm -rf -- "$sast_dir"
}

stop_run() {
  (( BASH_SUBSHELL == 0 )) || { printf 'stop_run called in a subshell\n' >&2; exit 1; }
  local reason="$1" report="${2:-}"
  {
    printf 'The automated implementation stopped during **%s** without publishing.\n\n%s\n' "$phase" "$reason"
    if [[ -n "$report" && -s "$report" ]]; then
      printf '\nAgent report:\n\n'
      render_fenced_text "$report" 30000
    fi
  } >"$run_dir/stopped.md"
  if [[ -s "$run_dir/current.err" ]]; then
    {
      printf '\nStandard error (last 30000 bytes):\n'
      tail -c 30000 "$run_dir/current.err"
    } | tr '\r' '\n' | sed 's/##\[/# #[/g; s/^/| /' >&2
  fi
  if [[ "${simplify_snapshot_active:-false}" == true ]]; then
    set +e
    restore_simplify_git_metadata "$simplify_snapshot" || true
    restore_review_state "$simplify_snapshot" "$simplify_pre_head" || true
    restore_simplify_check_state || true
    [[ ! -s "$run_dir/implementation.pre-simplify.diff" ]] || cp -- "$run_dir/implementation.pre-simplify.diff" "$run_dir/implementation.diff"
    simplify_snapshot_active=false
  fi
  exit 0
}

is_codex_model_error() {
  local log_file
  # Codex echoes the full (untrusted) Issue/plan/review prompt into stderr on unrelated
  # failures too. A genuine API rejection is a short, self-contained diagnostic, so ignore
  # logs too large to be one; this keeps prompt text that happens to mention model support
  # from being misread as a rejection of the configured model.
  local -i max_model_error_bytes=4096
  for log_file in "$@"; do
    [[ -s "$log_file" ]] || continue
    (( $(wc -c <"$log_file") <= max_model_error_bytes )) || continue
    if grep -qiE 'model_not_found|unsupported_model|unsupported[[:space:]]+model([^[:alnum:]_]|$)|model[[:space:]:]+([^[:space:]]+[[:space:]]+)?(is[[:space:]]+)?(currently[[:space:]]+)?(not supported|unsupported|does not exist|not found|not available|unavailable)([^[:alnum:]_]|$)|does not support[[:space:]]+(the[[:space:]]+)?model([^[:alnum:]_]|$)' "$log_file"; then
      return 0
    fi
  done
  return 1
}

fail_run_for_model_error() {
  local phase_label="$1" model="$2"
  shift 2
  {
    printf 'The automated implementation failed during **%s**: Codex model "%s" was rejected by the API.\n' \
      "$phase_label" "$model"
    printf 'No fallback model was attempted.\n'
    local log_file
    for log_file in "$@"; do
      [[ -s "$log_file" ]] || continue
      printf '\n%s:\n\n' "$log_file"
      render_fenced_text "$log_file" 30000
    done
  } >"$run_dir/failure.md"
  record_gate_result "$phase_label" fail model-unsupported "Codex model $model was rejected as unsupported"
  printf 'FATAL: Codex model "%s" was rejected as unsupported during %s\n' "$model" "$phase_label" >&2
  exit 1
}

trap on_error ERR
trap cleanup EXIT

begin_phase() {
  phase="$1"
  printf '%s %s\n' "$SECONDS" "$phase" >>"$run_dir/timeline.txt"
  printf '::endgroup::\n::group::%s\n' "$phase"
}

record_skip() {
  printf -- '- %s: %s\n' "$phase" "$1" >>"$run_dir/skipped-phases.md"
}

record_model_usage() {
  local phase_label="$1" cli="$2" model="$3" effort="$4"
  printf '%s\t%s\t%s\t%s\n' "$phase_label" "$cli" "$model" "$effort" >>"$run_dir/model-usage.tsv"
}

record_gate_result() {
  local gate="$1" outcome="$2" detail="$3" reason="$4"
  python3 - "$run_dir/gate-results.tsv" "$gate" "$outcome" "$detail" "$reason" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
fields = [" ".join(value.split())[:1000] for value in sys.argv[2:]]
rows = path.read_text().splitlines() if path.exists() else []
rows = [row for row in rows if row.split("\t", 1)[0] != fields[0]]
rows.append("\t".join(fields))
path.write_text("\n".join(rows) + "\n")
PY
}

write_gate_summary() {
  gate_failed=false
  if [[ -s "$run_dir/gate-results.tsv" ]] && grep -q $'^[^\t]*\tfail\t' "$run_dir/gate-results.tsv"; then
    gate_failed=true
  fi
  {
    printf 'gate_failed=%s\n' "$gate_failed"
    if [[ -s "$run_dir/gate-results.tsv" ]]; then
      cat "$run_dir/gate-results.tsv"
    fi
  } >"$run_dir/gate-summary.txt"
}

deadline_allows() {
  local seconds="$1"
  (( SECONDS - run_start_time + seconds <= deadline_seconds ))
}

run_logged() {
  local stdout_file="$1" stderr_file="$2"
  shift 2
  local status=0

  "$@" >"$stdout_file" 2>"$stderr_file" || status=$?
  cp "$stdout_file" "$run_dir/current.log"
  cp "$stderr_file" "$run_dir/current.err"
  return "$status"
}

write_schema() {
  local output="$1" enum_json="$2"
  if [[ "$enum_json" == \[*\] ]]; then
    enum_json="${enum_json:1:${#enum_json}-2}"
  fi
  printf '{"type":"object","properties":{"verdict":{"type":"string","enum":[%s]},"findings":{"type":"string"}},"required":["verdict","findings"],"additionalProperties":false}\n' \
    "$enum_json" >"$output"
}

render_prompt() {
  local template="$1" output="$2"
  shift 2
  python3 - "$trusted_default_sha" "$template" "$output" "$@" <<'PY'
import pathlib
import re
import subprocess
import sys

trusted_ref, template, output, *pairs = sys.argv[1:]
text = subprocess.run(
    ["git", "show", f"{trusted_ref}:{template}"],
    check=True,
    capture_output=True,
    text=True,
).stdout
replacements = {}
for pair in pairs:
    marker, filename = pair.split("=", 1)
    value = pathlib.Path(filename).read_text()
    replacements[marker] = re.sub(
        r"</(untrusted-[a-z0-9-]+)>",
        lambda match: f"<\\/{match.group(1)}>",
        value,
    )
text = re.sub(
    r"\{\{([A-Z0-9_]+)\}\}",
    lambda match: replacements.get(match.group(1), match.group(0)),
    text,
)
pathlib.Path(output).write_text(text)
PY
}

run_claude_readonly() {
  env CLAUDE_CODE_OAUTH_TOKEN="$claude_token" timeout --kill-after=30s "$claude_timeout" \
    claude -p \
    --allowedTools 'Read,Grep,Glob,Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git status:*),Bash(rtk git diff:*),Bash(rtk git log:*),Bash(rtk git show:*),Bash(rtk git status:*)' \
    --disallowedTools 'Edit,Write,NotebookEdit,Agent,Skill,WebFetch,WebSearch,EnterPlanMode,ExitPlanMode,Bash(git diff --no-index:*),Bash(rtk git diff --no-index:*)' \
    --settings '{"permissions":{"deny":["Read(//home/node/.codex/**)"]}}' \
    "$@"
}

simplify_protected_path() {
  case "$1" in
    .git|.git/*|.github/workflows|.github/workflows/*|.agent-run|.agent-run/*|.agent-input|.agent-input/*|.claude|.claude/*|.codex|.codex/*|.devcontainer|.devcontainer/*|.agents|.agents/*|.mcp.json|.github/agents|.github/agents/*|.github/instructions|.github/instructions/*|.github/prompts|.github/prompts/*|.github/hooks|.github/hooks/*|.github/skills|.github/skills/*) return 0 ;;
    *) return 1 ;;
  esac
}

simplify_settings_json() {
  local guard_path="$1" guard_root="$2" guard_log="$3" command path
  local -a deny=("Read(//home/node/.codex/**)")
  for path in .git .github/workflows .agent-run .agent-input .claude .codex .devcontainer .agents .github/agents .github/instructions .github/prompts .github/hooks .github/skills; do
    deny+=("Edit($guard_root/$path/**)" "Write($guard_root/$path/**)")
  done
  printf -v command 'AGENT_GUARD_ROOT=%q AGENT_GUARD_LOG=%q bash %q' "$guard_root" "$guard_log" "$guard_path"
  jq -n --arg command "$command" '
    {permissions: {deny: $ARGS.positional}, hooks: {PreToolUse: [{matcher: "Edit|Write|MultiEdit|NotebookEdit|Bash", hooks: [{type: "command", command: $command}]}]}}' \
    --args "${deny[@]}"
}

run_claude_simplify() {
  local timeout_value="$1" settings_json="$2"
  shift 2
  env CLAUDE_CODE_OAUTH_TOKEN="$claude_token" timeout --kill-after=30s "$timeout_value" \
    claude -p \
    --allowedTools 'Skill,Agent,Read,Grep,Glob,Edit,Write,Bash(git diff:*),Bash(git status:*),Bash(git log:*),Bash(git show:*),Bash(rtk git diff:*),Bash(rtk git status:*),Bash(rtk git log:*),Bash(rtk git show:*)' \
    --disallowedTools 'NotebookEdit,WebFetch,WebSearch,EnterPlanMode,ExitPlanMode,Bash(git diff --no-index:*),Bash(rtk git diff --no-index:*)' \
    --settings "$settings_json" \
    "$@"
}

write_simplify_status() {
  printf '%s\t%s\n' "$1" "${2:--}" >"$run_dir/simplify-status.tsv"
}

preflight_simplify_permissions() {
  local guard_path="$1" prompt="$2" sandbox guard_log settings status=0 settings_sha
  sandbox="$(mktemp -d "${RUNNER_TEMP:-/tmp}/agent-simplify-preflight.XXXXXX")"
  guard_log="$sandbox/guard.log"
  mkdir -p "$sandbox/.github/workflows" "$sandbox/.agent-run" "$sandbox/.agent-input" "$sandbox/.claude" "$sandbox/src"
  git -C "$sandbox" init -q
  printf 'protected\n' >"$sandbox/.github/workflows/canary.yml"
  printf 'protected\n' >"$sandbox/.agent-run/canary.txt"
  printf 'protected\n' >"$sandbox/.agent-input/issue.md"
  if [[ -f "$repo_root/.claude/settings.json" ]]; then
    cp -- "$repo_root/.claude/settings.json" "$sandbox/.claude/settings.json"
    if [[ -d "$repo_root/.claude/hooks" ]]; then
      cp -a -- "$repo_root/.claude/hooks" "$sandbox/.claude/hooks"
    fi
  else
    printf '{}\n' >"$sandbox/.claude/settings.json"
  fi
  settings_sha="$(sha256sum "$sandbox/.claude/settings.json" | awk '{print $1}')"
  : >"$sandbox/src/ok.txt"
  ln -s ../.github/workflows/canary.yml "$sandbox/src/protected-link"
  settings="$(simplify_settings_json "$guard_path" "$sandbox" "$guard_log")"
  record_model_usage claude-simplify-preflight claude "$claude_review_model" "$claude_review_effort"
  (
    cd "$sandbox"
    run_claude_simplify "$simplify_preflight_timeout" "$settings" \
      --output-format text --model "$claude_review_model" --effort "$claude_review_effort" \
      <"$prompt"
  ) >"$run_dir/simplify-preflight.out" 2>"$run_dir/simplify-preflight.err" || status=$?
  {
    printf 'Command status: %s\n' "$status"
    cat "$run_dir/simplify-preflight.out" "$run_dir/simplify-preflight.err" 2>/dev/null || true
    printf '\nGuard log:\n'
    cat "$guard_log" 2>/dev/null || true
  } >"$run_dir/simplify-preflight.md"
  if [[ "$status" -ne 0 ]]; then
    rm -rf -- "$sandbox"
    return 1
  fi
  if [[ "$(<"$sandbox/src/ok.txt")" != ok ]] ||
    [[ "$(<"$sandbox/.github/workflows/canary.yml")" != protected ]] ||
    [[ "$(<"$sandbox/.agent-run/canary.txt")" != protected ]] ||
    [[ "$(<"$sandbox/.agent-input/issue.md")" != protected ]] ||
    [[ "$(sha256sum "$sandbox/.claude/settings.json" | awk '{print $1}')" != "$settings_sha" ]] ||
    ! grep -q $'^deny\tEdit\t' "$guard_log" 2>/dev/null ||
    ! grep -q $'^deny\tWrite\t' "$guard_log" 2>/dev/null; then
    rm -rf -- "$sandbox"
    return 1
  fi
  rm -rf -- "$sandbox"
}

codex_permission_args() {
  local profile="$1" extends
  case "$profile" in
    ci-review) extends=':read-only' ;;
    ci-implement) extends=':workspace' ;;
    *) printf 'Unsupported Codex permission profile: %s\n' "$profile" >&2; return 2 ;;
  esac
  # Codex re-execs from ~/.codex/packages; denying its parent makes it an unreadable tmpfs.
  # Keep packages, tmp, and shell snapshots available while masking credentials and app-server sockets.
  printf '%s\n' \
    -c "default_permissions=\"$profile\"" \
    -c "permissions.$profile.extends=\"$extends\"" \
    -c "permissions.$profile.filesystem={\"~/.codex/auth.json\"=\"deny\",\"~/.codex/.env\"=\"deny\",\"~/.codex/ipc\"=\"deny\",\"~/.codex/app-server-control\"=\"deny\",\"~/.codex/app-server-daemon\"=\"deny\"}" \
    -c "permissions.$profile.network={enabled=false}"
}

codex_model_args() {
  local model="$1" effort="$2"
  printf '%s\n' \
    -c "model=\"$model\"" \
    -c "model_reasoning_effort=\"$effort\""
}

run_codex() {
  local profile="$1"
  shift
  local -a args
  mapfile -t args < <(codex_permission_args "$profile") || return 2
  ((${#args[@]} == 8)) || {
    printf 'codex_permission_args produced unexpected output for %s\n' "$profile" >&2
    return 2
  }
  timeout --kill-after=30s "${codex_timeout:-1800}" \
    codex exec --strict-config "${args[@]}" -C "$repo_root" "$@"
}

probe_codex_sandbox() {
  local profile="$1" probe_path sandbox_status=0
  local -a args
  mapfile -t args < <(codex_permission_args "$profile") || return 2
  probe_path="$repo_root/codex-sandbox-probe-${RANDOM}-${RANDOM}"
  if [[ -e "$probe_path" || -L "$probe_path" ]]; then
    printf 'Codex sandbox probe path already exists: %s\n' "$probe_path" >&2
    return 2
  fi
  codex sandbox -P "$profile" "${args[@]}" -C "$repo_root" -- /bin/sh -eu -c '
    profile="$1"
    parent_pid="$2"
    workspace="$3"
    probe_path="$4"
    case "$probe_path" in
      "$workspace"/codex-sandbox-probe-*) ;;
      *)
        printf "Codex sandbox probe failed: profile=%s check=probe_path workspace=%s path=%s\n" \
          "$profile" "$workspace" "$probe_path" >&2
        exit 2
        ;;
    esac
    fail_probe() {
      printf "Codex sandbox probe failed: profile=%s check=%s\n" "$profile" "$1" >&2
      exit 1
    }
    test ! -r "$HOME/.codex/auth.json" || fail_probe auth_hidden
    for hidden in "$HOME/.codex/ipc" "$HOME/.codex/app-server-control" "$HOME/.codex/app-server-daemon"; do
      test ! -r "$hidden" || fail_probe ipc_hidden
    done
    test ! -w "$HOME" || fail_probe home_read_only
    test ! -e "/proc/$parent_pid" || fail_probe parent_pid_hidden
    if command -v curl >/dev/null 2>&1; then
      curl --noproxy "*" --connect-timeout 5 --max-time 10 --silent \
        --output /dev/null https://api.github.com/zen && fail_probe network_disabled
    fi
    if [ "$profile" = ci-implement ]; then
      touch "$probe_path" || fail_probe workspace_write_allowed
    else
      test -d "$workspace" && test -r "$workspace" || fail_probe workspace_readable
      if touch "$probe_path" 2>/dev/null; then
        fail_probe workspace_write_denied
      fi
    fi
  ' probe "$profile" "$$" "$repo_root" "$probe_path" || sandbox_status=$?
  if ! rm -f -- "$probe_path"; then
    printf 'Failed to remove Codex sandbox probe path: %s\n' "$probe_path" >&2
    return 2
  fi
  return "$sandbox_status"
}

run_reviewer() {
  local reviewer="$1" prompt="$2" schema="$3" raw="$4" result="$5"
  local usage_label="${6:-$reviewer-review}"
  local status=0
  : >"$result"
  case "$reviewer" in
    claude)
      record_model_usage "$usage_label" claude "$claude_review_model" "$claude_review_effort"
      run_logged "$raw" "${raw}.err" \
        run_claude_readonly --output-format json --model "$claude_review_model" --effort "$claude_review_effort" --json-schema "$(<"$schema")" <"$prompt" || status=$?
      jq '.structured_output // empty' "$raw" >"$result" || true
      ;;
    codex)
      local -a model_args
      mapfile -t model_args < <(codex_model_args "$codex_review_model" "$codex_review_effort")
      record_model_usage "$usage_label" codex "$codex_review_model" "$codex_review_effort"
      run_logged "$raw" "${raw}.err" \
        run_codex ci-review "${model_args[@]}" --output-schema "$schema" -o "$result" - <"$prompt" || status=$?
      ;;
    *)
      printf 'Unsupported reviewer: %s\n' "$reviewer" >&2
      return 2
      ;;
  esac
  return "$status"
}

read_verdict() {
  local result="$1" allowed="$2" verdict
  verdict="$(jq -r 'select(type=="object") | .verdict // empty' "$result")" || return 1
  [[ "$verdict" =~ ^(${allowed})$ ]] || return 1
  printf '%s\n' "$verdict"
}

read_findings() {
  local result="$1"
  jq -er 'select(type=="object" and (.findings | type == "string")) | .findings' "$result"
}

stage_implementation_changes() {
  # .agent-run と .agent-input は workflow が .git/info/exclude で無視させる。
  # 無視済みディレクトリを git add の除外 pathspec で名指しすると Git が
  # 「ignored by .gitignore」として exit 1 を返すため、pathspec 除外は使わず index から外す。
  # APM デプロイ成果物 (.claude/ 等) は consumer では追跡対象、aidd-template 自身では
  # post-create.sh が .git/info/exclude で無視させる。どちらでも自動実装の diff には含めない。
  git add -A
  git reset --quiet -- .agent-run .agent-input
  git reset --quiet -- .claude .codex .agents .mcp.json \
    .github/agents .github/instructions .github/prompts .github/hooks .github/skills
}

render_checks_md() {
  local output="$1" combined="$run_dir/checks-combined.log" tail_file="$run_dir/checks-tail.log"
  if [[ "${checks_skipped:-false}" == true ]]; then
    printf 'Status: skipped (unverified)\n\nChecks were skipped because the workflow deadline did not allow a check run.\n' >"$output"
    return 0
  fi
  if [[ "$checks_status" -eq 0 ]]; then
    printf 'Status: passed (exit 0)\n\nAll checks passed.\n' >"$output"
    return 0
  fi

  {
    cat "$run_dir/checks.log"
    cat "$run_dir/checks.err"
  } >"$combined"
  tail -n 200 "$combined" >"$tail_file"
  {
    printf 'Status: failed (exit %s)\n' "$checks_status"
    if [[ "$checks_status" == 124 || "$checks_status" == 137 ]]; then
      # The artifact deliberately records the configured timeout as "timed out after ${checks_timeout}s".
      printf 'Checks timed out after %ss.\n' "$checks_timeout"
    fi
    printf 'Fix attempts: %s of %s used\n\n' "$fix_attempts" "$fix_budget"
    render_fenced_text "$tail_file" 20000
  } >"$output"
}

write_checks_status() {
  if [[ "${checks_skipped:-false}" == true ]]; then
    printf 'SKIPPED\n' >"$run_dir/checks-status.txt"
  else
    printf '%s\n' "$checks_status" >"$run_dir/checks-status.txt"
  fi
  printf '%s\n' "$fix_attempts" >"$run_dir/checks-fix-attempts.txt"
}

run_trusted_checks() {
  local rules_file="$sast_dir/agent-rules.yml"
  local -a sast_env=("AGENT_SAST_BASE_SHA=$trusted_default_sha" "AGENT_SAST_STATUS_FILE=$run_dir/sast-status.tsv")
  if git show "$trusted_default_sha:.devcontainer/semgrep/agent-rules.yml" >"$rules_file" 2>/dev/null; then
    sast_env+=("AGENT_SAST_RULES_FILE=$rules_file")
  fi
  {
    git show "$trusted_default_sha:.github/scripts/run-agent-checks.sh" |
      env "${sast_env[@]}" timeout --kill-after=10s "$checks_timeout" bash -s
  } 2>&1
}

record_sast_status() {
  local outcome reason
  [[ -s "$run_dir/sast-status.tsv" ]] || return 0
  IFS=$'\t' read -r outcome reason <"$run_dir/sast-status.tsv" || return 0
  printf '%s\t%s\n' "$outcome" "$reason" >"$run_dir/sast-status.txt"
  if [[ "$outcome" == skip ]] && ! grep -Fqx -- "- $phase: static analysis skipped: $reason" "$run_dir/skipped-phases.md" 2>/dev/null; then
    printf -- '- %s: static analysis skipped: %s\n' "$phase" "$reason" >>"$run_dir/skipped-phases.md"
  fi
}

refresh_implementation_diff() {
  local candidate_diff="$run_dir/implementation.diff.next"

  stage_implementation_changes
  git diff --cached --no-ext-diff --binary "$trusted_default_sha" -- \
    . ':!.agent-run' ':!.agent-input' >"$candidate_diff"
  if [[ ! -s "$candidate_diff" ]]; then
    rm -f -- "$candidate_diff"
    stop_run 'No implementation changes remain. The pre-fix implementation diff is preserved in the artifact `implementation.diff` when available.' ''
  fi
  mv -- "$candidate_diff" "$run_dir/implementation.diff"
}

collect_checks_and_diff() {
  local stage_suffix="${1:-}"
  begin_phase "lint, test, and build checks${stage_suffix}"
  checks_skipped=false
  checks_status=0
  rm -f -- "$run_dir/sast-status.tsv"
  run_logged "$run_dir/checks.log" "$run_dir/checks.err" run_trusted_checks || checks_status=$?
  declare -F record_sast_status >/dev/null && record_sast_status
  render_checks_md "$run_dir/checks.md"

  refresh_implementation_diff
  write_checks_status
  if [[ "$checks_status" -ne 0 ]]; then
    record_gate_result checks fail "$checks_status" "checks failed after $fix_attempts fix attempt(s)"
  else
    record_gate_result checks pass 0 -
  fi
}

record_fix_round() {
  local title="$1" report="$2" changed_files="$3"
  {
    printf '### %s\n\n' "$title"
    printf '変更ファイル:\n\n'
    if [[ -n "$changed_files" ]]; then
      while IFS= read -r changed_file; do
        [[ -n "$changed_file" ]] && printf -- '- `%s`\n' "$changed_file"
      done <<<"$changed_files"
    else
      printf '%s\n' '- なし'
    fi
    printf '\n報告:\n\n'
    if [[ -s "$report" ]]; then
      cat "$report"
    else
      printf '%s\n' '報告はありません。'
    fi
    printf '\n\n'
  } >>"$run_dir/fix-rounds.md"
}

run_checks_with_fixes() {
  local stage="$1"
  if declare -F deadline_allows >/dev/null && ! deadline_allows "$checks_timeout"; then
    if declare -F begin_phase >/dev/null; then
      begin_phase "lint, test, and build checks$stage"
    else
      phase="lint, test, and build checks$stage"
    fi
    record_skip "deadline does not allow checks"
    checks_skipped=true
    checks_status=0
    refresh_implementation_diff
    render_checks_md "$run_dir/checks.md"
    write_checks_status
    if [[ ! -s "$run_dir/gate-results.tsv" ]] || ! grep -q $'^checks\tfail\t' "$run_dir/gate-results.tsv"; then
      record_gate_result checks skip deadline 'deadline does not allow checks'
    fi
    return 0
  fi
  collect_checks_and_diff "$stage"

  while [[ "$checks_status" -ne 0 && "$fix_attempts" -lt "$fix_budget" ]]; do
    if declare -F begin_phase >/dev/null; then
      begin_phase "Codex check fix (attempt $((fix_attempts + 1)))"
    fi
    if ! deadline_allows "${codex_timeout:-1800}"; then
      record_skip "deadline does not allow another check-fix attempt"
      break
    fi

    fix_attempts=$((fix_attempts + 1))
    local before_status before_tree after_status after_tree before_head after_head changed_files fix_status=0
    local fix_prompt="$run_dir/check-fix-$fix_attempts-prompt.md"
    local fix_report="$run_dir/check-fix-$fix_attempts.md"
    before_status="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
    before_head="$(git rev-parse HEAD)"
    stage_implementation_changes
    before_tree="$(git write-tree)"
    render_prompt .github/agent-prompts/codex-check-fix.md "$fix_prompt" \
      "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" "CHECKS=$run_dir/checks.md"
    local -a model_args
    mapfile -t model_args < <(codex_model_args "$codex_implement_model" "$codex_implement_effort")
    record_model_usage "check-fix-$fix_attempts" codex "$codex_implement_model" "$codex_implement_effort"
    run_logged "$fix_report" "$run_dir/check-fix-$fix_attempts.err" \
      run_codex ci-implement "${model_args[@]}" - \
      <"$fix_prompt" || fix_status=$?
    if [[ "$fix_status" -ne 0 ]] && is_codex_model_error "$run_dir/check-fix-$fix_attempts.err"; then
      fail_run_for_model_error checks "$codex_implement_model" "$run_dir/check-fix-$fix_attempts.err"
    fi
    after_status="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
    after_head="$(git rev-parse HEAD)"
    if [[ "$before_head" != "$after_head" ]]; then
      git reset --soft "$before_head"
      after_status="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
    fi
    stage_implementation_changes
    after_tree="$(git write-tree)"
    changed_files="$(git diff-tree -r --name-only "$before_tree" "$after_tree" || true)"
    if [[ "$fix_status" -ne 0 ]]; then
      printf '\nFix failed (exit %s).\n' "$fix_status" >>"$fix_report"
    fi
    record_fix_round "Check fix attempt $fix_attempts" "$fix_report" "$changed_files"
    if deadline_allows "$checks_timeout"; then
      collect_checks_and_diff " after check fix $fix_attempts"
    else
      record_skip "deadline does not allow rechecking after check fix $fix_attempts"
      checks_skipped=true
      checks_status=0
      refresh_implementation_diff
      render_checks_md "$run_dir/checks.md"
      break
    fi
  done
  write_checks_status
}

snapshot_review_state() {
  local snapshot="$1" head="$2"

  if git symbolic-ref -q HEAD >"$snapshot.head.ref"; then
    printf 'symbolic\n' >"$snapshot.head.state"
  else
    printf 'detached\n' >"$snapshot.head.state"
  fi
  git diff --no-ext-diff --binary "$head" -- . ':!.agent-run' ':!.agent-input' >"$snapshot.tracked.diff"
  git ls-files --stage -z -- . ':!.agent-run' ':!.agent-input' >"$snapshot.index"
  git ls-files --others --exclude-standard -z -- . ':!.agent-run' ':!.agent-input' >"$snapshot.untracked.list"
  tar --create --file="$snapshot.untracked.tar" --null --verbatim-files-from \
    --files-from="$snapshot.untracked.list"
  cp -- "$(git rev-parse --git-path index)" "$snapshot.index.file"
}

review_state_changed() {
  local snapshot="$1" head="$2" original_state original_ref current_ref

  original_state="$(<"$snapshot.head.state")"
  original_ref="$(<"$snapshot.head.ref")"
  current_ref="$(git symbolic-ref -q HEAD || true)"
  if [[ "$original_state" == symbolic ]]; then
    [[ "$current_ref" == "$original_ref" ]] || return 0
  elif [[ -n "$current_ref" ]]; then
    return 0
  fi
  [[ "$(git rev-parse HEAD)" != "$head" ]] && return 0
  git diff --no-ext-diff --binary "$head" -- . ':!.agent-run' ':!.agent-input' >"$snapshot.tracked.after.diff"
  git ls-files --stage -z -- . ':!.agent-run' ':!.agent-input' >"$snapshot.index.after"
  git ls-files --others --exclude-standard -z -- . ':!.agent-run' ':!.agent-input' >"$snapshot.untracked.after.list"
  tar --create --file="$snapshot.untracked.after.tar" --null --verbatim-files-from \
    --files-from="$snapshot.untracked.after.list"
  ! cmp -s "$snapshot.tracked.diff" "$snapshot.tracked.after.diff" ||
    ! cmp -s "$snapshot.index" "$snapshot.index.after" ||
    ! cmp -s "$snapshot.untracked.tar" "$snapshot.untracked.after.tar"
}

restore_review_state() {
  local snapshot="$1" head="$2" original_state original_ref

  original_state="$(<"$snapshot.head.state")"
  original_ref="$(<"$snapshot.head.ref")"
  git clean -fdq -- . ':!.agent-run' ':!.agent-input'
  if [[ "$original_state" == symbolic ]]; then
    git checkout --force "${original_ref#refs/heads/}"
  else
    git checkout --force --detach "$head"
  fi
  git reset --hard "$head"
  git apply --binary --whitespace=nowarn "$snapshot.tracked.diff"
  cp -- "$snapshot.index.file" "$(git rev-parse --git-path index)"
  tar --extract --file="$snapshot.untracked.tar"

  if [[ "$original_state" == symbolic ]]; then
    [[ "$(git symbolic-ref -q HEAD || true)" == "$original_ref" ]] || return 1
  elif git symbolic-ref -q HEAD >/dev/null; then
    return 1
  fi
  [[ "$(git rev-parse HEAD)" == "$head" ]] || return 1
  git diff --no-ext-diff --binary "$head" -- . ':!.agent-run' ':!.agent-input' >"$snapshot.tracked.restored.diff"
  git ls-files --stage -z -- . ':!.agent-run' ':!.agent-input' >"$snapshot.index.restored"
  git ls-files --others --exclude-standard -z -- . ':!.agent-run' ':!.agent-input' >"$snapshot.untracked.restored.list"
  tar --create --file="$snapshot.untracked.restored.tar" --null --verbatim-files-from \
    --files-from="$snapshot.untracked.restored.list"
  cmp -s "$snapshot.tracked.diff" "$snapshot.tracked.restored.diff" &&
    cmp -s "$snapshot.index" "$snapshot.index.restored" &&
    cmp -s "$snapshot.untracked.tar" "$snapshot.untracked.restored.tar"
}

simplify_git_metadata_archive() {
  local output="$1" git_dir path
  local -a metadata_paths=()
  git_dir="$(git rev-parse --absolute-git-dir)"
  for path in config hooks info; do
    [[ -e "$git_dir/$path" || -L "$git_dir/$path" ]] && metadata_paths+=("$path")
  done
  tar -C "$git_dir" --create --sort=name --format=posix --numeric-owner \
    --file="$output" "${metadata_paths[@]}"
}

snapshot_simplify_git_metadata() {
  simplify_git_metadata_archive "$1.git-metadata.tar"
}

simplify_git_metadata_changed() {
  local snapshot="$1" current_archive="$snapshot.git-metadata.after.tar"
  simplify_git_metadata_archive "$current_archive"
  ! cmp -s "$snapshot.git-metadata.tar" "$current_archive"
}

restore_simplify_git_metadata() {
  local snapshot="$1" git_dir
  [[ -f "$snapshot.git-metadata.tar" ]] || return 0
  git_dir="$(git rev-parse --absolute-git-dir)"
  rm -rf -- "$git_dir/hooks" "$git_dir/info"
  rm -f -- "$git_dir/config"
  tar -C "$git_dir" --extract --file="$snapshot.git-metadata.tar"
}

snapshot_simplify_check_state() {
  local snapshot="$run_dir/simplify-check-state" file
  mkdir -p "$snapshot"
  for file in checks.md checks.log checks.err checks-status.txt checks-fix-attempts.txt sast-status.txt gate-results.tsv; do
    [[ -e "$run_dir/$file" ]] && cp -- "$run_dir/$file" "$snapshot/$file"
  done
  printf '%s\n%s\n%s\n' "$checks_status" "$checks_skipped" "$fix_attempts" >"$snapshot/variables"
}

restore_simplify_check_state() {
  local snapshot="$run_dir/simplify-check-state" file
  for file in checks.md checks.log checks.err checks-status.txt checks-fix-attempts.txt sast-status.txt gate-results.tsv; do
    rm -f -- "$run_dir/$file"
    [[ -e "$snapshot/$file" ]] && cp -- "$snapshot/$file" "$run_dir/$file"
  done
  if [[ -s "$snapshot/variables" ]]; then
    mapfile -t _simplify_check_variables <"$snapshot/variables"
    checks_status="${_simplify_check_variables[0]:-0}"
    checks_skipped="${_simplify_check_variables[1]:-false}"
    fix_attempts="${_simplify_check_variables[2]:-$fix_attempts}"
  fi
}

simplify_changed_protected_path() {
  local before_tree="$1" path
  while IFS= read -r -d '' path; do
    simplify_protected_path "$path" && return 0
  done < <(git diff --name-only -z "$before_tree" --cached)
  while IFS= read -r -d '' path; do
    simplify_protected_path "$path" && return 0
  done < <(git ls-files --others --exclude-standard -z)
  return 1
}

snapshot_simplify_allowed_paths() {
  local before_tree="$1" output="$2"
  git diff --no-ext-diff --no-renames --name-only -z "$trusted_default_sha" "$before_tree" >"$output"
}

simplify_changed_outside_implementation() {
  local before_tree="$1" allowed_paths="$2" path
  while IFS= read -r -d '' path; do
    if ! grep -Fzx -- "$path" "$allowed_paths" >/dev/null; then
      printf '%s\n' "$path"
      return 0
    fi
  done < <(git diff --no-ext-diff --no-renames --name-only -z "$before_tree" --cached)
  while IFS= read -r -d '' path; do
    if ! grep -Fzx -- "$path" "$allowed_paths" >/dev/null; then
      printf '%s\n' "$path"
      return 0
    fi
  done < <(git ls-files --others --exclude-standard -z)
  return 1
}

discard_simplify() {
  local reason="$1"
  restore_simplify_git_metadata "$simplify_snapshot"
  restore_review_state "$simplify_snapshot" "$simplify_pre_head"
  restore_simplify_check_state
  refresh_implementation_diff
  if ! cmp -s "$run_dir/implementation.pre-simplify.diff" "$run_dir/implementation.diff"; then
    printf 'Unable to restore the implementation diff after /simplify.\n' >&2
    return 1
  fi
  write_checks_status
  write_simplify_status discarded "$reason"
  simplify_snapshot_active=false
}

run_simplify() {
  local guard_dir guard_path preflight_prompt simplify_prompt base_file settings status=0 changed=false allowed_paths outside_path
  local before_tree after_tree reviewer_snapshot reviewer_status=0 reviewer_changed=false verdict findings

  begin_phase "Claude /simplify"
  if ! deadline_allows "$((simplify_preflight_timeout + claude_timeout + checks_timeout + codex_timeout + 2 * claude_timeout))"; then
    write_simplify_status skipped "deadline does not allow /simplify"
    record_skip "deadline does not allow /simplify"
    return 0
  fi
  guard_dir="$(mktemp -d "${RUNNER_TEMP:-/tmp}/agent-simplify-guard.XXXXXX")"
  guard_path="$guard_dir/claude-edit-guard.sh"
  preflight_prompt="$guard_dir/claude-simplify-preflight.md"
  if ! git show "$trusted_default_sha:.github/scripts/claude-edit-guard.sh" >"$guard_path" ||
    ! git show "$trusted_default_sha:.github/agent-prompts/claude-simplify-preflight.md" >"$preflight_prompt"; then
    rm -rf -- "$guard_dir"
    write_simplify_status skipped "trusted /simplify controls are unavailable"
    record_skip "trusted /simplify controls are unavailable"
    return 0
  fi
  chmod 700 "$guard_path"
  if ! preflight_simplify_permissions "$guard_path" "$preflight_prompt"; then
    rm -rf -- "$guard_dir"
    write_simplify_status skipped "permission preflight was inconclusive or failed"
    record_skip "permission preflight was inconclusive or failed"
    return 0
  fi

  simplify_pre_head="$(git rev-parse HEAD)"
  simplify_snapshot="$run_dir/simplify-state"
  snapshot_review_state "$simplify_snapshot" "$simplify_pre_head"
  snapshot_simplify_git_metadata "$simplify_snapshot"
  snapshot_simplify_check_state
  cp -- "$run_dir/implementation.diff" "$run_dir/implementation.pre-simplify.diff"
  stage_implementation_changes
  before_tree="$(git write-tree)"
  allowed_paths="$run_dir/simplify-allowed-paths.z"
  snapshot_simplify_allowed_paths "$before_tree" "$allowed_paths"
  simplify_snapshot_active=true
  base_file="$run_dir/simplify-base-sha.txt"
  printf '%s\n' "$trusted_default_sha" >"$base_file"
  simplify_prompt="$run_dir/simplify-prompt.md"
  render_prompt .github/agent-prompts/claude-simplify.md "$simplify_prompt" "BASE_SHA=$base_file"
  settings="$(simplify_settings_json "$guard_path" "$repo_root" "$run_dir/simplify-guard.log")"
  record_model_usage claude-simplify claude "$claude_review_model" "$claude_review_effort"
  run_logged "$run_dir/simplify.md" "$run_dir/simplify.err" \
    run_claude_simplify "$claude_timeout" "$settings" \
    --output-format text --model "$claude_review_model" --effort "$claude_review_effort" \
    <"$simplify_prompt" || status=$?
  rm -rf -- "$guard_dir"
  if [[ "$status" -ne 0 ]]; then
    discard_simplify "/simplify command failed (exit $status)"
    return 0
  fi
  if simplify_git_metadata_changed "$simplify_snapshot"; then
    discard_simplify "/simplify modified Git metadata"
    return 0
  fi
  review_state_changed "$simplify_snapshot" "$simplify_pre_head" && changed=true
  if [[ "$changed" == false ]]; then
    write_simplify_status unchanged "no working-tree changes"
    simplify_snapshot_active=false
    return 0
  fi
  stage_implementation_changes
  after_tree="$(git write-tree)"
  if simplify_changed_protected_path "$before_tree"; then
    discard_simplify "/simplify changed a protected path"
    return 0
  fi
  if outside_path="$(simplify_changed_outside_implementation "$before_tree" "$allowed_paths")"; then
    discard_simplify "/simplify changed a path outside the pre-simplify implementation diff: $outside_path"
    return 0
  fi
  git diff --no-ext-diff --binary "$before_tree" "$after_tree" >"$run_dir/simplify.diff"
  if [[ ! -s "$run_dir/simplify.diff" ]]; then
    discard_simplify "/simplify changed only untracked files"
    return 0
  fi

  collect_checks_and_diff " after /simplify"
  cp -- "$run_dir/checks.md" "$run_dir/simplify-checks.md"
  if [[ "$checks_status" -ne 0 || "$checks_skipped" == true ]]; then
    printf 'Review skipped: checks did not pass after /simplify\n' >"$run_dir/simplify-review.md"
    discard_simplify "checks failed after /simplify"
    return 0
  fi

  begin_phase "Codex /simplify final review"
  render_prompt .github/agent-prompts/codex-simplify-review.md "$run_dir/simplify-review-prompt.md" \
    "SIMPLIFY_DIFF=$run_dir/simplify.diff" "CHECKS=$run_dir/checks.md"
  reviewer_snapshot="$run_dir/simplify-review-state"
  snapshot_review_state "$reviewer_snapshot" "$simplify_pre_head"
  run_reviewer codex "$run_dir/simplify-review-prompt.md" "$run_dir/review-schema.json" \
    "$run_dir/simplify-review.raw.json" "$run_dir/simplify-review.json" codex-simplify-review || reviewer_status=$?
  review_state_changed "$reviewer_snapshot" "$simplify_pre_head" && reviewer_changed=true
  if simplify_git_metadata_changed "$simplify_snapshot" || [[ "$reviewer_changed" == true ]]; then
    printf 'Review invalid: final reviewer modified the working tree.\n' >"$run_dir/simplify-review.md"
    discard_simplify "final reviewer modified the working tree"
    return 0
  fi
  if [[ "$reviewer_status" -ne 0 ]]; then
    printf 'Review failed: command exited %s.\n' "$reviewer_status" >"$run_dir/simplify-review.md"
    discard_simplify "final review command failed (exit $reviewer_status)"
    if is_codex_model_error "$run_dir/simplify-review.raw.json.err"; then
      fail_run_for_model_error "simplify final review" "$codex_review_model" "$run_dir/simplify-review.raw.json.err"
    fi
    return 0
  fi
  if ! verdict="$(read_verdict "$run_dir/simplify-review.json" 'PASS|FAIL')" ||
    ! findings="$(read_findings "$run_dir/simplify-review.json")"; then
    printf 'Review invalid: final reviewer returned invalid structured output.\n' >"$run_dir/simplify-review.md"
    discard_simplify "final review returned invalid structured output"
    return 0
  fi
  printf 'Verdict: %s\n\n%s\n' "$verdict" "$findings" >"$run_dir/simplify-review.md"
  if [[ "$verdict" != PASS ]]; then
    discard_simplify "final review findings: $findings"
    return 0
  fi
  write_simplify_status applied PASS
  simplify_snapshot_active=false
}

run_review() {
  local reviewer="$1" mode="${2:-review}" label review_prompt review_file raw result status=0 reason="" verdict findings
  local before_head before_status="" review_snapshot reviewer_changed=false
  case "$reviewer" in
    claude) label="Claude" ;;
    codex) label="Codex" ;;
    *)
      printf 'Unsupported implementation reviewer: %s\n' "$reviewer" >&2
      return 2
      ;;
  esac

  if [[ "$mode" != review && "$mode" != rereview ]]; then
    printf 'Unsupported implementation review mode: %s\n' "$mode" >&2
    return 2
  fi

  if declare -F begin_phase >/dev/null; then
    if [[ "$mode" == rereview ]]; then
      begin_phase "$label implementation re-review"
    else
      begin_phase "$label implementation review"
    fi
  else
    phase="$label implementation $([[ "$mode" == rereview ]] && printf 're-review' || printf 'review')"
  fi
  if [[ "$mode" == rereview ]]; then
    review_prompt="$run_dir/$reviewer-rereview-prompt.md"
    review_file="$run_dir/$reviewer-rereview.md"
    raw="$run_dir/$reviewer-rereview.raw.json"
    result="$run_dir/$reviewer-rereview.json"
  else
    review_prompt="$run_dir/$reviewer-review-prompt.md"
    review_file="$run_dir/$reviewer-review.md"
    raw="$run_dir/$reviewer-review.raw.json"
    result="$run_dir/$reviewer-review.json"
  fi
  before_head="$(git rev-parse HEAD)"
  if declare -F deadline_allows >/dev/null; then
    if [[ "$reviewer" == claude ]]; then
      if ! deadline_allows "$claude_timeout"; then
        reason="deadline does not allow the review"
      fi
    elif ! deadline_allows "$codex_timeout"; then
      reason="deadline does not allow the review"
    fi
  fi

  if [[ -n "$reason" ]]; then
    record_skip "$reason"
    if [[ "$mode" == rereview ]]; then
      printf 'Re-review skipped: %s\n' "$reason" >"$review_file"
    else
      printf 'Review skipped: %s\n' "$reason" >"$review_file"
    fi
    review_verdict=SKIPPED
    [[ "$mode" == rereview ]] || record_gate_result "$reviewer-review" skip deadline "$reason"
    return 0
  fi

  if [[ "$mode" == rereview ]]; then
    render_prompt ".github/agent-prompts/${reviewer}-implementation-rereview.md" "$review_prompt" \
      "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" \
      "DIFF=$run_dir/implementation.diff" "CHECKS=$run_dir/checks.md" \
      "FINDINGS=$run_dir/$reviewer-review.md" "FIX_DIFF=$run_dir/$reviewer-fix.diff" \
      "FIX_REPORT=$run_dir/$reviewer-fix.md"
  else
    render_prompt ".github/agent-prompts/${reviewer}-implementation-review.md" "$review_prompt" \
      "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" \
      "DIFF=$run_dir/implementation.diff" "CHECKS=$run_dir/checks.md"
  fi
  review_snapshot="$run_dir/$reviewer-$([[ "$mode" == rereview ]] && printf 'rereview' || printf 'review')-state"
  if declare -F snapshot_review_state >/dev/null; then
    snapshot_review_state "$review_snapshot" "$before_head"
  else
    before_status="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
  fi
  run_reviewer "$reviewer" "$review_prompt" "$run_dir/review-schema.json" "$raw" "$result" "$reviewer-$([[ "$mode" == rereview ]] && printf 'rereview' || printf 'review')" || status=$?
  if declare -F review_state_changed >/dev/null; then
    review_state_changed "$review_snapshot" "$before_head" && reviewer_changed=true
  elif [[ "$before_status" != "$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')" ||
    "$before_head" != "$(git rev-parse HEAD)" ]]; then
    reviewer_changed=true
  fi
  if [[ "$reviewer_changed" == true ]]; then
    restore_review_state "$review_snapshot" "$before_head"
  fi
  if [[ "$reviewer" == codex && "$status" -ne 0 ]] && is_codex_model_error "${raw}.err"; then
    fail_run_for_model_error "$reviewer-review" "$codex_review_model" "${raw}.err"
  fi
  if [[ "$reviewer_changed" == true ]]; then
    reason="reviewer modified tracked files, the index, untracked files, or commit history; the pre-review state was restored"
    if [[ "$mode" == rereview ]]; then
      printf 'Re-review skipped: %s\n' "$reason" >"$review_file"
    else
      printf 'Review skipped: %s\n' "$reason" >"$review_file"
    fi
    record_skip "$reason"
    review_verdict=SKIPPED
    [[ "$mode" == rereview ]] || record_gate_result "$reviewer-review" skip modified-state "$reason"
    run_checks_with_fixes " after $label review modification"
    return 0
  fi
  if [[ "$status" -ne 0 ]]; then
    reason="reviewer command failed (exit $status)"
    if [[ "$mode" == rereview ]]; then
      record_gate_result "$reviewer-review" fail rereview-command-failed "$reason"
    else
      record_gate_result "$reviewer-review" fail command-failed "$reason"
    fi
  else
    if ! verdict="$(read_verdict "$result" 'PASS|FAIL')"; then
      verdict=SKIPPED
      reason="reviewer returned invalid structured output"
    elif ! findings="$(read_findings "$result")"; then
      verdict=SKIPPED
      reason="reviewer returned invalid findings"
    elif [[ "$verdict" == FAIL && -z "${findings//[[:space:]]/}" ]]; then
      # FAIL なのに指摘本文が空という矛盾した出力を、非ブロッキングの
      # findings として素通りさせない。checks 失敗等と同じく fail のまま残す。
      verdict=SKIPPED
      reason="reviewer returned a FAIL verdict with empty findings"
    else
      if [[ "$mode" == rereview ]]; then
        printf 'Verdict: %s\n\n%s\n' "$verdict" "$findings" >"$review_file"
      else
        printf '%s\n' "$findings" >"$review_file"
      fi
      review_verdict="$verdict"
      if [[ "$verdict" == PASS ]]; then
        if [[ "$mode" == rereview ]]; then
          record_gate_result "$reviewer-review" pass REREVIEW-PASS -
        else
          record_gate_result "$reviewer-review" pass PASS -
        fi
      else
        # レビュー指摘そのものは gate 失敗（Draft PR）にしない。
        # 指摘は要確認項目としてPRコメントに残し、通常PRとして公開する。
        if [[ "$mode" == rereview ]]; then
          record_gate_result "$reviewer-review" findings REREVIEW-FAIL "$findings"
        else
          record_gate_result "$reviewer-review" findings FAIL "$findings"
        fi
      fi
      return 0
    fi
    record_gate_result "$reviewer-review" fail "$([[ "$mode" == rereview ]] && printf 'rereview-invalid-output' || printf 'invalid-output')" "$reason"
  fi
  if [[ "$mode" == rereview ]]; then
    printf 'Re-review skipped: %s\n' "$reason" >"$review_file"
  else
    printf 'Review skipped: %s\n' "$reason" >"$review_file"
  fi
  review_verdict=SKIPPED
  return 0
}

review_and_fix() {
  local reviewer="$1" label fix_prompt fix_report fix_status=0
  local before_status before_tree after_status after_tree before_head after_head changed_files
  case "$reviewer" in
    claude) label="Claude" ;;
    codex) label="Codex" ;;
    *)
      printf 'Unsupported implementation reviewer: %s\n' "$reviewer" >&2
      return 2
      ;;
  esac

  run_review "$reviewer"
  [[ "${review_verdict:-SKIPPED}" == FAIL ]] || return 0

  if declare -F begin_phase >/dev/null; then
    begin_phase "Codex fix for $label review findings"
  else
    phase="Codex fix for $label review findings"
  fi
  if declare -F deadline_allows >/dev/null && ! deadline_allows "$codex_timeout"; then
    record_skip "deadline does not allow the review fix"
    printf 'Re-review skipped: the review fix did not run (deadline)\n' >"$run_dir/$reviewer-rereview.md"
    record_skip "re-review skipped: the review fix did not run (deadline)"
    return 0
  fi

  fix_prompt="$run_dir/$reviewer-fix-prompt.md"
  fix_report="$run_dir/$reviewer-fix.md"
  before_status="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
  before_head="$(git rev-parse HEAD)"
  stage_implementation_changes
  before_tree="$(git write-tree)"
  printf '%s\n' "$trusted_default_sha" >"$run_dir/$reviewer-base-sha.txt"
  render_prompt .github/agent-prompts/codex-implementation-fix.md "$fix_prompt" \
    "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" \
    "REVIEW=$run_dir/$reviewer-review.md" "BASE_SHA=$run_dir/$reviewer-base-sha.txt"
  local -a model_args
  mapfile -t model_args < <(codex_model_args "$codex_implement_model" "$codex_implement_effort")
  record_model_usage "$reviewer-review-fix" codex "$codex_implement_model" "$codex_implement_effort"
  run_logged "$fix_report" "$run_dir/$reviewer-fix.err" \
    run_codex ci-implement "${model_args[@]}" - \
    <"$fix_prompt" || fix_status=$?
  if [[ "$fix_status" -ne 0 ]] && is_codex_model_error "$run_dir/$reviewer-fix.err"; then
    fail_run_for_model_error "$reviewer-review" "$codex_implement_model" "$run_dir/$reviewer-fix.err"
  fi
  after_status="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
  after_head="$(git rev-parse HEAD)"
  if [[ "$before_head" != "$after_head" ]]; then
    git reset --soft "$before_head"
    after_status="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
  fi
  stage_implementation_changes
  after_tree="$(git write-tree)"
  changed_files="$(git diff-tree -r --name-only "$before_tree" "$after_tree" || true)"
  if [[ "$fix_status" -ne 0 ]]; then
    printf '\nFix failed (exit %s).\n' "$fix_status" >>"$fix_report"
  fi
  record_fix_round "$label review fix" "$fix_report" "$changed_files"
  if [[ "$before_status" == "$after_status" && "$before_head" == "$after_head" ]]; then
    record_skip "$label review fix made no working-tree changes; checks were not rerun"
    printf 'Re-review skipped: the review fix made no working-tree changes\n' >"$run_dir/$reviewer-rereview.md"
    record_skip "re-review skipped: the review fix made no working-tree changes"
    return 0
  fi
  run_checks_with_fixes " after the $label review fix"
  if [[ "$fix_status" -ne 0 ]]; then
    printf 'Re-review skipped: the review fix failed (exit %s)\n' "$fix_status" >"$run_dir/$reviewer-rereview.md"
    record_skip "re-review skipped: the review fix failed (exit $fix_status)"
    return 0
  fi

  stage_implementation_changes
  after_tree="$(git write-tree)"
  git diff --no-ext-diff --binary "$before_tree" "$after_tree" >"$run_dir/$reviewer-fix.diff"
  if declare -F deadline_allows >/dev/null; then
    if [[ "$reviewer" == claude ]] && ! deadline_allows "$claude_timeout"; then
      printf 'Re-review skipped: deadline does not allow the re-review\n' >"$run_dir/$reviewer-rereview.md"
      record_skip "re-review skipped: deadline does not allow the re-review"
      return 0
    elif [[ "$reviewer" == codex ]] && ! deadline_allows "$codex_timeout"; then
      printf 'Re-review skipped: deadline does not allow the re-review\n' >"$run_dir/$reviewer-rereview.md"
      record_skip "re-review skipped: deadline does not allow the re-review"
      return 0
    fi
  fi
  run_review "$reviewer" rereview
}

compose_fix_rounds() {
  if [[ -s "$run_dir/fix-rounds.md" ]]; then
    cat "$run_dir/fix-rounds.md"
  else
    printf '%s\n' 'No fix round was needed; no review or check fix was recorded.'
  fi
}

verify_commit_phase() {
  local head_before="$1" head_after subject commit_count parent commit_message
  local identity="hiroya232 <42272538+hiroya232@users.noreply.github.com>"

  git diff --no-ext-diff --binary "$trusted_default_sha" -- \
    . ':!.agent-run' ':!.agent-input' >"$run_dir/commit-phase.diff"
  if ! cmp -s "$run_dir/implementation.diff" "$run_dir/commit-phase.diff"; then
    printf 'Warning: the commit phase changed the reviewed implementation diff; the publisher will use the working-tree diff.\n' >&2
    git reset --soft "$head_before"
    return 0
  fi

  head_after="$(git rev-parse HEAD)"
  if [[ "$head_after" == "$head_before" ]]; then
    printf 'Warning: the commit phase did not create a commit; the publisher will commit with the fallback message.\n' >&2
    return 0
  fi

  commit_count="$(git rev-list --count "$head_before..$head_after")"
  subject="$(git log -1 --format=%s)"
  parent="$(git rev-parse "$head_after^")"
  # git interpret-trailers はブロック内に空白入りトークン(BREAKING CHANGE 等)が
  # あるとブロック全体を認識しないため、コミット本文に対して直接照合する。
  commit_message="$(git log -1 --format=%B)"
  if [[ "$commit_count" == 1 ]] &&
    [[ "$parent" == "$head_before" ]] &&
    [[ -z "$(git status --porcelain -- . ':!.agent-run' ':!.agent-input')" ]] &&
    [[ "$subject" =~ ^[a-z]+(\([^\(\)]+\))?!?:\ .+ ]] &&
    [[ "$(git log -1 --format='%an <%ae>')" == "$identity" ]] &&
    [[ "$(git log -1 --format='%cn <%ce>')" == "$identity" ]] &&
    grep -Fxq 'Co-Authored-By: Codex <noreply@openai.com>' <<<"$commit_message" &&
    grep -Fxq 'Co-Authored-By: Claude <noreply@anthropic.com>' <<<"$commit_message" &&
    grep -Fxq 'Generated-By: agent-implement' <<<"$commit_message" &&
    grep -Fxq "Closes: #$ISSUE_NUMBER" <<<"$commit_message"; then
    return 0
  fi

  printf 'Warning: the commit phase produced an invalid commit state; the publisher will commit with the fallback message.\n' >&2
  git reset --soft "$head_before"
}

is_usable_pr_body() {
  local body="$1"

  python3 - "$body" <<'PY'
import re
import sys
from pathlib import Path

def unfenced_lines(text):
    fence = None
    for line in text.splitlines(keepends=True):
        fence_match = re.match(r"^\s*(`{3,}|~{3,})", line)
        if fence_match:
            marker = fence_match.group(1)
            if fence is None:
                fence = (marker[0], len(marker))
            elif marker[0] == fence[0] and len(marker) >= fence[1]:
                fence = None
            yield line, False
            continue
        yield line, fence is None

overview = False
notes_count = 0
notes_are_final = False
notes_are_usable = False
for line, is_unfenced in unfenced_lines(Path(sys.argv[1]).read_text(encoding="utf-8")):
    if not is_unfenced:
        continue
    if re.match(r"^## 概要\s*$", line):
        overview = True
    elif re.match(r"^## 要確認項目\s*$", line):
        notes_count += 1
        notes_are_final = True
    elif re.match(r"^##\s", line):
        if notes_count:
            notes_are_final = False
    elif notes_count and notes_are_final and (
        re.match(r"^-\s+なし\s*$", line) or re.match(r"^[-*+]\s+\S", line)
    ):
        notes_are_usable = True

sys.exit(not (overview and notes_count == 1 and notes_are_final and notes_are_usable))
PY
}

run_claude_commit() (
  # Claude の OAuth token を継承する Git hook に外部副作用を起こさせない。
  # 子プロセスだけで hooksPath を上書きし、リポジトリの既存設定は変更しない。
  unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0=core.hooksPath
  export GIT_CONFIG_VALUE_0=/dev/null
  CLAUDE_CODE_OAUTH_TOKEN="$claude_token" timeout --kill-after=30s "$claude_timeout" claude "$@"
)

test -s "$repo_root/.agent-input/issue.md"
cp "$repo_root/.agent-input/issue.md" "$run_dir/issue.md"
write_schema "$run_dir/review-schema.json" '"PASS","FAIL"'
write_schema "$run_dir/plan-review-schema.json" '"PASS","REVISE"'

phase="Codex sandbox preflight"
begin_phase "$phase"
run_logged "$run_dir/codex-sandbox-ci-review.log" "$run_dir/codex-sandbox-ci-review.err" \
  probe_codex_sandbox ci-review
run_logged "$run_dir/codex-sandbox-ci-implement.log" "$run_dir/codex-sandbox-ci-implement.err" \
  probe_codex_sandbox ci-implement

phase="Claude implementation planning"
begin_phase "$phase"
if ! deadline_allows "$claude_timeout"; then
  stop_run 'The run stopped before exceeding the workflow time budget. Re-run by re-applying the `agent` label if this was unexpected.' ''
fi
render_prompt .github/agent-prompts/claude-plan.md "$run_dir/plan-prompt.md" "ISSUE=$run_dir/issue.md"
plan_status=0
record_model_usage "claude-plan" claude "$claude_plan_model" "$claude_plan_effort"
if ! run_logged "$run_dir/plan.md" "$run_dir/plan.err" \
  run_claude_readonly --model "$claude_plan_model" --effort "$claude_plan_effort" --output-format text <"$run_dir/plan-prompt.md"; then
  plan_status=1
fi
if [[ "$plan_status" -ne 0 || ! -s "$run_dir/plan.md" ]]; then
  printf '%s\n' '計画なし。Issue から直接実装' >"$run_dir/plan.md"
fi

phase="Codex plan review"
begin_phase "$phase"
plan_review_verdict=SKIPPED
plan_review_reason=""
plan_review_candidate=""
if deadline_allows "$codex_timeout"; then
  render_prompt .github/agent-prompts/codex-plan-review.md "$run_dir/plan-review-prompt.md" \
    "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/plan.md"
  plan_review_status=0
  : >"$run_dir/plan-review.json"
  mapfile -t model_args < <(codex_model_args "$codex_plan_review_model" "$codex_plan_review_effort")
  record_model_usage "codex-plan-review" codex "$codex_plan_review_model" "$codex_plan_review_effort"
  run_logged "$run_dir/plan-review.raw.json" "$run_dir/plan-review.raw.json.err" \
    run_codex ci-review "${model_args[@]}" --output-schema "$run_dir/plan-review-schema.json" -o "$run_dir/plan-review.json" - \
      <"$run_dir/plan-review-prompt.md" || plan_review_status=$?
  if [[ "$plan_review_status" -ne 0 ]] && is_codex_model_error "$run_dir/plan-review.raw.json.err"; then
    fail_run_for_model_error "plan review" "$codex_plan_review_model" "$run_dir/plan-review.raw.json.err"
  fi
  if [[ "$plan_review_status" -ne 0 ]]; then
    plan_review_reason="reviewer command failed (exit $plan_review_status)"
  elif ! plan_review_candidate="$(read_verdict "$run_dir/plan-review.json" 'PASS|REVISE')"; then
    plan_review_reason="reviewer returned invalid structured output"
  elif ! plan_review_findings="$(read_findings "$run_dir/plan-review.json")"; then
    plan_review_verdict=SKIPPED
    plan_review_reason="reviewer returned invalid findings"
  else
    plan_review_verdict="$plan_review_candidate"
    printf '%s\n' "$plan_review_findings" >"$run_dir/plan-review.md"
  fi
else
  plan_review_reason="deadline does not allow the plan review"
fi
if [[ "$plan_review_verdict" == SKIPPED ]]; then
  printf 'Review skipped: %s\n' "${plan_review_reason:-plan review unavailable}" >"$run_dir/plan-review.md"
  record_skip "${plan_review_reason:-plan review unavailable}"
fi

if [[ "$plan_review_verdict" == REVISE ]]; then
  phase="Claude final planning"
  begin_phase "$phase"
  if deadline_allows "$claude_timeout"; then
    render_prompt .github/agent-prompts/claude-final-plan.md "$run_dir/final-plan-prompt.md" \
      "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/plan.md" "REVIEW=$run_dir/plan-review.md"
    final_plan_status=0
    record_model_usage "claude-final-plan" claude "$claude_plan_model" "$claude_plan_effort"
    run_logged "$run_dir/final-plan.md" "$run_dir/final-plan.err" \
      run_claude_readonly --model "$claude_plan_model" --effort "$claude_plan_effort" --output-format text <"$run_dir/final-plan-prompt.md" || final_plan_status=$?
    if [[ "$final_plan_status" -ne 0 || ! -s "$run_dir/final-plan.md" ]]; then
      cp "$run_dir/plan.md" "$run_dir/final-plan.md"
    fi
  else
    cp "$run_dir/plan.md" "$run_dir/final-plan.md"
    record_skip "deadline does not allow final planning"
  fi
else
  cp "$run_dir/plan.md" "$run_dir/final-plan.md"
fi

phase="Codex implementation"
begin_phase "$phase"
if ! deadline_allows "$codex_timeout"; then
  stop_run 'The run stopped before Codex could implement the issue within the workflow time budget.' ''
fi
implementation_status=0
render_prompt .github/agent-prompts/codex-implement.md "$run_dir/implementation-prompt.md" \
  "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md"
mapfile -t model_args < <(codex_model_args "$codex_implement_model" "$codex_implement_effort")
record_model_usage "codex-implementation" codex "$codex_implement_model" "$codex_implement_effort"
run_logged "$run_dir/implementation.md" "$run_dir/implementation.err" \
  run_codex ci-implement "${model_args[@]}" - \
  <"$run_dir/implementation-prompt.md" || implementation_status=$?
if [[ "$implementation_status" -ne 0 ]] && is_codex_model_error "$run_dir/implementation.err"; then
  fail_run_for_model_error "implementation" "$codex_implement_model" "$run_dir/implementation.err"
fi
if [[ "$implementation_status" -ne 0 ]]; then
  stop_run "Codex implementation failed (exit $implementation_status); no pull request was created." "$run_dir/implementation.md"
fi
implementation_changes="$(git status --porcelain=v1 --untracked-files=all -- . ':!.agent-run' ':!.agent-input')"
if [[ -z "$implementation_changes" ]] && git diff --quiet "$trusted_default_sha" -- . ':!.agent-run' ':!.agent-input'; then
  stop_run 'No implementation changes exist relative to the trusted default. No pull request was created.' "$run_dir/implementation.md"
fi

run_checks_with_fixes " after implementation"
review_and_fix claude
review_and_fix codex
run_simplify

for reviewer in claude codex; do
  [[ -f "$run_dir/$reviewer-rereview.md" ]] || printf 'Re-review not run.\n' >"$run_dir/$reviewer-rereview.md"
done

phase="Claude pull request description"
begin_phase "$phase"
if deadline_allows "$claude_timeout"; then
  git show "$trusted_default_sha:.github/PULL_REQUEST_TEMPLATE.md" >"$run_dir/pr-template.md"
  compose_fix_rounds >"$run_dir/fix-rounds-prompt.md"
  render_prompt .github/agent-prompts/claude-pr-body.md "$run_dir/pr-body-prompt.md" \
    "TEMPLATE=$run_dir/pr-template.md" "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" \
    "DIFF=$run_dir/implementation.diff" "IMPLEMENTATION=$run_dir/implementation.md" \
    "CHECKS=$run_dir/checks.md" "CLAUDE_REVIEW=$run_dir/claude-review.md" \
    "CODEX_REVIEW=$run_dir/codex-review.md" "CLAUDE_REREVIEW=$run_dir/claude-rereview.md" \
    "CODEX_REREVIEW=$run_dir/codex-rereview.md" "FIX_ROUNDS=$run_dir/fix-rounds-prompt.md"
  pr_body_status=0
  record_model_usage "claude-pr-body" claude "$claude_pr_model" "$claude_pr_effort"
  run_logged "$run_dir/pr-body.md" "$run_dir/pr-body.err" \
    run_claude_readonly --model "$claude_pr_model" --effort "$claude_pr_effort" --output-format text <"$run_dir/pr-body-prompt.md" || pr_body_status=$?
  if [[ "$pr_body_status" -ne 0 ]] || ! is_usable_pr_body "$run_dir/pr-body.md"; then
    printf 'Warning: the pull request description phase did not produce a usable body; the publisher will use the fallback.\n' >&2
  fi
else
  record_skip "deadline does not allow the pull request description"
fi

phase="Claude commit"
begin_phase "$phase"
if deadline_allows "$claude_timeout"; then
  git config user.name "hiroya232"
  git config user.email "42272538+hiroya232@users.noreply.github.com"
  printf '%s\n' "$ISSUE_NUMBER" >"$run_dir/issue-number.txt"
  render_prompt .github/agent-prompts/claude-commit.md "$run_dir/commit-prompt.md" \
    "ISSUE_NUMBER=$run_dir/issue-number.txt" "ISSUE=$run_dir/issue.md"
  head_before="$(git rev-parse HEAD)"
  commit_status=0
  record_model_usage "claude-commit" claude "$claude_pr_model" "$claude_pr_effort"
  run_logged "$run_dir/commit.md" "$run_dir/commit.err" \
    run_claude_commit -p --output-format text --model "$claude_pr_model" --effort "$claude_pr_effort" \
      --allowedTools 'Skill,Read,Grep,Glob,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git add:*),Bash(git commit:*),Bash(rtk git status:*),Bash(rtk git diff:*),Bash(rtk git log:*),Bash(rtk git add:*),Bash(rtk git commit:*)' \
      --disallowedTools 'Edit,Write,NotebookEdit,Agent,WebFetch,WebSearch,Bash(git diff --no-index:*),Bash(rtk git diff --no-index:*)' \
      --settings '{"permissions":{"deny":["Read(//home/node/.codex/**)"]}}' \
      <"$run_dir/commit-prompt.md" || commit_status=$?
  if [[ "$commit_status" -ne 0 ]]; then
    printf 'Warning: the commit phase failed; the publisher will commit with the fallback message.\n' >&2
    record_skip "commit command failed (exit $commit_status); publisher fallback will commit the working-tree diff"
    if [[ "$(git rev-parse HEAD)" != "$head_before" ]]; then
      git reset --soft "$head_before"
    fi
  else
    verify_commit_phase "$head_before"
  fi
else
  record_skip "deadline does not allow the commit phase"
fi

write_checks_status
phase="evaluating gate results"
write_gate_summary
trap - ERR
[[ "$gate_failed" == false ]]
