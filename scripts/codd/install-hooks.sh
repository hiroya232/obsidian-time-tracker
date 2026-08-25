#!/usr/bin/env bash
# scripts/codd/ 配下のフックを配置する。
#
#   - git hooks はコピー配置（symlinkにしない）。`codd hooks install` は
#     venv内のパッケージファイルへsymlinkを張るため venv構成変更で壊れる。
#     hooks ディレクトリは `.git/hooks` を決め打ちせず
#     `git rev-parse --git-path hooks` で解決する（worktree・
#     core.hooksPath 設定時にも対応するため）
#   - .claude/settings.json（Git非追跡）へ PostToolUse エントリを追加する。
#     worktree では独立しているため worktree ごとに個別実行が必要
#
# 使い方: リポジトリルート、または `.wt/<name>` worktree 内で
# `bash scripts/codd/install-hooks.sh`
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "${repo_root}"

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq が必要です" >&2; exit 1; }

# --- git hooks（既存の非CoDDフックは上書きしない） ---
hooks_dir="$(git rev-parse --git-path hooks)"
mkdir -p "${hooks_dir}"
for hook in pre-commit post-commit; do
  dest="${hooks_dir}/${hook}"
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
