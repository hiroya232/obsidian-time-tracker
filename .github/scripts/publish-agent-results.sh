#!/usr/bin/env bash
set -Eeuo pipefail

: "${ISSUE_NUMBER:?}"
: "${GITHUB_REPOSITORY:?}"
: "${GH_TOKEN:?}"
: "${AGENT_RESULT:?}"
: "${DEFAULT_BRANCH:?}"
: "${AGENT_MENTION_USER:?}"
: "${GITHUB_RUN_ID:?}"

run_dir=.agent-run
branch="agent/issue-$ISSUE_NUMBER"
github_server_url="${GITHUB_SERVER_URL:-https://github.com}"
phase="initialization"
pr_number=""
pr_url=""
run_url="$github_server_url/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

on_error() {
  local status=$?
  # The parent shell reports command-substitution failures once.
  if (( BASH_SUBSHELL > 0 )); then
    exit "$status"
  fi
  set +e
  trap - ERR
  local error_file="${RUNNER_TEMP:-.}/agent-publish-error.md"
  local log_url="${run_url:-${GITHUB_SERVER_URL:-${github_server_url:-https://github.com}}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}}"
  {
    printf '@%s 自動実装結果の公開に失敗しました。\n\n' "$AGENT_MENTION_USER"
    printf '失敗フェーズ: %s (exit %s)\n\n' "$phase" "$status"
    printf 'ログ: %s\n' "$log_url"
  } >"$error_file"
  if [[ -n "${pr_number:-}" ]]; then
    gh pr comment "$pr_number" --repo "$GITHUB_REPOSITORY" --body-file "$error_file" ||
      printf 'Warning: failed to post the publisher error pull request comment.\n' >&2
  elif ! gh issue comment "$ISSUE_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$error_file"; then
    printf 'Warning: failed to post the publisher error issue comment.\n' >&2
  fi
  exit "$status"
}

trap on_error ERR

comment_artifact() {
  local description="$1" file="$2"
  [[ -s "$file" ]] || return 0
  {
    printf '@%s %s\n\n' "$AGENT_MENTION_USER" "$description"
    utf8_head "$file" 60000
  } >"$RUNNER_TEMP/agent-comment.md"
  if ! gh issue comment "$ISSUE_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$RUNNER_TEMP/agent-comment.md"; then
    printf 'Warning: failed to post the issue comment.\n' >&2
  fi
  return 0
}

utf8_head() {
  local file="$1" limit="$2"
  python3 - "$file" "$limit" <<'PY'
from pathlib import Path
import sys

path, limit = sys.argv[1], int(sys.argv[2])
with Path(path).open("rb") as source:
    data = source.read(limit)
    truncated = source.read(1) != b""
if truncated:
    data = data[:limit].decode("utf-8", errors="ignore").encode("utf-8")
sys.stdout.buffer.write(data)
PY
}

have_implementation_diff() { [[ -s "$run_dir/implementation.diff" ]]; }

if [[ "$AGENT_RESULT" != success ]] && ! have_implementation_diff; then
  phase="reporting workflow failure"
  if [[ ! -s "$run_dir/failure.md" ]]; then
    mkdir -p "$run_dir"
    printf 'The workflow failed before an AI phase produced diagnostics. Inspect the GitHub Actions job.\n' >"$run_dir/failure.md"
  fi
  {
    printf '\nログ: %s/%s/actions/runs/%s\n' "$github_server_url" "$GITHUB_REPOSITORY" "$GITHUB_RUN_ID"
  } >>"$run_dir/failure.md"
  comment_artifact "ワークフローが失敗しました。" "$run_dir/failure.md"
  exit 0
fi

if [[ -s "$run_dir/stopped.md" ]]; then
  phase="reporting stopped workflow"
  printf '\nログ: %s/%s/actions/runs/%s\n' "$github_server_url" "$GITHUB_REPOSITORY" "$GITHUB_RUN_ID" >>"$run_dir/stopped.md"
  comment_artifact "ワークフローを停止しました。" "$run_dir/stopped.md"
  exit 0
fi

: "${TRUSTED_DEFAULT_SHA:?}"

# A completed runner summary takes precedence over failures in later workflow steps.
agent_failed=true
if [[ -s "$run_dir/gate-summary.txt" ]]; then
  IFS= read -r gate_summary_header <"$run_dir/gate-summary.txt" || true
  if [[ "$gate_summary_header" == gate_failed=false ]]; then
    agent_failed=false
  fi
