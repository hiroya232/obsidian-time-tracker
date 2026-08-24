#!/usr/bin/env bash
# CoDD: Claude Code PostToolUse フック（検知のみ）。
# 同梱レシピ（codd/hooks/recipes/）は現行 Claude Code と噛み合わないため
# 自作している。フック入力は環境変数ではなく stdin の JSON（現行仕様）。
# 設計意図は AGENTS.md「codd-dev による整合性チェック」を参照。
set -euo pipefail

command -v codd >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0

input="$(cat)"
project_dir="${CLAUDE_PROJECT_DIR:-$(pwd)}"

file_path="$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty')"
[ -n "$file_path" ] || exit 0

# docs/ か src/ 配下の編集以外では起動しない（速度重視・ノイズ抑制）
case "$file_path" in
  "$project_dir"/docs/*|"$project_dir"/src/*|docs/*|src/*) ;;
  *) exit 0 ;;
esac

codd propagate --path "$project_dir" --diff HEAD || true
exit 0
