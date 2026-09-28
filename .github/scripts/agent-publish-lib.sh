#!/usr/bin/env bash
# commit-and-push.sh と publish-agent-results.sh が共有するヘルパー。
# 両エントリポイントから、自身の位置基準で source する。

run_dir=.agent-run
branch="agent/issue-$ISSUE_NUMBER"
github_server_url="${GITHUB_SERVER_URL:-https://github.com}"
run_url="$github_server_url/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
phase="initialization"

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

# 完了済みのgate集計は、後段のワークフローステップの失敗より優先する。
compute_agent_failed() {
  agent_failed=true
  if [[ -s "$run_dir/gate-summary.txt" ]]; then
    IFS= read -r gate_summary_header <"$run_dir/gate-summary.txt" || true
    if [[ "$gate_summary_header" == gate_failed=false ]]; then
      agent_failed=false
    fi
  fi
}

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

# Keep the complete terminal trailer paragraph, including unrelated trailers.
split_attribution_trailer() {
  python3 -c '
import re
import subprocess
import sys

text = sys.stdin.read()
parsed = subprocess.run(
    ["git", "interpret-trailers", "--parse"], input=text,
    text=True, capture_output=True, check=True,
).stdout
body, trailers = text, ""
if parsed:
    paragraphs = list(re.finditer(r"\n[ \t]*\n", text.rstrip()))
    if paragraphs:
        boundary = paragraphs[-1]
        candidate = text[boundary.end():]
        candidate_parsed = subprocess.run(
            ["git", "interpret-trailers", "--parse"],
            input="subject\n\n" + candidate,
            text=True, capture_output=True, check=True,
        ).stdout
        trailer_lines = candidate.rstrip().splitlines()
        valid_block = all(
            re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 -]*:[ \t]*.*", line)
            or (index > 0 and re.fullmatch(r"[ \t]+\S.*", line))
            for index, line in enumerate(trailer_lines)
        )
        if valid_block and candidate_parsed == parsed:
            body, trailers = text[:boundary.start()], candidate
sys.stdout.write(body.rstrip() + "\n" if sys.argv[1] == "body" else trailers)
' "$1"
}

render_attribution_trailer() {
  printf '\nCo-Authored-By: Codex <noreply@openai.com>\nGenerated-By: agent-implement\n'
}

strip_gate_failure_trailer() {
  local message body trailers
  message="$(cat)"
  body="$(printf '%s\n' "$message" | split_attribution_trailer body)"
  trailers="$(printf '%s\n' "$message" | split_attribution_trailer trailers)"
  body="$(printf '%s\n' "$body" | python3 -c '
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
' "$gate_failure_trailer_marker")"
  printf '%s\n' "$body"
  if [[ -n "$trailers" ]]; then
    printf '\n%s\n' "$trailers"
  fi
  printf '\n'
}

render_gate_failure_trailer() {
  {
    printf '\n%s\n失敗理由:\n' "$gate_failure_trailer_marker"
    render_gate_failure_reasons
    printf '\nログ: %s\n' "$run_url"
  } | sanitize_closing_references
}

format_pr_title() {
  local type="$1" title="$2" number="$3"
  title="${title//$'\r'/}"
  title="${title//$'\n'/ }"
  printf '%s: %s (#%s)\n' "$type" "$title" "$number"
}

# エージェントがcommitスキルで単一コミットとしてコミット済みなら、そのコミット件名は
# 既にcreate-pr スキルと同じ絵文字付きConventional Commits形式になっているため、
# そのままPRタイトルとして使う。既存の agent/issue-N ブランチが再実行でrebaseされ
# TRUSTED_DEFAULT_SHA からのコミットが複数積み重なっている場合、直近のコミット件名は
# ブランチ全体(=PR全体)を代表しないため、コミットがまだ無い異常系と同様Issueタイトル
# から組み立てたフォールバックへ回す。
render_pr_title() {
  local output_file="$1" issue_title
  if [[ "$(git rev-list --count "$TRUSTED_DEFAULT_SHA..HEAD")" == 1 ]]; then
    git log -1 --format=%s >"$output_file"
    return 0
  fi
  if issue_title="$(gh api "repos/$GITHUB_REPOSITORY/issues/$ISSUE_NUMBER" --jq .title)"; then
    format_pr_title "feat" "$issue_title" "$ISSUE_NUMBER" >"$output_file"
  else
    printf 'Warning: failed to retrieve the issue title; using the fallback PR title.\n' >&2
    format_pr_title "feat" "implement issue #$ISSUE_NUMBER" "$ISSUE_NUMBER" >"$output_file"
  fi
}