fi

gate_line() {
  local source="$run_dir/gate-summary.txt"
  [[ -s "$source" ]] || source="$run_dir/gate-results.tsv"
  [[ -s "$source" ]] || return 0
  awk -F'\t' -v name="$1" '$1 == name { line=$2 "\t" substr($3,1,120) "\t" substr($4,1,1200) } END { if (line != "") print line }' "$source"
}

render_gate_failure_reasons() {
  local gate line status detail reason any=false
  for gate in checks claude-review codex-review; do
    line="$(gate_line "$gate")"
    [[ -n "$line" ]] || continue
    IFS=$'\t' read -r status detail reason <<<"$line"
    [[ "$status" == fail ]] || continue
    printf -- '- %s: %s (%s)\n' "$gate" "${reason:-unknown}" "$detail"
    any=true
  done
  if [[ "$any" == false ]]; then
    printf -- '- unknown: runner gate summary is missing, invalid, or incomplete.\n'
  fi
}

sanitize_closing_references() {
  python3 -c '
import re
import sys

reference = re.compile(
    r"(?i)\b(close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b(\s*:?\s*)"
    r"((?:(?:[\w.-]+/[\w.-]+)?#\d+)|GH-\d+|https://github\.com/[^\s/]+/(?:issues|pull)/\d+)"
)
parts = re.split(r"(`[^`\n]*`)", sys.stdin.read())
for index in range(0, len(parts), 2):
    parts[index] = reference.sub(
        lambda match: match.group(1) + match.group(2) + "`" + match.group(3) + "`",
        parts[index],
    )
sys.stdout.write("".join(parts))
'
}

gate_failure_trailer_marker='<!-- agent-implement:gate-failure-trailer -->'

strip_gate_failure_trailer() {
  python3 -c '
import re
import sys

marker = sys.argv[1]
text = sys.stdin.read()

# The old publisher had no marker; constrain its compatibility match to the
# exact gate lines and Actions log URL shape that it generated.
failure_line = r"- (?:checks|claude-review|codex-review): [^\n]* \([^\n]*\)\n"
ordered_failure_lines = (
    rf"(?={failure_line})"
    rf"(?:- checks: [^\n]* \([^\n]*\)\n)?"
    rf"(?:- claude-review: [^\n]* \([^\n]*\)\n)?"
    rf"(?:- codex-review: [^\n]* \([^\n]*\)\n)?"
)
unknown_line = re.escape(
    "- unknown: runner gate summary is missing, invalid, or incomplete.\n"
)
legacy_body = (
    rf"失敗理由:\n(?:{ordered_failure_lines}|{unknown_line})"
    r"\nログ: https?://[^\s]+/actions/runs/[0-9]+\n*"
)

marker_line = "\n" + marker + "\n"
marker_index = text.rfind(marker_line)
if marker_index >= 0:
    trailer = text[marker_index:]
    if re.fullmatch(rf"\n{re.escape(marker)}\n{legacy_body}", trailer):
        text = text[:marker_index]
elif marker not in text:
    legacy_match = re.search(rf"\n{legacy_body}\Z", text)
    if legacy_match:
        text = text[:legacy_match.start()]
sys.stdout.write(text)
' "$gate_failure_trailer_marker"
}

render_gate_failure_trailer() {
  {
    printf '\n%s\n失敗理由:\n' "$gate_failure_trailer_marker"
    render_gate_failure_reasons
    printf '\nログ: %s\n' "$run_url"
  } | sanitize_closing_references
}

render_gate_results_section() {
  local gate line status detail reason
  printf '## 実行結果  \n\n'
  for gate in checks claude-review codex-review; do
    line="$(gate_line "$gate")"
    if [[ -z "$line" ]]; then
      printf -- '- %s: not executed (unknown)  \n' "$gate"
      continue
    fi
    IFS=$'\t' read -r status detail reason <<<"$line"
    # Keep generated diagnostics in inline code so they cannot close other issues.
    detail="${detail//\`/}"
    reason="${reason//\`/}"
    case "$status" in
      pass) printf -- '- %s: PASS  \n' "$gate" ;;
      fail) printf -- '- %s: FAIL (`%s`; `%s`)  \n' "$gate" "$detail" "$reason" ;;
      skip) printf -- '- %s: skipped (`%s`; `%s`)  \n' "$gate" "$detail" "$reason" ;;
      *) printf -- '- %s: unknown  \n' "$gate" ;;
    esac
  done
}

