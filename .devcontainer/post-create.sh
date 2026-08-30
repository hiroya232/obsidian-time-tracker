#!/usr/bin/env bash
# Dev Container の作成時（リビルド含む）に一度だけ実行されるセットアップ。
# ステップごとに失敗時の扱いが異なるため set -e は使わず、各ステップで明示的に扱う。
set -uo pipefail

cd "$(dirname "$0")/.."

# VS Code のウィンドウタイトルを設定する（失敗時は従来どおり中断する）
bash .devcontainer/set-window-title.sh || exit $?

# APM依存（apm-guide / core / dev / apm）を展開する。
# 展開先（.claude/ 等）は.gitignore対象でクローン直後・リビルド直後は存在しないため、
# コンテナ作成のたびにここで展開する。
# postCreateCommandはpostStartCommand（init-firewall.shによるegress制限）より先に
# 実行されるため、ここでのapm/gh通信はegress制限の対象外（未適用状態）で行われる。
# gh未認証等で失敗してもコンテナ作成自体は継続させたいので、警告に留める。
if ! { apm install && apm update --yes; }; then
  cat >&2 <<'MSG'
[!] APM依存のセットアップに失敗しました（コンテナ作成は継続します）。
    プライベートリポジトリの解決にはGitHub認証が必要です。手動で次を実行してください:
      gh auth login
      apm install && apm update
MSG
fi
