#!/bin/bash
# セッション開始のたびに実行する。スタートスクリプトの欄があればそのまま貼り付け、無ければセットアップスクリプトの末尾に README の例で組み込む。
# 展開物（.claude/skills/ や .claude/hooks/ など）は git で追跡しないので、共通のものは apm install -g、各リポジトリのものは apm install で作る。
# 共通のツールは mise install で入れる。
# リポジトリはセットアップ時には無く、private の APM 依存の取得にはセッションの認証が要るため、セットアップ時ではなくここで行う。
#
# core.hooksPath は、worktree を作ったときに .githooks/post-checkout が展開物を作るようにするため。
# .githooks/ が無いリポジトリで設定すると、.git/hooks/ のフックも動かなくなるので設定しない。
# 共通の規約とスキル（agent-kit の core・dev）は、~/.claude にグローバルに入れる。
# プロジェクトのスレッドは /home/user で始まり、リポジトリ内の .claude/ は読み込まれないため、各リポジトリの展開では足りない。
# プロジェクト固有の依存は、各リポジトリの apm install が入れる。
apm install -g -t claude hiroya232/agent-kit/plugins/core hiroya232/agent-kit/plugins/dev >/tmp/cloud-start.log 2>&1

for repo in /home/user/*/; do
  [ -f "${repo}apm.yml" ] || continue
  if [ -d "${repo}.githooks" ]; then
    git -C "${repo}" config core.hooksPath .githooks
  fi
  (cd "${repo}" && apm install)
  # .mise/conf.d/ のツール（Playwright CLI など）と、利用側の mise.toml のツールを入れる。
  # mise install が失敗しても、他のリポジトリと apm install を止めない。
  if [ -d "${repo}.mise/conf.d" ] || [ -f "${repo}mise.toml" ]; then
    (cd "${repo}" && mise install)
    # スキルは CLI と同じ版のものを入れる。ツールが無いリポジトリでは何もしない。
    (cd "${repo}" && mise which playwright-cli >/dev/null 2>&1 && mise exec -- playwright-cli install --skills -g)
  fi
done >>/tmp/cloud-start.log 2>&1

# mise が入れたコマンドをエージェントの Bash から呼べるよう、shims を PATH に足す。
# CLAUDE_ENV_FILE に書いた export は、以降のコマンドに引き継がれる。
if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  # shellcheck disable=SC2016 # $PATH は書き込んだ先で展開する
  echo 'export PATH="$HOME/.local/share/mise/shims:$PATH"' >>"${CLAUDE_ENV_FILE}"
fi
exit 0