needs_attention_label="agent:needs-attention"
draft_supported=true
pr_is_draft=false

draft_unsupported() {
  grep -Eqi 'draft pull requests? (is|are) not supported|draft pull requests?.*(not supported|unsupported)' "$1"
}

apply_pr_draft_state() {
  local number="$1" desired="$2" err_file="$RUNNER_TEMP/agent-pr-ready.err"
  if [[ "$desired" == draft ]]; then
    [[ "$pr_is_draft" == true ]] && return 0
    if gh pr ready "$number" --repo "$GITHUB_REPOSITORY" --undo 2>"$err_file"; then
      pr_is_draft=true
    elif draft_unsupported "$err_file"; then
      draft_supported=false
    else
      cat "$err_file" >&2
      return 1
    fi
  elif [[ "$pr_is_draft" == true ]]; then
    if gh pr ready "$number" --repo "$GITHUB_REPOSITORY" 2>"$err_file"; then
      pr_is_draft=false
    else
      cat "$err_file" >&2
      return 1
    fi
  fi
  return 0
}

manage_needs_attention_label() {
  local number="$1" action="$2"
  if [[ "$action" == add ]]; then
    gh label create "$needs_attention_label" --repo "$GITHUB_REPOSITORY" --color B60205 \
      --description 'agent-implement failure published without Draft PR support' 2>/dev/null || true
    gh pr edit "$number" --repo "$GITHUB_REPOSITORY" --add-label "$needs_attention_label"
  else
    gh pr edit "$number" --repo "$GITHUB_REPOSITORY" --remove-label "$needs_attention_label" 2>/dev/null || true
  fi
}


actual_branch="$(git branch --show-current)"
phase="branch validation"
if [[ "$actual_branch" != "$branch" ]]; then
  printf 'Expected branch `%s`, but checked out `%s`; refusing to commit.\n' "$branch" "${actual_branch:-DETACHED HEAD}" >&2
  false
fi

existing_pr=""
pr_state=""
phase="existing pull request lookup"
pr_list_line="$(gh pr list --repo "$GITHUB_REPOSITORY" --head "$branch" --state all \
  --json number,state,isDraft --jq '.[0] | select(.) | [.number, .state, .isDraft] | @tsv')"
if [[ -n "$pr_list_line" ]]; then
  IFS=$'\t' read -r existing_pr pr_state pr_is_draft <<<"$pr_list_line"
fi
if [[ -n "$existing_pr" ]]; then
  if [[ "$pr_state" == MERGED ]]; then
    mkdir -p "$run_dir"
    printf 'A pull request for `%s` is already merged; no commit or push was performed.\n' "$branch" >"$run_dir/failure.md"
    comment_artifact "ワークフローを停止しました。" "$run_dir/failure.md"
    exit 0
  fi
fi

pr_body_limit=60000
agent_body_limit=20000
review_note_limit=4000

