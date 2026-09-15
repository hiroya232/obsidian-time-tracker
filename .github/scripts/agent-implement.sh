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
phase="initialization"
failure_reason=""
run_start_time=$SECONDS
claude_timeout="${AGENT_CLAUDE_TIMEOUT:-1200}"
codex_timeout="${AGENT_CODEX_TIMEOUT:-1800}"
deadline_seconds="${AGENT_DEADLINE_SECONDS:-12600}"

on_error() {
  local status=$?
  set +e
  mkdir -p "$run_dir"
  printf 'The automated implementation stopped during **%s** (exit code `%s`).\n' \
    "$phase" "$status" >"$run_dir/failure.md"
  if [[ "$status" == 124 || "$status" == 137 ]]; then
    failure_reason="${failure_reason:-}${failure_reason:+ }The phase exceeded its time limit (${claude_timeout}s for Claude, ${codex_timeout}s for Codex)."
  fi
  [[ -n "$failure_reason" ]] && printf '\n%s\n' "$failure_reason" >>"$run_dir/failure.md"
  if [[ -z "$failure_reason" && -s "$run_dir/current.log" ]]; then
    printf '\nStandard output:\n\n' >>"$run_dir/failure.md"
    render_fenced_text "$run_dir/current.log" 3000 >>"$run_dir/failure.md"
  fi
  materialize_run_artifacts
  # 行頭の (::) と旧形式のインライン (##[) のActionsコマンドを無害化する。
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

cleanup_trusted_checks() {
  local status=$?
  trap - EXIT
  if [[ -d "${trusted_checks_root:-}" ]]; then
    rm -rf -- "$trusted_checks_root" || true
  fi
  exit "$status"
}

materialize_run_artifacts() {
  local publish_run_dir="$repo_root/.agent-run"
  [[ "$run_dir" == "$publish_run_dir" ]] && return 0
  rm -rf -- "$publish_run_dir"
  mkdir -p "$publish_run_dir"
  cp -a "$run_dir/." "$publish_run_dir/"
}

stop_run() {
  local reason="$1" report="${2:-}"
  {
    printf 'The automated implementation stopped during **%s** without publishing.\n\n%s\n' "$phase" "$reason"
    if [[ -n "$report" && -s "$report" ]]; then
      printf '\nAgent report:\n\n'
      render_fenced_text "$report" 30000
    fi
  } >"$run_dir/stopped.md"
  materialize_run_artifacts
  exit 0
}

check_deadline() {
  local phase_timeout="${1:-0}"
  if (( SECONDS - run_start_time + phase_timeout > deadline_seconds )); then
    stop_run 'The run stopped before exceeding the workflow time budget. Re-run by re-applying the `agent` label if this was unexpected.' ''
  fi
}

trap on_error ERR
trusted_checks_prefix="${HOME:?}/agent-trusted-checks."
trusted_checks_root="$(mktemp -d "${trusted_checks_prefix}XXXXXX")"
readonly trusted_checks_root
chmod 700 "$trusted_checks_root"
case "$trusted_checks_root" in
  "${trusted_checks_prefix}"*) ;;
  *)
    printf 'Trusted check staging path is outside the expected home directory.\n' >&2
    exit 1
    ;;
esac
trap cleanup_trusted_checks EXIT
git archive "$trusted_default_sha" | tar -x -C "$trusted_checks_root"
run_dir="$trusted_checks_root/agent-run"
mkdir -p "$run_dir"
cp "$repo_root/.agent-input/issue.md" "$run_dir/issue.md"
trusted_npm_overlay="$trusted_checks_root/.agent-trusted-npm-overlay"
mkdir "$trusted_npm_overlay"
chmod 700 "$trusted_npm_overlay"
mkdir "$trusted_npm_overlay/node_modules"
for npm_file in .npmrc package.json npm-shrinkwrap.json package-lock.json; do
  if [[ -f "$trusted_checks_root/$npm_file" ]]; then
    cp "$trusted_checks_root/$npm_file" "$trusted_npm_overlay/$npm_file"
  fi
