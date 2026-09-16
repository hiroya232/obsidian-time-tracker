#!/usr/bin/env bash
# コンテナ起動のたびに実行される。ファイアウォール(L2)は失敗時に異常終了させる
# （dotfiles展開後・拡張機能初期化前というこの位置がL2を守れる最後の関門のため）。
set -euo pipefail
cd "$(dirname "$0")/.."

sudo /usr/local/bin/init-firewall.sh

# rtk はトークン節約用フックの導入に過ぎずセキュリティ境界ではないため、
# 失敗してもコンテナ起動（延いてはエディタ接続）をブロックしない。
if ! rtk init -g --auto-patch </dev/null; then
  echo "[!] rtk の初期化に失敗しました（無視して続行します）" >&2
fi

# postCreate の出力は埋もれやすいため、失敗があればコンテナ起動時に再掲する。
# ここでの失敗（ログ読み取り異常等）で起動全体をブロックしないよう set -e の対象外にする。
set +e
FAILURE_LOG=".devcontainer/post-create-failed.log"
if [ -s "${FAILURE_LOG}" ]; then
  echo >&2
  echo "[!] postCreate で失敗した処理があります:" >&2
  cat "${FAILURE_LOG}" >&2
fi
set -e

# 更新があっても exit 0 を返すため終了コードで更新の有無を判定しない。
# 起動出力の最後に表示し、失敗やタイムアウトでも起動をブロックしない。
set +e
timeout 30 apm outdated
set -e

exit 0