compose_agent_body() {
  local agent_file="$1" body_out="$2" notes_out="$3"
  python3 - "$agent_file" "$body_out" "$notes_out" "$ISSUE_NUMBER" "$agent_body_limit" "$review_note_limit" <<'PY'
from pathlib import Path
import re
import sys

agent_path, body_path, notes_path, issue_number, body_limit, notes_limit = sys.argv[1:]
body_limit, notes_limit = int(body_limit), int(notes_limit)
fallback = (
    f"## 概要\n\nIssue #{issue_number} を実装します。"
    "実装の詳細は `.agent-run/` のワークフロー成果物を参照してください。\n\n"
    "## 検証\n\n- [ ] 差分の人間によるレビュー\n\n"
    "## 要確認項目\n\n- 差分の人間によるレビュー\n"
)
source = Path(agent_path).read_text(encoding="utf-8") if Path(agent_path).is_file() else ""

def unfenced_lines(text):
    fence = None
    for line in text.splitlines(keepends=True):
        fence_match = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", line)
        if fence_match:
            marker, suffix = fence_match.groups()
            if fence is None:
                fence = (marker[0], len(marker))
            elif marker[0] == fence[0] and len(marker) >= fence[1] and not suffix.strip():
                fence = None
            yield line, False
            continue
        yield line, fence is None

def find_sections(text):
    sections = []
    offset = 0
    for line, is_unfenced in unfenced_lines(text):
        match = re.match(r"^## (.+?)\s*$", line) if is_unfenced else None
        if match:
            sections.append((offset, offset + len(line), match.group(1).strip()))
        offset += len(line)
    return sections

def has_valid_review_notes(text):
    return text == "- なし" or any(
        re.match(r"^[-*+]\s+\S", line)
        for line, is_unfenced in unfenced_lines(text)
        if is_unfenced
    )

def split_body_and_notes(text):
    sections = find_sections(text)
    body_sections = []
    notes = ""
    for index, section in enumerate(sections):
        start, end, title = section
        next_start = sections[index + 1][0] if index + 1 < len(sections) else len(text)
        content = text[end:next_start]
        if title == "関連":
            continue
        if title == "要確認項目":
            notes = content.strip()
            continue
        body_sections.append(text[start:next_start].strip())
    return "\n\n".join(section for section in body_sections if section), notes

def has_usable_review_notes(text):
    sections = find_sections(text)
    notes_section = next(
        ((index, section) for index, section in enumerate(sections) if section[2] == "要確認項目"),
        None,
    )
    if notes_section is None:
        return False
    notes_index, (_, notes_end, _) = notes_section
    notes_start = sections[notes_index + 1][0] if notes_index + 1 < len(sections) else len(text)
    return notes_index == len(sections) - 1 and has_valid_review_notes(text[notes_end:notes_start].strip())

if not has_usable_review_notes(source):
    print("Warning: the pull request description was unusable; using the fallback body.", file=sys.stderr)
    source = fallback
body, notes = split_body_and_notes(source)
if not re.search(r"^## 概要\s*$", body, re.MULTILINE):
    print("Warning: the pull request description was unusable; using the fallback body.", file=sys.stderr)
    body, _ = split_body_and_notes(fallback)
if notes.strip() in ("", "- なし"):
    notes = ""

reference = re.compile(
    r"(?i)\b(close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b(\s*:?\s*)"
    r"((?:(?:[\w.-]+/[\w.-]+)?#\d+)|GH-\d+|https://github\.com/[^\s/]+/(?:issues|pull)/\d+)"
)
def sanitize(text):
    pieces = re.split(r"(`[^`\n]*`)", text)
    for index in range(0, len(pieces), 2):
        pieces[index] = reference.sub(lambda match: match.group(1) + match.group(2) + "`" + match.group(3) + "`", pieces[index])
    return "".join(pieces)

def limit_text(text, limit):
    data = text.encode("utf-8")
    if len(data) <= limit:
        return text
    notice = "\n\n[Output truncated; full output remains in workflow artifacts.]\n"
    available = max(0, limit - len(notice.encode("utf-8")))
    shortened = data[:available].decode("utf-8", errors="ignore")
    active_fence = None
    for line in shortened.splitlines():
        fence_match = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", line)
        if not fence_match:
            continue
        marker, suffix = fence_match.groups()
        if active_fence is None:
            active_fence = marker
        elif marker[0] == active_fence[0] and len(marker) >= len(active_fence) and not suffix.strip():
            active_fence = None
    if active_fence is not None:
        closing_fence = "\n" + active_fence
        available = max(0, limit - len(notice.encode("utf-8")) - len(closing_fence.encode("utf-8")))
        shortened = data[:available].decode("utf-8", errors="ignore")
        active_fence = None
        for line in shortened.splitlines():
            fence_match = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", line)
            if not fence_match:
                continue
            marker, suffix = fence_match.groups()
            if active_fence is None:
                active_fence = marker
            elif marker[0] == active_fence[0] and len(marker) >= len(active_fence) and not suffix.strip():
                active_fence = None
        if active_fence is not None:
            shortened += "\n" + active_fence
    return shortened + notice

body = limit_text(sanitize(body).strip() + "\n", body_limit)
notes = limit_text(sanitize(notes).strip() + "\n", notes_limit) if notes else ""
Path(body_path).write_text(body, encoding="utf-8")
Path(notes_path).write_text(notes, encoding="utf-8")
PY
}

