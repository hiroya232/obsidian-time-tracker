#!/bin/bash
# セッション開始のたびに実行する。スタートスクリプトの欄があればそのまま貼り付け、無ければセットアップスクリプトの末尾に README の例で組み込む。
# 展開物（.claude/skills/ や .claude/hooks/ など）は git で追跡しないので、各リポジトリで apm install して作る。
# リポジトリはセットアップ時には無く、private の APM 依存の取得にはセッションの認証が要るため、セットアップ時ではなくここで行う。
#
# core.hooksPath は、worktree を作ったときに .githooks/post-checkout が展開物を作るようにするため。
# .githooks/ が無いリポジトリで設定すると、.git/hooks/ のフックも動かなくなるので設定しない。
for repo in /home/user/*/; do
  [ -f "${repo}apm.yml" ] || continue
  if [ -d "${repo}.githooks" ]; then
    git -C "${repo}" config core.hooksPath .githooks
  fi
  (cd "${repo}" && apm install)
done >/tmp/cloud-start.log 2>&1
exit 0
