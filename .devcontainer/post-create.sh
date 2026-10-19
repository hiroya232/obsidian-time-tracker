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
# post-start.sh がコンテナ起動時にこのファイルを再掲する。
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

# aidd-template 自身（README タイトルが # aidd-template のまま = consumer側で
# 未リネーム）だけは APM 展開物を git 追跡しないため、apm install で生成される
# 未追跡ファイルが毎回 git status を汚す。.git/info/exclude は非コミットのため
# clone のたびに冪等に補完する。consumer プロジェクト（README タイトルを
# リネーム済み、かつ展開物を追跡する）では何もしない。
if [ "$(head -1 README.md 2>/dev/null)" = "# aidd-template" ]; then
  exclude_file=".git/info/exclude"
  mkdir -p "$(dirname "${exclude_file}")" 2>/dev/null || true
  for dir in /.agents/ /.claude/ /.codex/ /.cursor/ /.mcp.json /.github/agents/ /.github/instructions/ \
    /.github/prompts/ /.github/hooks/ /.github/skills/; do
    grep -qxF "${dir}" "${exclude_file}" 2>/dev/null || printf '%s\n' "${dir}" >>"${exclude_file}" 2>/dev/null || true
  done
fi

# 展開先（.claude/ .codex/ .agents/）はプロジェクトごとに git 追跡されるが、
# apm install は冪等なデプロイのため毎回実行して最新状態を保証する。
# lockfile と生成済みファイルを更新しないよう apm install のみ実行する。
# 更新の有無は post-start.sh の apm outdated で通知する。
# exec </dev/null は標準入力待ちのブロックしか防げず、GitHub認証やネットワークの
# ハングは防げないため、timeoutで実行時間に上限を設ける。
# CI（ci.yml）は GITHUB_TOKEN の権限がこのリポジトリに限定され、private なAPM依存を
# 取得できない。checksにAPM展開物は不要なため、SKIP_APM_INSTALL=1 でスキップする。
if [ "${SKIP_APM_INSTALL:-}" = "1" ]; then
  echo "[i] SKIP_APM_INSTALL=1 のため apm install をスキップします" >&2
elif ! timeout 120 env APM_LEGACY_SKILL_PATHS=1 apm install; then
  cat >&2 <<'MSG'
[!] APM依存のセットアップに失敗しました（コンテナ作成は継続します）。
    GitHub 認証が転送されていない、またはタイムアウト（120秒）した可能性があります。
    手動で次を実行してください:
      gh auth login
      apm install
MSG
  cat >> "${FAILURE_LOG}" <<'MSG'
APM依存のセットアップに失敗しました。復旧: gh auth login && apm install
MSG
fi

bash .devcontainer/migrate-codex-standalone.sh "${FAILURE_LOG}"

[ -s "${FAILURE_LOG}" ] || rm -f "${FAILURE_LOG}"
exit 0