done
if [[ ! -f "$trusted_npm_overlay/package.json" ]]; then
  printf '{}\n' >"$trusted_npm_overlay/package.json"
fi
if [[ ! -f "$trusted_npm_overlay/.npmrc" ]]; then
  : >"$trusted_npm_overlay/.npmrc"
fi
needs_trusted_npm_dependencies=false
if [[ -f "$trusted_checks_root/package-lock.json" || -f "$trusted_checks_root/npm-shrinkwrap.json" ]]; then
  if jq -e '.scripts | type == "object" and (.lint != null or .test != null or .build != null)' \
      "$trusted_npm_overlay/package.json" >/dev/null || \
    [[ -f "$trusted_checks_root/scripts/run-fast-checks.sh" ]]; then
    needs_trusted_npm_dependencies=true
  fi
fi
if [[ "$needs_trusted_npm_dependencies" == true ]]; then
  if [[ ! -f "$trusted_npm_overlay/npm-shrinkwrap.json" && ! -f "$trusted_npm_overlay/package-lock.json" ]]; then
    printf 'Trusted root package scripts require npm-shrinkwrap.json or package-lock.json.\n' >&2
    exit 1
  fi
  (
    cd "$trusted_npm_overlay"
    npm ci --ignore-scripts --no-audit --no-fund
  )
fi
chmod -R go-rwx "$trusted_npm_overlay"
readonly trusted_npm_overlay
trusted_check_target="$trusted_checks_root/.agent-check-target"
mkdir "$trusted_check_target"
chmod 700 "$trusted_check_target"
readonly trusted_check_target
checks_script="$trusted_checks_root/.github/scripts/run-agent-checks.sh"
readonly checks_script
test -f "$checks_script"
chmod +x "$checks_script"

# .agent-run と .agent-input は実装差分・チェック結果から常に除外する。
readonly agent_run_exclude_pathspec=(':!.agent-run' ':!.agent-input')

