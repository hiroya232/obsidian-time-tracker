#!/bin/bash
# セッション開始のたびに実行する。スタートスクリプトの欄があればそのまま貼り付け、無ければセットアップスクリプトの末尾に README の例で組み込む。
# 展開物（.claude/skills/ や .claude/hooks/ など）は git で追跡しないので、共通のものは apm install -g、各リポジトリのものは apm install で作る。
# リポジトリはセットアップ時には無く、private の APM 依存の取得にはセッションの認証が要るため、セットアップ時ではなくここで行う。
# 1つの失敗で他のリポジトリの導入を止めないよう、set -e は使わない。
exec >/tmp/cloud-start.log 2>&1

# 共通の規約とスキル（agent-kit の core・dev）は、~/.claude にグローバルに入れる。
# プロジェクトのスレッドは /home/user で始まり、リポジトリ内の .claude/ は読み込まれないため、各リポジトリの展開では足りない。
# プロジェクト固有の依存は、各リポジトリの apm install が入れる。
apm install -g -t claude hiroya232/agent-kit/plugins/core hiroya232/agent-kit/plugins/dev

for repo in /home/user/*/; do
  cd "$repo" || continue
  [ -f apm.yml ] || continue
  # core.hooksPath は、worktree を作ったときに .githooks/post-checkout が展開物を作るようにするため。
  # .githooks/ が無いリポジトリで設定すると、.git/hooks/ のフックも動かなくなるので設定しない。
  if [ -d .githooks ]; then
    git config core.hooksPath .githooks
  fi
  apm install
  # .mise/conf.d/ のツール（Playwright CLI など）と、利用側の mise.toml のツールを入れる。
  mise install
  # uv の dev 依存（CoDD など）は .venv に入る。
  # .githooks/pre-push は .venv/bin/codd を使うため、ここで作る。
  [ -f uv.lock ] && mise exec -- uv sync --locked
  # プロジェクトのスレッドは /home/user で始まり、リポジトリの外では .mise/conf.d/ が読まれないため、同じ版をグローバルの設定にも置く。
  if [ -f .mise/conf.d/aidd-template.toml ]; then
    mkdir -p ~/.config/mise/conf.d
    cp .mise/conf.d/aidd-template.toml ~/.config/mise/conf.d/
  fi
  # スキルは CLI と同じ版のものを入れる。ツールが無いリポジトリでは何もしない。
  mise which playwright-cli >/dev/null 2>&1 && mise exec -- playwright-cli install --skills -g
done

# 利用側の mise.toml が同じツールの版を上書きすると、リポジトリでの mise install ではグローバルの設定の版が入らない。
# そのため、リポジトリの外でもう一度 mise install を実行する。
if [ -f ~/.config/mise/conf.d/aidd-template.toml ]; then
  (cd ~ && mise install)
fi

# mise が入れたコマンドをエージェントの Bash から呼べるよう、shims を PATH に足す。
# CLAUDE_ENV_FILE に書いた export は、以降のコマンドに引き継がれる。
if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  # shellcheck disable=SC2016 # $PATH は書き込んだ先で展開する
  echo 'export PATH="$HOME/.local/share/mise/shims:$PATH"' >>"${CLAUDE_ENV_FILE}"
fi
