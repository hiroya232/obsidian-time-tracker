#!/usr/bin/env bash
set -Eeuo pipefail

: "${ISSUE_NUMBER:?}"
: "${GITHUB_REPOSITORY:?}"
: "${GH_TOKEN:?}"
: "${AGENT_PUSHED:?}"
: "${DEFAULT_BRANCH:?}"
: "${AGENT_MENTION_USER:?}"
: "${GITHUB_RUN_ID:?}"

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-publish-lib.sh"

pr_number=""
pr_url=""

publish_error() {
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

trap publish_error ERR

if [[ -s "$run_dir/stopped.md" ]]; then
  phase="reporting stopped workflow"
  printf '\nログ: %s/%s/actions/runs/%s\n' "$github_server_url" "$GITHUB_REPOSITORY" "$GITHUB_RUN_ID" >>"$run_dir/stopped.md"
  comment_artifact "ワークフローを停止しました。" "$run_dir/stopped.md"
  exit 0
fi

if [[ "$AGENT_PUSHED" != true ]] && ! have_implementation_diff; then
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

# A completed runner summary takes precedence over failures in later workflow steps.
compute_agent_failed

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
      pass)
        if [[ "$detail" == REREVIEW-PASS ]]; then
          printf -- '- %s: PASS（再レビュー後）  \n' "$gate"
        else
          printf -- '- %s: PASS  \n' "$gate"
        fi
        ;;
      fail) printf -- '- %s: FAIL (`%s`; `%s`)  \n' "$gate" "$detail" "$reason" ;;
      findings)
        if [[ "$detail" == REREVIEW-FAIL ]]; then
          printf -- '- %s: 指摘あり・要確認（再レビュー後） (`%s`)  \n' "$gate" "$reason"
        else
          printf -- '- %s: 指摘あり・要確認 (`%s`)  \n' "$gate" "$reason"
        fi
        ;;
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


phase="checking push output"
if [[ "$AGENT_PUSHED" != true ]]; then
  phase="reporting push failure"
  if [[ ! -s "$run_dir/push-failure.md" ]]; then
    mkdir -p "$run_dir"
    printf 'The implementation branch could not be pushed. Inspect the GitHub Actions job.\n' >"$run_dir/push-failure.md"
  fi
  {
    printf '\nログ: %s/%s/actions/runs/%s\n' "$github_server_url" "$GITHUB_REPOSITORY" "$GITHUB_RUN_ID"
  } >>"$run_dir/push-failure.md"
  comment_artifact "ワークフローを停止しました。" "$run_dir/push-failure.md"
  exit 1
fi

existing_pr=""
pr_state=""
phase="existing pull request lookup"
# CLOSED は候補から除くが、後続のマージ競合検知に MERGED が必要なため --state all のまま取得する。
pr_list_line="$(gh pr list --repo "$GITHUB_REPOSITORY" --head "$branch" --state all \
  --json number,state,isDraft --jq 'map(select(.state != "CLOSED")) | .[0] | select(.) | [.number, .state, .isDraft] | @tsv')"
if [[ -n "$pr_list_line" ]]; then
  IFS=$'\t' read -r existing_pr pr_state pr_is_draft <<<"$pr_list_line"
fi
if [[ -n "$existing_pr" && "$pr_state" == MERGED ]]; then
  phase="reporting merge race"
  mkdir -p "$run_dir"
  printf '`%s` の実装はpush済みですが、公開前にPR #%s がマージされたため、これ以上の公開は行いません。\n' "$branch" "$existing_pr" >"$run_dir/failure.md"
  comment_artifact "ワークフローを停止しました。" "$run_dir/failure.md"
  exit 0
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