render_prompt() {
  local template="$1" output="$2"
  shift 2
  python3 - "$trusted_default_sha" "$template" "$output" "$@" <<'PY'
import re
import pathlib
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
    # レビューテンプレートは <untrusted-...> ブロックを使う。成果物の本文が終了タグを
    # 与えてブロックを閉じ、指示になることを防ぐ。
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

require_verdict() {
  local expected="$1" file="$2"
  # レビュー本文には信頼できないIssueや差分が引用され得る。VERDICT行は1つだけとし、
  # レスポンスの最後の非空行であることを必須にする。
  [[ -f "$file" && -r "$file" ]] || return 1
  awk -v expected="$expected" '
    {
      sub(/\r$/, "")
      if ($0 ~ /^[[:space:]]*$/) next
      line = $0
      # Markdown 装飾（見出し・太字/斜体・コード・前後空白）を剥がしてから判定する。
      # 装飾は対応する記号が揃う場合だけ許可し、片側だけの記号は不正な verdict として残す。
      sub(/^[[:space:]]*(#+[[:space:]]+)?/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line ~ /^\*\*\*VERDICT: [A-Z]+\*\*\*$/) {
        sub(/^\*\*\*/, "", line)
        sub(/\*\*\*$/, "", line)
      } else if (line ~ /^\*\*VERDICT: [A-Z]+\*\*$/ ||
                 line ~ /^__VERDICT: [A-Z]+__$/) {
        sub(/^\*\*|^__/, "", line)
        sub(/\*\*$|__$/, "", line)
      } else if (line ~ /^\*VERDICT: [A-Z]+\*$/ ||
                 line ~ /^_VERDICT: [A-Z]+_$/ ||
                 line ~ /^`VERDICT: [A-Z]+`$/) {
        sub(/^[*_`]/, "", line)
        sub(/[*_`]$/, "", line)
      }
      last_nonempty = line
      if (line ~ /^VERDICT: [A-Z]+$/) {
        verdict_count += 1
        verdict = line
      }
    }
    END {
      expected_line = "VERDICT: " expected
      exit(verdict_count == 1 && verdict == expected_line && last_nonempty == expected_line ? 0 : 1)
    }
  ' "$file"
}

reject_invalid_verdict() {
  # $1: 出力ファイル, $2: 許容する verdict の説明（例: "PASS or FAIL"）
  failure_reason="The reviewer output must end with exactly one plain \`VERDICT: $2\` line as its final non-empty line (Markdown heading/bold/code decoration is tolerated). See the output below."
  return 1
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

# bwrapは/usr/bin/bwrapに固定する。AppArmorの強制プロファイルはこのパスへの
# 実行イメージ遷移(exec transition)に紐付いており、他パスのバイナリではサンドボックスが
# 強制されない。
readonly bwrap_isolation_flags=(
  --die-with-parent
  --ro-bind / /
  --dev /dev
  --proc /proc
  --unshare-pid
  --unshare-net
)

resolve_bwrap_binary() {
  local bwrap_bin
  bwrap_bin="$(command -v bwrap || true)"
  [[ "$bwrap_bin" == "/usr/bin/bwrap" ]] || return 1
  printf '%s\n' "$bwrap_bin"
}

run_trusted_checks() {
  local bwrap_bin
  if ! bwrap_bin="$(resolve_bwrap_binary)"; then
    printf 'bubblewrap must be installed at /usr/bin/bwrap so the enforced AppArmor transition applies.\n' >&2
    return 1
  fi
  check_deadline 1800
  timeout --kill-after=10s 1800 "$bwrap_bin" \
    "${bwrap_isolation_flags[@]}" \
    --ro-bind "$trusted_checks_root" "$trusted_checks_root" \
    --overlay-src "$repo_root" \
    --overlay-src "$trusted_npm_overlay" \
    --ro-overlay "$trusted_check_target" \
    --ro-bind "$trusted_npm_overlay/node_modules" "$trusted_check_target/node_modules" \
    --tmpfs /home/node/.codex \
    --tmpfs /tmp \
    --chdir "$trusted_check_target" \
    --setenv AGENT_CHECK_TARGET_ROOT "$trusted_check_target" \
    /bin/bash -c '
      test ! -e /home/node/.codex/auth.json &&
      test ! -w "$1" &&
      exec /bin/bash "$2"
    ' trusted-check "$trusted_check_target" "$checks_script"
}

run_untrusted_checks() {
  local stdout_file="$1" stderr_file="$2"
  local bwrap_bin
  if ! bwrap_bin="$(resolve_bwrap_binary)"; then
    : >"$stdout_file"
    printf 'bubblewrap must be installed at /usr/bin/bwrap so the enforced AppArmor transition applies.\n' >"$stderr_file"
    return 1
  fi
  run_bounded_advisory "$stdout_file" "$stderr_file" 30000 \
    timeout --kill-after=10s 1800 "$bwrap_bin" \
    "${bwrap_isolation_flags[@]}" \
    --ro-bind "$repo_root" "$repo_root" \
    --tmpfs /home/node/.codex \
    --tmpfs /tmp \
    --chdir "$repo_root" \
    /bin/bash -c '
      test ! -e /home/node/.codex/auth.json &&
      exec /bin/bash .github/scripts/run-agent-checks.sh
    ' untrusted-check
}

run_bounded_advisory() {
  local stdout_file="$1" stderr_file="$2" max_bytes="$3"
  shift 3
  python3 - "$stdout_file" "$stderr_file" "$max_bytes" "$@" <<'PY'
import collections
import subprocess
import sys
import threading

stdout_file, stderr_file, max_bytes, *command = sys.argv[1:]
max_bytes = int(max_bytes)

class TailBuffer:
    def __init__(self, limit):
        self.limit = limit
        self.chunks = collections.deque()
        self.size = 0

    def append(self, chunk):
        if self.limit == 0:
            return
        self.chunks.append(chunk)
        self.size += len(chunk)
        while self.size > self.limit:
            removed = self.chunks.popleft()
            excess = self.size - self.limit
            if len(removed) > excess:
                self.chunks.appendleft(removed[excess:])
                self.size -= excess
            else:
                self.size -= len(removed)

    def write_to(self, path):
        with open(path, "wb") as output:
            output.write(b"".join(self.chunks))

def drain(stream, buffer):
    while True:
        chunk = stream.read(65536)
        if not chunk:
            return
        buffer.append(chunk)

try:
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
except OSError as error:
    open(stdout_file, "wb").close()
    with open(stderr_file, "w", encoding="utf-8") as output:
        print(error, file=output)
    sys.exit(127)

stdout_buffer = TailBuffer(max_bytes)
stderr_buffer = TailBuffer(max_bytes)
threads = [
    threading.Thread(target=drain, args=(process.stdout, stdout_buffer)),
    threading.Thread(target=drain, args=(process.stderr, stderr_buffer)),
]
for thread in threads:
    thread.start()
status = process.wait()
for thread in threads:
    thread.join()
stdout_buffer.write_to(stdout_file)
stderr_buffer.write_to(stderr_file)
sys.exit(status if status >= 0 else 128 - status)
PY
}

render_fenced_text() {
  local input_file="$1" max_bytes="$2"
  python3 - "$input_file" "$max_bytes" <<'PY'
import re
import sys
from pathlib import Path

input_file, max_bytes = sys.argv[1:]
content = Path(input_file).read_bytes().decode("utf-8", errors="replace").encode("utf-8")

# この出力は常にrender_promptの{{CHECKS}}経由でテンプレートへ埋め込まれ、
# そこでuntrustedタグの終了マーカーがエスケープされるため、ここでは行わない。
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

output = render(content)
sys.stdout.buffer.write(output)
PY
}

run_reviewer() {
  local reviewer="$1" prompt="$2"
  case "$reviewer" in
    claude)
      check_deadline "$claude_timeout"
      run_claude_readonly <"$prompt"
      ;;
    codex)
      check_deadline "$codex_timeout"
      timeout --kill-after=30s "$codex_timeout" codex exec --sandbox read-only -C "$repo_root" - <"$prompt"
      ;;
    *)
      printf 'Unsupported implementation reviewer: %s\n' "$reviewer" >&2
      return 2
      ;;
  esac
}

