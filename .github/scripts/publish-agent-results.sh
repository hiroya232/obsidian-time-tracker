#!/usr/bin/env bash
set -euo pipefail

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
run_url="$github_server_url/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

on_error() {
  local status=$?
  set +e
  trap - ERR
  local error_file="${RUNNER_TEMP:-.}/agent-publish-error.md"
  local log_url="${run_url:-${GITHUB_SERVER_URL:-${github_server_url:-https://github.com}}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}}"
  {
    printf '@%s 自動実装結果の公開に失敗しました。\n\n' "$AGENT_MENTION_USER"
    printf '失敗フェーズ: %s (exit %s)\n\n' "$phase" "$status"
    printf 'ログ: %s\n' "$log_url"
  } >"$error_file"
  if ! gh issue comment "$ISSUE_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$error_file"; then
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

if [[ "$AGENT_RESULT" != success ]]; then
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
  --json number,state --jq '.[0] | select(.) | [.number, .state] | @tsv')"
if [[ -n "$pr_list_line" ]]; then
  IFS=$'\t' read -r existing_pr pr_state <<<"$pr_list_line"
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
  printf '\n## 関連  \n\nCloses #%s  \n' "$ISSUE_NUMBER" >>"$output_file"

  body_size="$(wc -c <"$output_file")"
  if (( body_size > pr_body_limit )); then
    printf 'Generated pull request body exceeded %s bytes; truncating it.\n' "$pr_body_limit" >&2
    printf '## 関連  \n\nCloses #%s  \n' "$ISSUE_NUMBER" >"$footer_file"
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
git add -A
git reset --quiet -- .agent-run .agent-input
phase="collecting changed file categories"
sensitive_files="$RUNNER_TEMP/agent-sensitive-files.txt"
test_files="$RUNNER_TEMP/agent-test-files.txt"
deleted_tests="$RUNNER_TEMP/agent-deleted-tests.txt"
git diff --cached --name-only "$TRUSTED_DEFAULT_SHA" -- \
  package.json package-lock.json npm-shrinkwrap.json .npmrc apm.yml apm.lock.yaml \
  '.devcontainer/**' '.github/**' 'scripts/**' '.eslintrc*' 'eslint.config.*' '.prettierrc*' \
  'jest.config.*' 'vitest.config.*' 'tsconfig*.json' 'biome.json*' '.dockerignore' 'Dockerfile*' >"$sensitive_files" || true
git diff --cached --name-only "$TRUSTED_DEFAULT_SHA" -- \
  'test/**' 'tests/**' '**/__tests__/**' '*.test.*' '*.spec.*' '**/*.test.*' '**/*.spec.*' >"$test_files" || true
git diff --cached --name-only --diff-filter=D "$TRUSTED_DEFAULT_SHA" -- \
  'test/**' 'tests/**' '**/__tests__/**' '*.test.*' '*.spec.*' '**/*.test.*' '**/*.spec.*' >"$deleted_tests" || true
if git diff --cached --quiet; then
  phase="creating fallback commit"
  printf 'No new changes to commit; updating the existing branch without an empty commit.\n'
else
  phase="creating implementation commit"
  git -c core.hooksPath=/dev/null commit --no-verify -m "$pr_title"
fi
phase="pushing implementation branch"
git -c core.hooksPath=/dev/null push --no-verify --force-with-lease --set-upstream origin "HEAD:$branch"

if [[ -n "$existing_pr" ]]; then
  phase="updating pull request"
  [[ "$pr_state" == OPEN ]] || gh pr reopen "$existing_pr" --repo "$GITHUB_REPOSITORY"
  gh pr edit "$existing_pr" --repo "$GITHUB_REPOSITORY" \
    --title "$pr_title" \
    --body-file "$RUNNER_TEMP/agent-pr.md"
  pr_url="$github_server_url/$GITHUB_REPOSITORY/pull/$existing_pr"
  pr_number="$existing_pr"
else
  phase="creating pull request"
  pr_url="$(gh pr create --repo "$GITHUB_REPOSITORY" --base "$DEFAULT_BRANCH" --head "$branch" \
    --title "$pr_title" --body-file "$RUNNER_TEMP/agent-pr.md")"
  pr_number="${pr_url##*/}"
fi
phase="rendering pull request review comment"
checks_status=0
if [[ -s "$run_dir/checks-status.txt" ]]; then
  checks_status="$(<"$run_dir/checks-status.txt")"
fi
render_review_comment "$RUNNER_TEMP/agent-pr-notes.md" "$checks_status" \
  "$sensitive_files" "$test_files" "$deleted_tests" "$run_dir/skipped-phases.md" \
  "$run_dir" "$RUNNER_TEMP/agent-pr-comment.md"
phase="posting pull request review comment"
if ! gh pr comment "$pr_number" --repo "$GITHUB_REPOSITORY" --body-file "$RUNNER_TEMP/agent-pr-comment.md"; then
  printf 'Warning: failed to post the pull request review comment.\n' >&2
fi
printf 'Pull request ready for human review: %s\n' "$pr_url"