render_review_comment() {
  local notes_file="$1" checks_status_input="$2" sensitive_files="$3" test_files="$4"
  local deleted_tests="$5" skipped_phases="$6" review_files="$7" output_file="$8"
  local checks_status="$checks_status_input" checks_attempts=3 has_items=false review_file first
  local finding_gate finding_line finding_status finding_reason
  local log_url="${run_url:-${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID}"
  local review_heading=false
  local findings_heading=false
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
      else
        finding_gate="${review_file##*/}"
        finding_gate="${finding_gate%.md}"
        finding_line="$(gate_line "$finding_gate")"
        if [[ -n "$finding_line" ]]; then
          IFS=$'\t' read -r finding_status _ finding_reason <<<"$finding_line"
          if [[ "$finding_status" == findings ]]; then
            if [[ "$mention_printed" == false ]]; then
              printf '@%s 要確認項目:  \n' "$AGENT_MENTION_USER"
              mention_printed=true
            fi
            if [[ "$findings_heading" == false ]]; then
              printf '\n未解消の可能性があるレビュー指摘:  \n'
              findings_heading=true
            fi
            finding_reason="${finding_reason//\`/}"
            printf -- '- `%s`: `%s`\n' "$finding_gate" "$finding_reason"
            has_items=true
          fi
        fi
      fi
    done
    local rereview_file rereview_label initial_file rereview_first initial_summary rereview_summary simplify_outcome simplify_reason
    local rereview_heading=false
    for rereview_file in "$run_dir/claude-rereview.md" "$run_dir/codex-rereview.md"; do
      [[ -f "$rereview_file" ]] || continue
      initial_file="${rereview_file/-rereview.md/-review.md}"
      initial_summary="$(tr '\n' ' ' <"$initial_file" 2>/dev/null | tr -d '\`' | tr -s '[:space:]' ' ' | cut -c1-1000 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
      IFS= read -r rereview_first <"$rereview_file" || true
      [[ "$rereview_first" == 'Re-review not run.' ]] && continue
      rereview_label="${rereview_file##*/}"
      rereview_label="${rereview_label%-rereview.md}-review"
      if [[ "$rereview_heading" == false ]]; then
        printf '\nレビュー修正の再レビュー:  \n'
        rereview_heading=true
      fi
      rereview_summary="$(tail -n +2 "$rereview_file" | tr '\n' ' ' | tr -d '\`' | tr -s '[:space:]' ' ' | cut -c1-1000 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
      if [[ "$rereview_first" == 'Verdict: PASS' ]]; then
        printf -- '- `%s`: 初回の指摘 `%s` → 再レビュー PASS  \n' "$rereview_label" "$initial_summary"
      elif [[ "$rereview_first" == 'Verdict: FAIL' ]]; then
        printf -- '- `%s`: 初回の指摘 `%s` → 再レビュー FAIL: `%s`  \n' "$rereview_label" "$initial_summary" "$rereview_summary"
      else
        rereview_first="${rereview_first//\`/}"
        printf -- '- `%s`: 初回の指摘 `%s` → 再レビュー skip（`%s`）  \n' "$rereview_label" "$initial_summary" "$rereview_first"
      fi
    done
    if [[ -s "$run_dir/simplify-status.tsv" ]]; then
      IFS=$'\t' read -r simplify_outcome simplify_reason <"$run_dir/simplify-status.tsv" || true
      simplify_reason="${simplify_reason//\`/}"
      printf '\n/simplify による整理:  \n'
      case "$simplify_outcome" in
        applied) printf '%s\n' '- 適用  '
          ;;
        unchanged) printf '%s\n' '- 変更なし  '
          ;;
        discarded) printf -- '- 破棄（理由: `%s`）  \n' "$simplify_reason"
          ;;
        *) printf -- '- 未実行（理由: `%s`）  \n' "$simplify_reason"
          ;;
      esac
    fi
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

phase="reading pull request title"
pr_title="$(<"$run_dir/pr-title.txt")"
phase="rendering pull request body"
render_pr_body "$RUNNER_TEMP/agent-pr.md" "$RUNNER_TEMP/agent-pr-notes.md"

sensitive_files="$run_dir/changed-sensitive.txt"
test_files="$run_dir/changed-tests.txt"
deleted_tests="$run_dir/deleted-tests.txt"

if [[ -n "$existing_pr" ]]; then
  phase="updating pull request"
  pr_number="$existing_pr"
  pr_url="$github_server_url/$GITHUB_REPOSITORY/pull/$existing_pr"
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