commit_type_from_head() {
  local default_sha="$1" subject pattern
  if [[ "$(git rev-parse HEAD)" == "$default_sha" ]]; then
    printf 'feat\n'
    return 0
  fi
  subject="$(git log -1 --format=%s)"
  pattern='^([a-z]+)(\([^()]+\))?!?: '
  if [[ "$subject" =~ $pattern ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    printf 'feat\n'
  fi
}

format_pr_title() {
  local type="$1" title="$2" number="$3"
  title="${title//$'\r'/}"
  title="${title//$'\n'/ }"
  printf '%s: %s (#%s)\n' "$type" "$title" "$number"
}

render_pr_title() {
  local output_file="$1" issue_title type
  type="$(commit_type_from_head "$TRUSTED_DEFAULT_SHA")"
  if issue_title="$(gh api "repos/$GITHUB_REPOSITORY/issues/$ISSUE_NUMBER" --jq .title)"; then
    format_pr_title "$type" "$issue_title" "$ISSUE_NUMBER" >"$output_file"
  else
    printf 'Warning: failed to retrieve the issue title; using the fallback PR title.\n' >&2
    format_pr_title "$type" "implement issue #$ISSUE_NUMBER" "$ISSUE_NUMBER" >"$output_file"
  fi
}

render_review_comment() {
  local notes_file="$1" checks_status_input="$2" sensitive_files="$3" test_files="$4"
  local deleted_tests="$5" skipped_phases="$6" review_files="$7" output_file="$8"
  local checks_status="$checks_status_input" checks_attempts=3 has_items=false review_file first
  local log_url="${run_url:-${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID}"
  local review_heading=false
  local mention_printed=false
  local -a review_paths=()

  if [[ -f "$checks_status_input" ]]; then
    checks_status="$(<"$checks_status_input")"
  fi
  if [[ -s "$run_dir/checks-fix-attempts.txt" ]]; then
    checks_attempts="$(<"$run_dir/checks-fix-attempts.txt")"
  fi
  if [[ -d "$review_files" ]]; then
    review_paths=("$review_files/claude-review.md" "$review_files/codex-review.md")
  elif [[ -n "$review_files" ]]; then
    while IFS= read -r review_file; do
      [[ -n "$review_file" ]] && review_paths+=("$review_file")
    done < <(printf '%s\n' "$review_files" | tr ':' '\n')
  fi

  {
    if [[ -s "$notes_file" ]]; then
      printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
      mention_printed=true
      cat "$notes_file"
      has_items=true
    fi
    if [[ "$checks_status" == SKIPPED ]]; then
      if [[ "$mention_printed" == false ]]; then
        printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
        mention_printed=true
      fi
      printf '\nチェック未実行（時間予算のため省略）  \n'
      has_items=true
    elif [[ "$checks_status" != 0 ]]; then
      if [[ "$mention_printed" == false ]]; then
        printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
        mention_printed=true
      fi
      if [[ "$checks_attempts" =~ ^[0-9]+$ && "$checks_attempts" -ge 3 ]]; then
        printf '\nチェック失敗のまま（修正 3 回を使い切り、exit %s）  \n' "$checks_status"
      else
        printf '\nチェック失敗のまま（修正 %s 回後、exit %s）  \n' "$checks_attempts" "$checks_status"
      fi
      has_items=true
    fi
    if [[ -s "$skipped_phases" || ( -n "$skipped_phases" && "${skipped_phases##*/}" != skipped-phases.md ) ]]; then
      if [[ "$mention_printed" == false ]]; then
        printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
        mention_printed=true
      fi
      printf '\n省略されたフェーズ:  \n'
      if [[ -f "$skipped_phases" ]]; then
        cat "$skipped_phases"
      else
        printf '%s\n' "$skipped_phases"
      fi
      has_items=true
    fi
    for review_file in "${review_paths[@]}"; do
      if [[ ! -f "$review_file" ]]; then
        if [[ "$review_files" != "$run_dir" ]]; then
          if [[ "$mention_printed" == false ]]; then
            printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
            mention_printed=true
          fi
          if [[ "$review_heading" == false ]]; then
            printf '\n省略されたレビュー:  \n'
            review_heading=true
          fi
          printf -- '- `%s`: Review skipped\n' "${review_file##*/}"
          has_items=true
        fi
        continue
      fi
      first=""
      IFS= read -r first <"$review_file" || true
      if [[ "$first" == Review\ skipped:* ]]; then
        if [[ "$mention_printed" == false ]]; then
          printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
          mention_printed=true
        fi
        if [[ "$review_heading" == false ]]; then
          printf '\n省略されたレビュー:  \n'
          review_heading=true
        fi
        printf -- '- `%s`: %s\n' "${review_file##*/}" "$first"
        has_items=true
      fi
    done
    if [[ -s "$test_files" || -n "$test_files" && ! -f "$test_files" || -s "$deleted_tests" ]]; then
      if [[ "$mention_printed" == false ]]; then
        printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
        mention_printed=true
      fi
      printf '\nテストファイルの変更・削除:  \n'
      if [[ -s "$test_files" || -n "$test_files" && ! -f "$test_files" ]]; then
        printf '変更:\n'
        if [[ -f "$test_files" ]]; then
          sed 's/^/- `/; s/$/`/' "$test_files"
        else
          printf '%s\n' "$test_files" | sed 's/^/- `/; s/$/`/'
        fi
      fi
      if [[ -s "$deleted_tests" ]]; then
        printf '削除:\n'
        sed 's/^/- `/; s/$/`/' "$deleted_tests"
      fi
      has_items=true
    fi
    if [[ -s "$sensitive_files" || -n "$sensitive_files" && ! -f "$sensitive_files" ]]; then
      if [[ "$mention_printed" == false ]]; then
        printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
        mention_printed=true
      fi
      printf '\n設定・自動化ファイルの変更:  \n'
      if [[ -f "$sensitive_files" ]]; then
        sed 's/^/- `/; s/$/`/' "$sensitive_files"
      else
        printf '%s\n' "$sensitive_files" | sed 's/^/- `/; s/$/`/'
      fi
      has_items=true
    fi
    if [[ "$has_items" == false ]]; then
      printf '@%s 要確認項目はありません。  \n' "$AGENT_MENTION_USER"
    fi
    printf '\nログ: %s\n' "$log_url"
  } >"$output_file"
}

render_pr_body() {
  local output_file="$1" notes_file="$2"
  local raw_file="${output_file}.raw"
  local truncated_file="${output_file}.truncated"
  local footer_file="${output_file}.footer"
  local notice=$'\n\n[Output truncated at 60000 bytes; full output remains in workflow artifacts.]  \n\n'
  local notice_size footer_size head_limit body_size

  compose_agent_body "$run_dir/pr-body.md" "$raw_file" "$notes_file"
  awk '
    /^```/ { fenced = !fenced; print; next }
    fenced || /^$/ { print; next }
    { print $0 "  " }
  ' "$raw_file" >"$output_file"
  {
    printf '\n'
    render_gate_results_section
    printf '\n## 関連  \n\nCloses #%s  \n' "$ISSUE_NUMBER"
  } >"$footer_file"
  cat "$footer_file" >>"$output_file"

  body_size="$(wc -c <"$output_file")"
  if (( body_size > pr_body_limit )); then
    printf 'Generated pull request body exceeded %s bytes; truncating it.\n' "$pr_body_limit" >&2
    notice_size="$(printf '%s' "$notice" | wc -c)"
    footer_size="$(wc -c <"$footer_file")"
    head_limit=$((pr_body_limit - notice_size - footer_size))
    {
      utf8_head "$output_file" "$head_limit"
      printf '%s' "$notice"
      cat "$footer_file"
    } >"$truncated_file"
    mv "$truncated_file" "$output_file"
  fi

  rm -f -- "$raw_file" "$truncated_file" "$footer_file"
}

phase="rendering pull request title"
render_pr_title "$RUNNER_TEMP/agent-pr-title.txt"
pr_title="$(<"$RUNNER_TEMP/agent-pr-title.txt")"
phase="rendering pull request body"
render_pr_body "$RUNNER_TEMP/agent-pr.md" "$RUNNER_TEMP/agent-pr-notes.md"

reject_generated_workflows() {
  local workflow_paths workflow_path
  workflow_paths="$(
    {
      git diff --name-only "$TRUSTED_DEFAULT_SHA" -- .github/workflows
      git ls-files --others --exclude-standard -- .github/workflows
    } | LC_ALL=C sort -u
  )"
  [[ -z "$workflow_paths" ]] && return 0

  mkdir -p "$run_dir"
  {
    printf 'Generated changes include GitHub Actions workflow files that are not published automatically:\n\n'
    while IFS= read -r workflow_path; do
      printf -- '- `%s`\n' "$workflow_path"
    done <<<"$workflow_paths"
    printf '\nNo commit or push was performed. Submit workflow changes through a manually reviewed pull request.\n'
  } >"$run_dir/stopped.md"
  comment_artifact "ワークフローを停止しました。" "$run_dir/stopped.md"
  exit 0
}

phase="preparing branch changes"
git config user.name "agent-implement[bot]"
git config user.email "agent-implement[bot]@users.noreply.github.com"
phase="configuring Git authentication"
gh auth setup-git
git reset --quiet -- .
phase="checking generated workflows"
reject_generated_workflows
# .agent-run と .agent-input は workflow が .git/info/exclude で無視させる。
# 無視済みディレクトリを除外 pathspec で名指しすると Git が
# 「ignored by .gitignore」として exit 1 を返すため、pathspec 除外は使わず index から外す。
# APM デプロイ成果物 (.claude/ 等) は追跡対象だが、自動実装の diff には含めない。
git add -A -- . ':(exclude).claude' ':(exclude).codex' ':(exclude).agents' ':(exclude).mcp.json' \
  ':(exclude).github/agents' ':(exclude).github/instructions' ':(exclude).github/prompts' \
  ':(exclude).github/hooks' ':(exclude).github/skills'
git reset --quiet -- .agent-run .agent-input
phase="collecting changed file categories"
sensitive_files="$RUNNER_TEMP/agent-sensitive-files.txt"
test_files="$RUNNER_TEMP/agent-test-files.txt"
deleted_tests="$RUNNER_TEMP/agent-deleted-tests.txt"
git diff --cached --name-only "$TRUSTED_DEFAULT_SHA" -- \
  package.json package-lock.json npm-shrinkwrap.json .npmrc apm.yml apm.lock.yaml \
  '.devcontainer/**' '.github/**' 'scripts/**' '.eslintrc*' 'eslint.config.*' '.prettierrc*' \
  'jest.config.*' 'vitest.config.*' 'tsconfig*.json' 'biome.json*' '.dockerignore' 'Dockerfile*' \
  '.claude/**' '.codex/**' '.agents/**' '.mcp.json' >"$sensitive_files" || true
git diff --cached --name-only "$TRUSTED_DEFAULT_SHA" -- \
  'test/**' 'tests/**' '**/__tests__/**' '*.test.*' '*.spec.*' '**/*.test.*' '**/*.spec.*' >"$test_files" || true
git diff --cached --name-only --diff-filter=D "$TRUSTED_DEFAULT_SHA" -- \
  'test/**' 'tests/**' '**/__tests__/**' '*.test.*' '*.spec.*' '**/*.test.*' '**/*.spec.*' >"$deleted_tests" || true
if git diff --cached --quiet; then
  phase="creating fallback commit"
  if [[ "$(git rev-parse HEAD)" != "$TRUSTED_DEFAULT_SHA" ]]; then
    git log -1 --format=%B >"$RUNNER_TEMP/agent-existing-commit-message.txt"
    strip_gate_failure_trailer \
      <"$RUNNER_TEMP/agent-existing-commit-message.txt" \
      >"$RUNNER_TEMP/agent-commit-message.txt"
    if [[ "$agent_failed" == true ]]; then
      render_gate_failure_trailer >>"$RUNNER_TEMP/agent-commit-message.txt"
    fi
    if ! cmp -s "$RUNNER_TEMP/agent-existing-commit-message.txt" "$RUNNER_TEMP/agent-commit-message.txt"; then
      phase="normalizing gate result in existing commit message"
      git -c core.hooksPath=/dev/null commit --amend --no-verify -F "$RUNNER_TEMP/agent-commit-message.txt"
    else
      printf 'No new changes to commit; the existing commit message already reflects the gate result.\n'
    fi
  else
    printf 'No new changes to commit; updating the existing branch without an empty commit.\n'
  fi
else
  phase="creating implementation commit"
  {
    printf '%s\n' "$pr_title"
    if [[ "$agent_failed" == true ]]; then
      render_gate_failure_trailer
    fi
  } >"$RUNNER_TEMP/agent-commit-message.txt"
  git -c core.hooksPath=/dev/null commit --no-verify -F "$RUNNER_TEMP/agent-commit-message.txt"
fi
phase="pushing implementation branch"
git -c core.hooksPath=/dev/null push --no-verify --force-with-lease --set-upstream origin "HEAD:$branch"

if [[ -n "$existing_pr" ]]; then
  phase="updating pull request"
  pr_number="$existing_pr"
  pr_url="$github_server_url/$GITHUB_REPOSITORY/pull/$existing_pr"
  [[ "$pr_state" == OPEN ]] || gh pr reopen "$existing_pr" --repo "$GITHUB_REPOSITORY"
  gh pr edit "$existing_pr" --repo "$GITHUB_REPOSITORY" \
    --title "$pr_title" \
    --body-file "$RUNNER_TEMP/agent-pr.md"
else
  phase="creating pull request"
  create_args=(--repo "$GITHUB_REPOSITORY" --base "$DEFAULT_BRANCH" --head "$branch"
    --title "$pr_title" --body-file "$RUNNER_TEMP/agent-pr.md")
  if [[ "$agent_failed" == true ]]; then
    if pr_url="$(gh pr create "${create_args[@]}" --draft 2>"$RUNNER_TEMP/agent-pr-create.err")"; then
      pr_is_draft=true
    elif draft_unsupported "$RUNNER_TEMP/agent-pr-create.err"; then
      draft_supported=false
      pr_url="$(gh pr create "${create_args[@]}")"
      pr_is_draft=false
    else
      cat "$RUNNER_TEMP/agent-pr-create.err" >&2
      false
    fi
  else
    pr_url="$(gh pr create "${create_args[@]}")"
    pr_is_draft=false
  fi
  pr_number="${pr_url##*/}"
fi
phase="updating pull request draft state"
if [[ -n "$existing_pr" ]]; then
  if [[ "$agent_failed" == true ]]; then
    apply_pr_draft_state "$pr_number" draft
  else
    apply_pr_draft_state "$pr_number" ready
  fi
fi
phase="updating needs-attention label"
if [[ "$agent_failed" == true && "$draft_supported" == false ]]; then
  manage_needs_attention_label "$pr_number" add
elif [[ "$agent_failed" == false || "$pr_is_draft" == true ]]; then
  manage_needs_attention_label "$pr_number" remove
fi
phase="rendering pull request review comment"
checks_status=0
if [[ -s "$run_dir/checks-status.txt" ]]; then
  checks_status="$(<"$run_dir/checks-status.txt")"
fi
render_review_comment "$RUNNER_TEMP/agent-pr-notes.md" "$checks_status" \
  "$sensitive_files" "$test_files" "$deleted_tests" "$run_dir/skipped-phases.md" \
  "$run_dir" "$RUNNER_TEMP/agent-pr-comment.md"
if [[ "$agent_failed" == true ]]; then
  {
    printf '@%s 自動実装が失敗しましたが、' "$AGENT_MENTION_USER"
    if [[ "$draft_supported" == true && "$pr_is_draft" == true ]]; then
      printf '生成済みの差分は Draft PR として公開しています。\n\n'
    else
      printf 'Draft PR に対応していないため通常の PR として公開し、%s ラベルを付与しています。\n\n' "$needs_attention_label"
    fi
    printf '失敗理由:\n'
    render_gate_failure_reasons
    printf '\n'
    cat "$RUNNER_TEMP/agent-pr-comment.md"
  } >"$RUNNER_TEMP/agent-pr-comment-with-failure.md"
  mv "$RUNNER_TEMP/agent-pr-comment-with-failure.md" "$RUNNER_TEMP/agent-pr-comment.md"
fi
phase="posting pull request review comment"
if ! gh pr comment "$pr_number" --repo "$GITHUB_REPOSITORY" --body-file "$RUNNER_TEMP/agent-pr-comment.md"; then
  printf 'Warning: failed to post the pull request review comment.\n' >&2
fi
printf 'Pull request ready for human review: %s\n' "$pr_url"

trap - ERR
[[ "$agent_failed" == false ]]
