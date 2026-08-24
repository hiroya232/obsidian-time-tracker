#!/usr/bin/env bash
# CoDD: Claude Code PostToolUse フック（検知専用）。
#
# 同梱のフックレシピ（PyPI codd-dev の codd/hooks/recipes/claude_settings_example.json）
# は現行 Claude Code の仕様と噛み合わない旧実装のため使わず、このスクリプトを
# 独自に用意している。相違点は AGENTS.md「codd-dev による整合性チェック」を参照:
#   - フック入力は環境変数 TOOL_INPUT ではなく stdin の JSON（現行仕様）
#   - matcher の MultiEdit は現存しないツール名（Edit|Write のみで足りる）
#   - python ではなく python3（Debian）
#   - `codd propagate-from` ではなく `codd propagate --diff` を使う。前者は
#     DAG構築（impacted_nodes算出）のみで `modules` frontmatterによる
#     コード→設計書写像を一切見ないため、本来検知したいはずの
#     「src/変更→docs/spec.md」を拾えない（PRレビュー指摘）
#   - `--update` は付けない。付けると propagate が内部でAIを呼び、設計書を
#     書き換えてしまい、Issue #6 の「propagate は自動適用せず必ず差分
#     レビューを経る」という運用と矛盾する
#
# .claude/settings.json の PostToolUse（matcher: "Edit|Write"）から呼び出す
# 想定。stdin から JSON を受け取り、編集されたファイルパスが docs/・src/
# 配下のときだけ `codd propagate --diff HEAD`（作業ツリーの未コミット変更が
# 対象。書き込み・AI呼び出し無し、影響ドキュメントの検知のみ）を実行する。
set -euo pipefail

command -v codd >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0

input="$(cat)"
project_dir="${CLAUDE_PROJECT_DIR:-$(pwd)}"

file_path="$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty')"
[ -n "$file_path" ] || exit 0

# docs/ か src/ 配下の編集以外では毎回起動させない（速度重視・関係ない
# 編集でノイズを出さないため）。絶対パス・相対パスどちらでも来うる。
case "$file_path" in
  "$project_dir"/docs/*|"$project_dir"/src/*|docs/*|src/*) ;;
  *) exit 0 ;;
esac

codd propagate --path "$project_dir" --diff HEAD || true
exit 0