run_claude_readonly() {
  env CLAUDE_CODE_OAUTH_TOKEN="$claude_token" timeout --kill-after=30s "$claude_timeout" \
    claude -p --output-format text \
    --allowedTools 'Read,Grep,Glob,Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git status:*),Bash(rtk git diff:*),Bash(rtk git log:*),Bash(rtk git show:*),Bash(rtk git status:*)' \
    --disallowedTools 'Edit,Write,NotebookEdit,Agent,Skill,WebFetch,WebSearch,EnterPlanMode,ExitPlanMode'
}

stage_implementation_changes() {
  # .agent-run と .agent-input は workflow が .git/info/exclude で無視させる。
  # 無視済みディレクトリを git add の除外 pathspec で名指しすると Git が
  # 「ignored by .gitignore」として exit 1 を返すため、pathspec 除外は使わず index から外す。
  git add -A
  git reset --quiet -- .agent-run .agent-input
}

collect_checks_and_diff() {
  local stage_suffix="${1:-}"
  phase="lint, test, and build checks${stage_suffix}"
  run_logged "$run_dir/trusted-checks.log" "$run_dir/trusted-checks.err" run_trusted_checks

  phase="untrusted working-tree checks${stage_suffix}"
  local untrusted_status=0
  run_untrusted_checks "$run_dir/untrusted-checks.log" "$run_dir/untrusted-checks.err" || untrusted_status=$?
  cp "$run_dir/untrusted-checks.log" "$run_dir/current.log"
  cp "$run_dir/untrusted-checks.err" "$run_dir/current.err"

  {
    printf '%s\n\n' '## Trusted checks (authoritative)'
    printf '%s\n\n' 'These checks use scripts from the trusted default branch and gate the workflow.'
    printf 'Exit status: 0\n\n'
    render_fenced_text "$run_dir/trusted-checks.log" 30000
    if [[ -s "$run_dir/trusted-checks.err" ]]; then
      printf '\nStandard error:\n\n'
      render_fenced_text "$run_dir/trusted-checks.err" 30000
    fi

    printf '\n%s\n\n' '## Untrusted checks (advisory)'
    printf '%s\n\n' 'These checks use working-tree scripts in a read-only, network-isolated sandbox and do not gate the workflow.'
    printf 'Exit status: %s\n\n' "$untrusted_status"
    render_fenced_text "$run_dir/untrusted-checks.log" 30000
    if [[ -s "$run_dir/untrusted-checks.err" ]]; then
      printf '\nStandard error:\n\n'
      render_fenced_text "$run_dir/untrusted-checks.err" 30000
    fi
  } >"$run_dir/checks.md"

  stage_implementation_changes
  git diff --cached --no-ext-diff --binary "$trusted_default_sha" -- . "${agent_run_exclude_pathspec[@]}" >"$run_dir/implementation.diff"
  test -s "$run_dir/implementation.diff"
}

