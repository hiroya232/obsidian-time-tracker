#!/usr/bin/env bash
# Codex CLI 本体の配置理由は Dockerfile 参照。このスクリプトは、Codex standalone の
# 旧レイアウト named volume の互換・移行処理である。既存 volume の再生成を許容する運用へ
# 移行し、かつ移行前に作成された既存 volume がすべて再生成されたら削除できる。
set -uo pipefail

FAILURE_LOG="${1:-}"
if [ -z "${FAILURE_LOG}" ]; then
  echo "[!] Codex standalone 移行用の failure log パスが指定されていません" >&2
  exit 0
fi

CODEX_BIN="${HOME}/.codex/packages/standalone/current/codex"
if [ ! -x "${CODEX_BIN}" ]; then
  CODEX_NON_INTERACTIVE=1 CODEX_INSTALL_DIR="${HOME}/.local/bin" \
      timeout --kill-after=10s 300 bash -o pipefail -c 'curl -fsSL https://chatgpt.com/codex/install.sh | sh'
  if [ ! -x "${CODEX_BIN}" ]; then
    cat >&2 <<'MSG'
[!] Codex CLI の導入に失敗しました（コンテナ作成は継続します）。
    codex コマンドと codex agents の background server が使えません。手動で次を実行してください:
      CODEX_NON_INTERACTIVE=1 CODEX_INSTALL_DIR="$HOME/.local/bin" sh -c 'curl -fsSL https://chatgpt.com/codex/install.sh | sh'
MSG
    cat >> "${FAILURE_LOG}" <<'MSG'
Codex CLI の導入に失敗しました。復旧: CODEX_NON_INTERACTIVE=1 CODEX_INSTALL_DIR="$HOME/.local/bin" sh -c 'curl -fsSL https://chatgpt.com/codex/install.sh | sh'
MSG
  fi
fi

exit 0
