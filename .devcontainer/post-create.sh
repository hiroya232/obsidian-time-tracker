#!/usr/bin/env bash
# Dev Container 作成時（リビルド含む）に一度だけ実行されるセットアップ。
#
# 【不変条件】非0終了・ハングをしてはならない。devcontainers は
# postCreateCommand → dotfiles 展開 → postStartCommand(init-firewall.sh) の順に
# 逐次実行し、postCreate が失敗すると以降を丸ごとスキップする。dotfiles 展開側は
# 例外を握り潰すため、L1(~/.claude の deny/hook) と L2(egress 制限) が無言で失われる。
# 各ステップの成否より、ライフサイクルを最後まで通すことを優先する。
#
# 失敗した処理は FAILURE_LOG に記録する。postCreate の出力は埋もれやすいため、
# post-start.sh がコンテナ起動の最後にこのファイルを再掲する。
set -uo pipefail

trap 'exit 0' EXIT   # どの経路で抜けても postCreateCommand としては成功扱いにする
exec </dev/null      # 認証プロンプト等での入力待ちブロックを防ぐ

cd "$(dirname "$0")/.." || exit 0

FAILURE_LOG=".devcontainer/post-create-failed.log"
: > "${FAILURE_LOG}"

if ! bash .devcontainer/set-window-title.sh; then
  echo "[!] ウィンドウタイトルの設定に失敗しました（無視して続行します）" >&2
  echo "ウィンドウタイトルの設定に失敗しました" >> "${FAILURE_LOG}"
fi

# 展開先（.claude/ .codex/ .agents/）は.gitignore対象で作成直後は存在しないため毎回展開する。
# apm compile は tracked な AGENTS.md を、ローカルの plugins/ ではなく apm_modules/（remote
# default branch のスナップショット）から再生成するため、作業ブランチに未コミット差分が
# 出ることがある（コミットするかは手動判断）。
# exec </dev/null は標準入力待ちのブロックしか防げず、GitHub認証やネットワークの
# ハングは防げないため、timeoutで実行時間に上限を設ける。
if ! timeout 180 bash -c 'apm install && apm update --yes && apm compile'; then
  cat >&2 <<'MSG'
[!] APM依存のセットアップに失敗しました（コンテナ作成は継続します）。
    GitHub 認証が転送されていない、またはタイムアウト（180秒）した可能性があります。
    手動で次を実行してください:
      gh auth login
      apm install && apm update && apm compile
MSG
  cat >> "${FAILURE_LOG}" <<'MSG'
APM依存のセットアップに失敗しました。復旧: gh auth login && apm install && apm update && apm compile
MSG
fi

# Codex CLI 本体の配置理由は Dockerfile 参照。既存 volume には本体が無いため installer で補う。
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

[ -s "${FAILURE_LOG}" ] || rm -f "${FAILURE_LOG}"
exit 0