implementation_review_with_fix() {
  local reviewer="$1" label review_template review_prompt review_file review_snapshot
  case "$reviewer" in
    claude) label="Claude"; review_template=.github/agent-prompts/claude-implementation-review.md ;;
    codex) label="Codex"; review_template=.github/agent-prompts/codex-implementation-review.md ;;
    *)
      printf 'Unsupported implementation reviewer: %s\n' "$reviewer" >&2
      return 2
      ;;
  esac
  review_prompt="$run_dir/$reviewer-review-prompt.md"
  review_file="$run_dir/$reviewer-review.md"

  phase="$label implementation review"
  render_prompt "$review_template" "$review_prompt" \
    "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" \
    "DIFF=$run_dir/implementation.diff" "CHECKS=$run_dir/checks.md"
  run_logged "$review_file" "$run_dir/$reviewer-review.err" run_reviewer "$reviewer" "$review_prompt"
  if require_verdict PASS "$review_file"; then
    return 0
  fi
  require_verdict FAIL "$review_file" || reject_invalid_verdict "$review_file" "PASS or FAIL"

  # Keep the original findings outside Codex's workspace-write area. All run
  # artifacts are staged outside the workspace until no writer remains.
  review_snapshot="$trusted_checks_root/$reviewer-review.md"
  cp "$review_file" "$review_snapshot"
  chmod 400 "$review_snapshot"

  cp "$run_dir/implementation.diff" "$run_dir/implementation-before-$reviewer-fix.diff"
  phase="Codex fix for $label review findings"
  local fix_prompt="$run_dir/$reviewer-fix-prompt.md"
  render_prompt .github/agent-prompts/codex-implementation-fix.md "$fix_prompt" \
    "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" "REVIEW=$review_snapshot"
  check_deadline "$codex_timeout"
  run_logged "$run_dir/$reviewer-fix.md" "$run_dir/$reviewer-fix.err" \
    timeout --kill-after=30s "$codex_timeout" codex exec --sandbox workspace-write -C "$repo_root" - <"$fix_prompt"

  collect_checks_and_diff " after the $label review fix"

  failed_reviewers+=("$reviewer")
}

confirm_review_fix() {
  local reviewer="$1" label
  case "$reviewer" in
    claude) label="Claude" ;;
    codex) label="Codex" ;;
    *)
      printf 'Unsupported implementation reviewer: %s\n' "$reviewer" >&2
      return 2
      ;;
  esac

  phase="$label confirmation of the review fix"
  local confirm_prompt="$run_dir/$reviewer-fix-confirm-prompt.md"
  local confirm_file="$run_dir/$reviewer-fix-confirm.md"
  render_prompt .github/agent-prompts/implementation-fix-confirmation.md "$confirm_prompt" \
    "FINDINGS=$trusted_checks_root/$reviewer-review.md" \
    "DIFF=$run_dir/implementation.diff" "CHECKS=$run_dir/checks.md"
  run_logged "$confirm_file" "$run_dir/$reviewer-fix-confirm.err" run_reviewer "$reviewer" "$confirm_prompt"
  if require_verdict PASS "$confirm_file"; then
    return 0
  fi
  if require_verdict FAIL "$confirm_file"; then
    failure_reason="$label review-fix confirmation returned FAIL; findings remain unresolved. See the output below."
    return 1
  fi
  reject_invalid_verdict "$confirm_file" "PASS or FAIL"
}

