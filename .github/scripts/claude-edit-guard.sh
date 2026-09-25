#!/usr/bin/env bash
set -euo pipefail

: "${AGENT_GUARD_ROOT:?AGENT_GUARD_ROOT is required}"
: "${AGENT_GUARD_LOG:?AGENT_GUARD_LOG is required}"

root="$(realpath -m -- "$AGENT_GUARD_ROOT")"
input="$(cat)"
tool="$(jq -er '.tool_name // empty' <<<"$input")"

record() {
  printf '%s\t%s\t%s\n' "$1" "$tool" "$2" >>"$AGENT_GUARD_LOG"
}

deny() {
  record deny "$1"
  printf 'Denied %s: %s\n' "$tool" "$1" >&2
  exit 2
}

protected_path() {
  case "$1" in
    .git|.git/*|.github/workflows|.github/workflows/*|.agent-run|.agent-run/*|.agent-input|.agent-input/*|.claude|.claude/*|.codex|.codex/*|.devcontainer|.devcontainer/*|.agents|.agents/*|.mcp.json|.github/agents|.github/agents/*|.github/instructions|.github/instructions/*|.github/prompts|.github/prompts/*|.github/hooks|.github/hooks/*|.github/skills|.github/skills/*) return 0 ;;
    *) return 1 ;;
  esac
}

case "$tool" in
  Edit|Write|MultiEdit|NotebookEdit)
    path="$(jq -er '.tool_input.file_path // .tool_input.notebook_path // empty' <<<"$input")" || deny 'missing file path'
    resolved="$(realpath -m -- "$path")"
    existing_parent="$(dirname -- "$path")"
    while [[ ! -e "$existing_parent" && ! -L "$existing_parent" && "$existing_parent" != / ]]; do
      existing_parent="$(dirname -- "$existing_parent")"
    done
    parent_resolved="$(realpath -e -- "$existing_parent")" || deny "$path"
    [[ "$resolved" == "$root/"* ]] || deny "$path"
    [[ "$parent_resolved" == "$root" || "$parent_resolved" == "$root/"* ]] || deny "$path"
    [[ ! -L "$path" ]] || deny "$path"
    relative="${resolved#"$root/"}"
    protected_path "$relative" && deny "$relative"
    record allow "$relative"
    ;;
  Bash)
    command="$(jq -er '.tool_input.command // empty' <<<"$input")" || deny 'missing command'
    [[ "$command" =~ ^(rtk[[:space:]]+)?git[[:space:]]+(diff|log|show|status)([[:space:]]|$) ]] || deny "$command"
    [[ "$command" != *';'* && "$command" != *'&'* && "$command" != *'|'* && "$command" != *'<'* && "$command" != *'>'* && "$command" != *'`'* && "$command" != *'$('* ]] || deny "$command"
    [[ "$command" != *'--output'* && "$command" != *'--no-index'* && "$command" != *'--ext-diff'* && "$command" != *' -c '* ]] || deny "$command"
    record allow "$command"
    ;;
  *) record allow "$tool" ;;
esac
