#!/usr/bin/env bash
set -euo pipefail

EXECUTION_ROOT="$PWD"
claude_workflow_source="$EXECUTION_ROOT/.github/workflows/claude.yml"

# claude.yml はテンプレート複製先で削除され得るため、無ければ検査せず SKIP する。
if [[ ! -f "$claude_workflow_source" ]]; then
  echo "==> claude.yml: SKIP (file not found)"
  exit 0
fi

failures=0
pass() { echo "==> ok: $1"; }
fail() { echo "==> NG: $1" >&2; failures=$((failures + 1)); }

# repositories を省略すると、App のインストール先すべてが token の対象になる。
# APM の private 依存 (agent-kit) だけに限定し、インストール先を広げても
# token の範囲が黙って広がらないようにする。別の private 依存を足す場合は、
# claude.yml の repositories と本検査を合わせて更新する。
label="claude.yml の APM 用 App token は agent-kit だけに限定する"
block="$(sed -n '/id: apm-token/,/^[[:space:]]*permission-metadata: read/p' "$claude_workflow_source")"
if [[ -n "$block" ]] && grep -Eq '^[[:space:]]*repositories:[[:space:]]*agent-kit[[:space:]]*$' <<<"$block"; then
  pass "$label"
else
  fail "$label"
fi

# 権限ガードが外れると、@claude の文字列一致だけで組織全体を読める
# App token の発行とコンテナビルドが誰でも起動できてしまう。
label="claude.yml は起動者の author_association を確認する"
if grep -Fq 'author_association' "$claude_workflow_source"; then
  pass "$label"
else
  fail "$label"
fi

# Claude に任意 Bash を許可しないことが、ランナー上で secret に
# egress 制限なしでアクセスできる状態の安全性を支えている前提。
label="claude.yml は Claude に任意 Bash を許可しない"
if ! grep -Eq 'claude_args|allowedTools|allowed_tools' "$claude_workflow_source"; then
  pass "$label"
else
  fail "$label"
fi

# pull_request_review / pull_request_review_comment は GITHUB_REF が
# refs/pull/N/merge になるため、ref 指定の無い checkout は PR 投稿者の
# apm.yml / apm.lock.yaml を含む。App token が存在する状態でそれを解決すると、
# 悪意あるマニフェストが .claude/hooks/ 経由でトークンを持ち出せる。
# agent-kit に限定しても読み取り権限は漏れるため、この検査は残す。
# sed の範囲抽出だと、終端の目印行が丸ごと削除された場合に EOF まで
# 出力してしまい削除自体を検出できない (vacuous pass) ため、各行の
# 出現順序を直接比較する。
label="claude.yml は APM 依存をデフォルトブランチのマニフェストから解決する"
first_line_of() { grep -n -m1 "$1" "$claude_workflow_source" | cut -d: -f1; }
# shellcheck disable=SC2016  # ${{ }} は GitHub Actions の式で、grep に文字列のまま渡す
default_branch_ref_line="$(first_line_of 'ref: ${{ github.event.repository.default_branch }}')"
trusted_checkout_path_line="$(first_line_of '^[[:space:]]*path: trusted-default-branch')"
materialize_workdir_line="$(first_line_of '^[[:space:]]*working-directory: trusted-default-branch')"
apm_install_line="$(first_line_of 'bin/apm" install')"
if [[ -n "$default_branch_ref_line" && -n "$trusted_checkout_path_line" && \
      -n "$materialize_workdir_line" && -n "$apm_install_line" ]] && \
   (( default_branch_ref_line < materialize_workdir_line && \
      trusted_checkout_path_line < materialize_workdir_line && \
      materialize_workdir_line < apm_install_line )); then
  pass "$label"
else
  fail "$label"
fi

(( failures == 0 ))