compose_fix_rounds() {
  local reviewer label
  local found=false
  for reviewer in claude codex; do
    case "$reviewer" in
      claude) label="Claude" ;;
      codex) label="Codex" ;;
    esac
    if [[ -f "$run_dir/$reviewer-fix-confirm.md" ]]; then
      found=true
      printf '### %s review fix\n\n' "$label"
      cat "$run_dir/$reviewer-fix.md"
      printf '\n\n### %s confirmation\n\n' "$label"
      cat "$run_dir/$reviewer-fix-confirm.md"
      printf '\n\n'
    fi
  done
  if [[ "$found" == false ]]; then
    printf '%s\n' 'No fix round was needed; both reviews passed on the first attempt.'
  fi
}

verify_commit_phase() {
  local head_before="$1" head_after subject commit_count parent

  git diff --no-ext-diff --binary "$trusted_default_sha" -- \
    . "${agent_run_exclude_pathspec[@]}" >"$run_dir/commit-phase.diff"
  if ! cmp -s "$run_dir/implementation.diff" "$run_dir/commit-phase.diff"; then
    printf 'The commit phase changed the reviewed implementation diff.\n' >&2
    false
  fi

  head_after="$(git rev-parse HEAD)"
  if [[ "$head_after" == "$head_before" ]]; then
    printf 'Warning: the commit phase did not create a commit; the publisher will commit with the fallback message.\n' >&2
    return 0
  fi

  commit_count="$(git rev-list --count "$head_before..$head_after")"
  subject="$(git log -1 --format=%s)"
  parent="$(git rev-parse "$head_after^")"
  if [[ "$commit_count" == 1 ]] &&
    [[ "$parent" == "$head_before" ]] &&
    [[ -z "$(git status --porcelain -- . "${agent_run_exclude_pathspec[@]}")" ]] &&
    [[ "$subject" =~ ^[a-z]+(\([^\(\)]+\))?!?:\ .+ ]]; then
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

test -s "$run_dir/issue.md"

phase="Codex read-only sandbox preflight"
run_logged "$run_dir/sandbox-read-only.log" "$run_dir/sandbox-read-only.err" \
  codex sandbox -c 'sandbox_mode="read-only"' -- /bin/true

phase="Codex workspace-write sandbox preflight"
run_logged "$run_dir/sandbox-workspace-write.log" "$run_dir/sandbox-workspace-write.err" \
  codex sandbox -c 'sandbox_mode="workspace-write"' -- /bin/true

phase="Claude implementation planning"
render_prompt .github/agent-prompts/claude-plan.md "$run_dir/plan-prompt.md" "ISSUE=$run_dir/issue.md"
check_deadline "$claude_timeout"
run_logged "$run_dir/plan.md" "$run_dir/plan.err" \
  run_claude_readonly <"$run_dir/plan-prompt.md"
test -s "$run_dir/plan.md"

phase="Codex plan review"
render_prompt .github/agent-prompts/codex-plan-review.md "$run_dir/plan-review-prompt.md" \
  "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/plan.md"
check_deadline "$codex_timeout"
run_logged "$run_dir/plan-review.md" "$run_dir/plan-review.err" \
  timeout --kill-after=30s "$codex_timeout" codex exec --sandbox read-only -C "$repo_root" - <"$run_dir/plan-review-prompt.md"
if ! require_verdict PASS "$run_dir/plan-review.md"; then
  require_verdict REVISE "$run_dir/plan-review.md" || reject_invalid_verdict "$run_dir/plan-review.md" "PASS or REVISE"
fi

if require_verdict PASS "$run_dir/plan-review.md"; then
  cp "$run_dir/plan.md" "$run_dir/final-plan.md"
else
  phase="Claude final planning"
  render_prompt .github/agent-prompts/claude-final-plan.md "$run_dir/final-plan-prompt.md" \
    "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/plan.md" "REVIEW=$run_dir/plan-review.md"
  check_deadline "$claude_timeout"
  run_logged "$run_dir/final-plan.md" "$run_dir/final-plan.err" \
    run_claude_readonly <"$run_dir/final-plan-prompt.md"
  test -s "$run_dir/final-plan.md"
fi

phase="Codex implementation"
render_prompt .github/agent-prompts/codex-implement.md "$run_dir/implementation-prompt.md" \
  "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md"
check_deadline "$codex_timeout"
run_logged "$run_dir/implementation.md" "$run_dir/implementation.err" \
  timeout --kill-after=30s "$codex_timeout" codex exec --sandbox workspace-write -C "$repo_root" - <"$run_dir/implementation-prompt.md"
implementation_status="$(git status --porcelain=v1 --untracked-files=all -- . "${agent_run_exclude_pathspec[@]}")"
if [[ -z "$implementation_status" ]] && git diff --quiet "$trusted_default_sha" -- . "${agent_run_exclude_pathspec[@]}"; then
  if require_verdict UNCHANGED "$run_dir/implementation.md"; then
    stop_run 'Codex reported that the issue is already implemented; no changes were made relative to the trusted default.' "$run_dir/implementation.md"
  fi
  stop_run 'No implementation changes exist relative to the trusted default, though Codex did not report `VERDICT: UNCHANGED`. Review the report below; if this is unexpected, provide more specific instructions on the issue.' "$run_dir/implementation.md"
fi

collect_checks_and_diff
failed_reviewers=()
implementation_review_with_fix claude
implementation_review_with_fix codex
for reviewer in "${failed_reviewers[@]}"; do
  confirm_review_fix "$reviewer"
done

phase="Claude pull request description"
git show "$trusted_default_sha:.github/PULL_REQUEST_TEMPLATE.md" >"$run_dir/pr-template.md"
compose_fix_rounds >"$run_dir/fix-rounds.md"
render_prompt .github/agent-prompts/claude-pr-body.md "$run_dir/pr-body-prompt.md" \
  "TEMPLATE=$run_dir/pr-template.md" "ISSUE=$run_dir/issue.md" "PLAN=$run_dir/final-plan.md" \
  "DIFF=$run_dir/implementation.diff" "IMPLEMENTATION=$run_dir/implementation.md" \
  "CHECKS=$run_dir/checks.md" "CLAUDE_REVIEW=$run_dir/claude-review.md" \
  "CODEX_REVIEW=$run_dir/codex-review.md" "FIX_ROUNDS=$run_dir/fix-rounds.md"
check_deadline "$claude_timeout"
if ! run_logged "$run_dir/pr-body.md" "$run_dir/pr-body.err" \
  run_claude_readonly <"$run_dir/pr-body-prompt.md" ||
  ! is_usable_pr_body "$run_dir/pr-body.md"; then
  printf 'Warning: the pull request description phase did not produce a usable body; the publisher will use the fallback.\n' >&2
fi

phase="Claude commit"
git config user.name "agent-implement[bot]"
git config user.email "agent-implement[bot]@users.noreply.github.com"
printf '%s\n' "$ISSUE_NUMBER" >"$run_dir/issue-number.txt"
render_prompt .github/agent-prompts/claude-commit.md "$run_dir/commit-prompt.md" \
  "ISSUE_NUMBER=$run_dir/issue-number.txt" "ISSUE=$run_dir/issue.md"
head_before="$(git rev-parse HEAD)"
check_deadline "$claude_timeout"
if ! run_logged "$run_dir/commit.md" "$run_dir/commit.err" \
  run_claude_commit -p --output-format text \
    --allowedTools 'Skill,Read,Grep,Glob,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git add:*),Bash(git commit:*),Bash(rtk git status:*),Bash(rtk git diff:*),Bash(rtk git log:*),Bash(rtk git add:*),Bash(rtk git commit:*)' \
    --disallowedTools 'Edit,Write,NotebookEdit,Agent,WebFetch,WebSearch' \
    <"$run_dir/commit-prompt.md"; then
  printf 'Warning: the commit phase failed; the publisher will commit with the fallback message.\n' >&2
fi
verify_commit_phase "$head_before"

materialize_run_artifacts

trap - ERR
