#!/usr/bin/env bash
# scripts/codd/ 配下のフックを配置する。
#
#   - .git/hooks/pre-commit・post-commit へコピー配置する（symlinkにしない。
#     codd-dev 公式の `codd hooks install` はvenv内のパッケージファイルへの
#     symlinkを張る実装のため、venv構成が変わると壊れる。scripts/codd/ 配下
#     はGit管理下の実体なので、コピーの方が構成に依存せず安定する）
#   - .claude/settings.json（無ければ作成、あればマージ）に PostToolUse
#     エントリを追加する。.claude/ はこのリポジトリでは非追跡
#     （.gitignore 参照）のため、各自の環境でこのスクリプトを実行して
#     配置する
#
# 使い方: リポジトリルートで `bash scripts/codd/install-hooks.sh`
# 詳細は AGENTS.md「codd-dev による整合性チェック」を参照。
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "${repo_root}"

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq が必要です" >&2; exit 1; }

# --- git hooks（コピー配置。既存の非CoDDフックは上書きしない） ---
mkdir -p .git/hooks
for hook in pre-commit post-commit; do
  dest=".git/hooks/${hook}"
  if [ -e "${dest}" ] && ! cmp -s "scripts/codd/${hook}" "${dest}" 2>/dev/null; then
    if ! grep -q "CoDD" "${dest}" 2>/dev/null; then
      echo "SKIP: ${dest} は既に存在し CoDD 由来に見えません。置き換える場合は手動で削除してから再実行してください。" >&2
      continue
    fi
  fi
  install -m 0755 "scripts/codd/${hook}" "${dest}"
  echo "Installed ${dest}"
done

# --- .claude/settings.json の PostToolUse をマージ ---
mkdir -p .claude
settings=".claude/settings.json"
[ -f "${settings}" ] || echo '{}' > "${settings}"

hook_command='${CLAUDE_PROJECT_DIR}/scripts/codd/claude-post-tool-use.sh'
tmp="$(mktemp)"
jq --arg cmd "${hook_command}" '
  .hooks //= {} |
  .hooks.PostToolUse //= [] |
  .hooks.PostToolUse |= (
    [ .[] | select((any(.hooks[]?; .command == $cmd)) | not) ]
    + [{"matcher": "Edit|Write", "hooks": [{"type": "command", "command": $cmd}]}]
  )
' "${settings}" > "${tmp}" && mv "${tmp}" "${settings}"

echo "Updated ${settings} (PostToolUse: Edit|Write -> scripts/codd/claude-post-tool-use.sh)"
echo "Done. codd コマンドは Dev Container 内でのみ利用可能です（AGENTS.md参照）。"
