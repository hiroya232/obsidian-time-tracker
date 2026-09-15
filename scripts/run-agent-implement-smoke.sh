#!/usr/bin/env bash
# Issue自動実装パイプラインの verdict 判定と PR 本文整形を検証する。
# モデル呼び出しは無く、無料・決定的。
#
# 使い方: scripts/run-agent-implement-smoke.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  ok: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  NG: $1" >&2; }

tmpdir=""
cleanup() { [ -z "$tmpdir" ] || rm -rf "$tmpdir"; }
trap cleanup EXIT
tmpdir="$(mktemp -d)" || { echo "mktemp に失敗しました" >&2; exit 1; }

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
    GIT_OBJECT_DIRECTORY GIT_PREFIX GIT_REPLACE_REF_BASE GIT_WORK_TREE
  export HOME="$fixture_git_home"
  export XDG_CONFIG_HOME="$fixture_git_config"
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_TEMPLATE_DIR="$fixture_git_template"
  export GIT_DIR="$fixture_repo/.git"
  export GIT_WORK_TREE="$fixture_repo"
  cd "$fixture_repo" || exit 1
  "$@"
)

agent_implement_source="${AGENT_RUNNER_SOURCE:-$REPO_ROOT/.github/scripts/agent-implement.sh}"
require_verdict_definition="$(sed -n '/^require_verdict() {$/,/^}$/p' "$agent_implement_source")"
if [ -z "$require_verdict_definition" ]; then
  fail "require_verdict 関数を抽出できない"
  echo
  echo "PASS: $PASS / FAIL: $FAIL"
  exit 1
fi
if ! eval "$require_verdict_definition"; then
  fail "require_verdict 関数を評価できない"
  echo
  echo "PASS: $PASS / FAIL: $FAIL"
  exit 1
fi

check_success() {
  local label="$1" expected="$2" file="$3"
  if require_verdict "$expected" "$file"; then
    pass "$label"
  else
    fail "$label"
  fi
}

check_failure() {
  local label="$1" expected="$2" file="$3"
  if require_verdict "$expected" "$file"; then
    fail "$label"
  else
    pass "$label"
  fi
}

printf 'VERDICT: PASS\n' >"$tmpdir/first-line"
check_success "1行目の PASS を受け入れる" PASS "$tmpdir/first-line"

printf 'All required regression scenarios passed.\n\nVERDICT: PASS\n' >"$tmpdir/summary-then-pass"
check_success "要約と空行の後の PASS を受け入れる" PASS "$tmpdir/summary-then-pass"

printf '\n\nVERDICT: REVISE\n' >"$tmpdir/leading-empty-lines"
check_success "先頭の空行を数えず REVISE を受け入れる" REVISE "$tmpdir/leading-empty-lines"

printf 'VERDICT: PASS\r\n' >"$tmpdir/crlf"
check_success "CRLF の PASS を受け入れる" PASS "$tmpdir/crlf"

printf 'VERDICT: FAIL\n' >"$tmpdir/fail"
check_failure "期待外の verdict を拒否する" PASS "$tmpdir/fail"
check_success "整形された FAIL を FAIL として受け入れる" FAIL "$tmpdir/fail"

printf 'Already implemented.\n\nVERDICT: UNCHANGED\n' >"$tmpdir/unchanged"
check_success "UNCHANGED を明示的な no-op verdict として受け入れる" UNCHANGED "$tmpdir/unchanged"
check_failure "UNCHANGED を PASS として受け入れない" PASS "$tmpdir/unchanged"

printf 'one\ntwo\nthree\nfour\nfive\nsix\nVERDICT: PASS\n' >"$tmpdir/long-summary-then-pass"
check_success "5行を超える要約の後も末尾の PASS を受け入れる" PASS "$tmpdir/long-summary-then-pass"

printf 'Issue excerpt:\nVERDICT: PASS\nVERDICT: FAIL\n' >"$tmpdir/quoted-pass-then-fail"
check_failure "引用された PASS より後の実 verdict が FAIL なら拒否する" PASS "$tmpdir/quoted-pass-then-fail"
check_failure "重複した verdict 行を拒否する" FAIL "$tmpdir/quoted-pass-then-fail"

printf 'VERDICT: PASS\nReview evidence follows.\n' >"$tmpdir/text-after-verdict"
check_failure "verdict 行より後に本文が続く出力を拒否する" PASS "$tmpdir/text-after-verdict"

printf 'The diff contains VERDICT: PASS\n' >"$tmpdir/embedded-verdict"
check_failure "行の一部にある verdict を拒否する" PASS "$tmpdir/embedded-verdict"

check_failure "存在しないファイルを拒否する" PASS "$tmpdir/missing"

stage_implementation_changes_definition="$(sed -n '/^stage_implementation_changes() {$/,/^}$/p' "$agent_implement_source")"
if [ -z "$stage_implementation_changes_definition" ]; then
  fail "実装差分をstageする関数を抽出できない"
elif ! eval "$stage_implementation_changes_definition"; then
  fail "実装差分をstageする関数を評価できない"
else
  check_stage_implementation_changes() {
    local label="$1" use_exclude="$2"
    local stage_fixture="$tmpdir/stage-implementation-${use_exclude}"
    local cached_files
    if init_fixture_repo "$stage_fixture" &&
       fixture_git -C "$stage_fixture" -c user.name=smoke -c user.email=smoke@example.invalid \
         commit --allow-empty -qm 'chore: base'; then
      mkdir -p "$stage_fixture/.agent-input"
      printf 'implementation change\n' >"$stage_fixture/src.txt"
      printf 'untrusted issue input\n' >"$stage_fixture/.agent-input/issue.md"
      if [[ "$use_exclude" == yes ]]; then
        mkdir -p "$stage_fixture/.git/info"
        printf '.agent-input/\n.agent-run/\n' >>"$stage_fixture/.git/info/exclude"
      fi
      if run_in_fixture_repo "$stage_fixture" stage_implementation_changes; then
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
fi

publish_source_for_staging="${AGENT_PUBLISH_SOURCE:-$REPO_ROOT/.github/scripts/publish-agent-results.sh}"
if ! grep -Fq "git add -A -- ':!" "$agent_implement_source" &&
   ! grep -Fq "git add -A -- ':!" "$publish_source_for_staging"; then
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
    if run_in_fixture_repo "$verify_fixture" git -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'fix: direct child' &&
       run_in_fixture_repo "$verify_fixture" git diff --no-ext-diff --binary "$trusted_default_sha" -- . ':!.agent-run' ':!.agent-input' >"$run_dir/implementation.diff" &&
       run_in_fixture_repo "$verify_fixture" verify_commit_phase "$head_before" &&
       [[ "$(fixture_git -C "$verify_fixture" rev-parse HEAD)" != "$head_before" ]]; then
      pass "head_before の直接の子であるcommitを受け入れる"
    else
      fail "head_before の直接の子であるcommitを受け入れる"
    fi

    head_before="$(fixture_git -C "$verify_fixture" rev-parse HEAD)"
    run_dir="$tmpdir/verify-amend-run"
    mkdir -p "$run_dir"
    if run_in_fixture_repo "$verify_fixture" git -c user.name=smoke -c user.email=smoke@example.invalid commit --amend --allow-empty -qm 'fix: amended history' &&
       run_in_fixture_repo "$verify_fixture" git diff --no-ext-diff --binary "$trusted_default_sha" -- . ':!.agent-run' ':!.agent-input' >"$run_dir/implementation.diff" &&
       run_in_fixture_repo "$verify_fixture" verify_commit_phase "$head_before" &&
       [[ "$(fixture_git -C "$verify_fixture" rev-parse HEAD)" == "$head_before" ]]; then
      pass "amendで書き換えたHEADを拒否してfallbackへ戻す"
    else
      fail "amendで書き換えたHEADを拒否してfallbackへ戻す"
    fi
  else
    fail "commit phase 検証用の fixture リポジトリを作成できない"
  fi
fi

printf '## VERDICT: PASS\n' >"$tmpdir/heading-pass"
check_success "Markdown 見出し付き PASS を受け入れる" PASS "$tmpdir/heading-pass"

printf '**VERDICT: FAIL**\n' >"$tmpdir/bold-fail"
check_success "太字付き FAIL を受け入れる" FAIL "$tmpdir/bold-fail"

printf '`VERDICT: REVISE`\n' >"$tmpdir/code-revise"
check_success "コード付き REVISE を受け入れる" REVISE "$tmpdir/code-revise"

printf 'VERDICT: PASS \n' >"$tmpdir/trailing-space-pass"
check_success "末尾空白付き PASS を受け入れる" PASS "$tmpdir/trailing-space-pass"

printf '**VERDICT: PASS**\nVERDICT: FAIL\n' >"$tmpdir/decorated-pass-then-fail"
check_failure "装飾付き verdict を含む重複を PASS として拒否する" PASS "$tmpdir/decorated-pass-then-fail"
check_failure "装飾付き verdict を含む重複を FAIL として拒否する" FAIL "$tmpdir/decorated-pass-then-fail"

printf '## VERDICT: PASS\nfollow-up text\n' >"$tmpdir/heading-pass-follow-up"
check_failure "見出し付き verdict より後の本文を拒否する" PASS "$tmpdir/heading-pass-follow-up"

printf '#VERDICT: PASS\n' >"$tmpdir/invalid-heading-pass"
check_failure "空白のない見出し記号付き PASS を拒否する" PASS "$tmpdir/invalid-heading-pass"

printf 'VERDICT: PASS_\n' >"$tmpdir/unmatched-suffix-pass"
check_failure "対応しない末尾 Markdown 記号付き PASS を拒否する" PASS "$tmpdir/unmatched-suffix-pass"

printf 'VERDICT: PASS***\n' >"$tmpdir/unmatched-bold-suffix-pass"
check_failure "対応しない太字記号だけの末尾付き PASS を拒否する" PASS "$tmpdir/unmatched-bold-suffix-pass"

printf '_VERDICT: PASS\n' >"$tmpdir/unmatched-prefix-pass"
check_failure "対応しない先頭 Markdown 記号付き PASS を拒否する" PASS "$tmpdir/unmatched-prefix-pass"

printf '**VERDICT: PASS*\n' >"$tmpdir/unmatched-wrapper-pass"
check_failure "対応しない Markdown ラッパー付き PASS を拒否する" PASS "$tmpdir/unmatched-wrapper-pass"

on_error_definition="$(sed -n '/^on_error() {$/,/^}$/p' "$agent_implement_source")"
reject_invalid_verdict_definition="$(sed -n '/^reject_invalid_verdict() {$/,/^}$/p' "$agent_implement_source")"
confirm_review_fix_definition="$(sed -n '/^confirm_review_fix() {$/,/^}$/p' "$agent_implement_source")"
if [[ -z "$on_error_definition" || -z "$reject_invalid_verdict_definition" || -z "$confirm_review_fix_definition" ]]; then
  fail "invalid verdict の失敗診断に必要な関数を抽出できない"
else
  invalid_verdict_fixture="$tmpdir/invalid-verdict-failure"
  invalid_verdict_run_dir="$invalid_verdict_fixture/trusted-run"
  invalid_verdict_output="$tmpdir/invalid-verdict-error-output"
  invalid_verdict_status=0
  mkdir -p "$invalid_verdict_run_dir"
  printf 'SMOKE_INVALID_VERDICT_LOG\n' >"$invalid_verdict_run_dir/current.log"
  (
    set -Eeuo pipefail
    run_dir="$invalid_verdict_run_dir"
    repo_root="$invalid_verdict_fixture"
    phase="Claude implementation review"
    failure_reason=""
    materialize_run_artifacts() { :; }
    eval "$on_error_definition"
    eval "$reject_invalid_verdict_definition"
    trap on_error ERR
    reject_invalid_verdict "$run_dir/claude-review.md" "PASS or FAIL"
  ) >"$invalid_verdict_output" 2>&1
  invalid_verdict_status=$?
  if [[ "$invalid_verdict_status" -ne 0 ]] &&
     grep -Fq 'The reviewer output must end with exactly one plain `VERDICT: PASS or FAIL` line as its final non-empty line' \
       "$invalid_verdict_run_dir/failure.md" &&
     ! grep -Fq 'SMOKE_INVALID_VERDICT_LOG' "$invalid_verdict_run_dir/failure.md" &&
     ! grep -Fq '```text' "$invalid_verdict_run_dir/failure.md"; then
    pass "不正な verdict は理由だけを failure.md に記録する"
  else
    fail "不正な verdict は理由だけを failure.md に記録する"
  fi

  check_confirmation_fail() {
    local label="$1" confirmation_output="$2"
    local confirmation_fixture="$tmpdir/confirmation-fail-${label// /-}"
    local confirmation_run_dir="$confirmation_fixture/trusted-run"
    local confirmation_error_output="$tmpdir/confirmation-fail-${label// /-}-error-output"
    local confirmation_status=0
    (
      set -Eeuo pipefail
      run_dir="$confirmation_run_dir"
      repo_root="$confirmation_fixture"
      trusted_checks_root="$confirmation_fixture/trusted-checks"
      phase="initialization"
      failure_reason=""
      materialize_run_artifacts() { :; }
      render_prompt() { :; }
      run_logged() {
        local stdout_file="$1" stderr_file="$2"
        mkdir -p "$(dirname "$stdout_file")"
        printf '%s' "$confirmation_output" >"$stdout_file"
        : >"$stderr_file"
      }
      run_reviewer() { :; }
      eval "$on_error_definition"
      eval "$require_verdict_definition"
      eval "$reject_invalid_verdict_definition"
      eval "$confirm_review_fix_definition"
      trap on_error ERR
      confirm_review_fix claude
    ) >"$confirmation_error_output" 2>&1
    confirmation_status=$?
    if [[ "$confirmation_status" -ne 0 ]] &&
       grep -Fq 'Claude review-fix confirmation returned FAIL; findings remain unresolved.' \
         "$confirmation_run_dir/failure.md" &&
       ! grep -Fq 'The reviewer output must end with exactly one plain' \
         "$confirmation_run_dir/failure.md"; then
      pass "${label} の FAIL は未解消の指摘として failure.md に記録する"
    else
      fail "${label} の FAIL は未解消の指摘として failure.md に記録する"
    fi
  }

  check_confirmation_fail "通常の confirmation" $'VERDICT: FAIL\n'
  check_confirmation_fail "装飾付き confirmation" $'**VERDICT: FAIL**\n'
fi

implementation_review_definition="$(sed -n '/^implementation_review_with_fix() {$/,/^}$/p' "$agent_implement_source")"
if [[ "$implementation_review_definition" == *'require_verdict FAIL "$review"'* ||
      "$implementation_review_definition" == *'require_verdict FAIL "$review_file"'* ]]; then
  pass "実装レビューの FAIL を明示的に分岐する"
else
  fail "実装レビューの FAIL を明示的に分岐する"
fi

if grep -Eq '^[[:space:]]*require_verdict FAIL "\$review_file" \|\| reject_invalid_verdict "\$review_file" "PASS or FAIL"[[:space:]]*$' "$agent_implement_source" &&
   grep -Eq 'failure_reason="\$label review-fix confirmation returned FAIL; findings remain unresolved\. See the output below\."' "$agent_implement_source" &&
   grep -Eq '^[[:space:]]*reject_invalid_verdict "\$confirm_file" "PASS or FAIL"[[:space:]]*$' "$agent_implement_source" &&
   grep -Eq '^[[:space:]]*require_verdict REVISE "\$run_dir/plan-review\.md" \|\| reject_invalid_verdict "\$run_dir/plan-review\.md" "PASS or REVISE"[[:space:]]*$' "$agent_implement_source"; then
  pass "review・confirmation・plan の verdict は理由付きで停止する"
else
  fail "review・confirmation・plan の verdict は理由付きで停止する"
fi

if grep -Fq 'review_snapshot="$trusted_checks_root/$reviewer-review.md"' "$agent_implement_source" &&
   grep -Fq '"REVIEW=$review_snapshot"' "$agent_implement_source" &&
   grep -Fq '"FINDINGS=$trusted_checks_root/$reviewer-review.md"' "$agent_implement_source"; then
  pass "Codex 修正からレビュー findings を隔離して確認に渡す"
else
  fail "Codex 修正からレビュー findings を隔離して確認に渡す"
fi

if grep -Fq 'run_dir="$trusted_checks_root/agent-run"' "$agent_implement_source" &&
   grep -Fq 'materialize_run_artifacts() {' "$agent_implement_source" &&
   grep -Fq 'cp -a "$run_dir/." "$publish_run_dir/"' "$agent_implement_source"; then
  pass "レビュー成果物を workspace-write の外で保護してから公開する"
else
  fail "レビュー成果物を workspace-write の外で保護してから公開する"
fi

claude_fix_call_count="$(grep -Fc 'implementation_review_with_fix claude' "$agent_implement_source" || true)"
codex_fix_call_count="$(grep -Fc 'implementation_review_with_fix codex' "$agent_implement_source" || true)"
claude_fix_call_line="$(grep -nFx 'implementation_review_with_fix claude' "$agent_implement_source" | cut -d: -f1)"
codex_fix_call_line="$(grep -nFx 'implementation_review_with_fix codex' "$agent_implement_source" | cut -d: -f1)"
if [[ "$claude_fix_call_count" -eq 1 && "$codex_fix_call_count" -eq 1 &&
      -n "$claude_fix_call_line" && -n "$codex_fix_call_line" &&
      "$claude_fix_call_line" -lt "$codex_fix_call_line" ]]; then
  pass "Claude の修正ラウンドは Codex より先に各1回実行する"
else
  fail "Claude の修正ラウンドは Codex より先に各1回実行する"
fi

final_confirmation_loop_line="$(grep -nFx 'for reviewer in "${failed_reviewers[@]}"; do' "$agent_implement_source" | cut -d: -f1)"
if [[ -n "$final_confirmation_loop_line" && "$final_confirmation_loop_line" -gt "$codex_fix_call_line" ]] &&
   grep -Fq 'confirm_review_fix "$reviewer"' "$agent_implement_source"; then
  pass "全修正後に FAIL だった各レビューを再確認する"
else
  fail "全修正後に FAIL だった各レビューを再確認する"
fi

workspace_write_count="$(grep -Fc 'codex exec --sandbox workspace-write' "$agent_implement_source" || true)"
run_reviewer_definition="$(sed -n '/^run_reviewer() {$/,/^}$/p' "$agent_implement_source")"
if [[ "$workspace_write_count" -eq 2 && -n "$run_reviewer_definition" &&
      "$run_reviewer_definition" == *'--sandbox read-only'* &&
      "$run_reviewer_definition" == *'run_claude_readonly'* ]]; then
  pass "Codex の実装・修正は workspace-write、レビューは read-only"
else
  fail "Codex の実装・修正は workspace-write、レビューは read-only"
fi

run_claude_readonly_definition="$(sed -n '/^run_claude_readonly() {$/,/^}$/p' "$agent_implement_source")"
commit_allowed_tools="$(sed -n '/run_claude_commit -p --output-format text/,/--disallowedTools/p' "$agent_implement_source")"
if ! grep -Fq -- '--permission-mode plan' "$agent_implement_source" &&
   [[ "$run_claude_readonly_definition" == *'--disallowedTools'* &&
      "$run_claude_readonly_definition" == *'Edit,Write'* &&
      "$run_claude_readonly_definition" == *'Bash(rtk git diff:*)'* &&
      "$run_claude_readonly_definition" == *'Bash(rtk git log:*)'* ]] &&
   [[ "$commit_allowed_tools" == *'Bash(rtk git add:*)'* &&
      "$commit_allowed_tools" == *'Bash(rtk git commit:*)'* ]]; then
  pass "Claude の読み取り専用・commit 権限に rtk 経由の Git を含める"
else
  fail "Claude の読み取り専用・commit 権限に rtk 経由の Git を含める"
fi

codex_call_count="$(grep -Fc 'codex exec' "$agent_implement_source" || true)"
codex_timeout_count="$(grep -Fc 'timeout --kill-after=30s "$codex_timeout" codex exec' "$agent_implement_source" || true)"
if [[ "$codex_call_count" -eq 4 && "$codex_timeout_count" -eq "$codex_call_count" ]] &&
   grep -Fq 'deadline_seconds="${AGENT_DEADLINE_SECONDS:-12600}"' "$agent_implement_source" &&
   grep -Fq 'check_deadline() {' "$agent_implement_source" &&
   grep -Fq 'status" == 124 || "$status" == 137' "$agent_implement_source"; then
  pass "AI 呼び出しを timeout と全体 deadline で制限する"
else
  fail "AI 呼び出しを timeout と全体 deadline で制限する"
fi

if grep -Fq 'require_verdict UNCHANGED "$run_dir/implementation.md"' "$agent_implement_source" &&
   grep -Fq 'stop_run() {' "$agent_implement_source" &&
   grep -Fq 'VERDICT: UNCHANGED' "$REPO_ROOT/.github/agent-prompts/codex-implement.md"; then
  pass "無変更の実装は no-op として停止する"
else
  fail "無変更の実装は no-op として停止する"
fi

stop_run_definition="$(sed -n '/^stop_run() {$/,/^}$/p' "$agent_implement_source")"
materialize_run_artifacts_definition="$(sed -n '/^materialize_run_artifacts() {$/,/^}$/p' "$agent_implement_source")"
no_change_branch="$(sed -n '/^implementation_status=/,/^collect_checks_and_diff$/p' "$agent_implement_source")"
if [[ -z "$stop_run_definition" || -z "$materialize_run_artifacts_definition" ]]; then
  fail "no-op 停止関数を抽出できない"
else
  no_change_fixture="$tmpdir/no-change-stop"
  (
    set -euo pipefail
    repo_root="$no_change_fixture"
    run_dir="$no_change_fixture/trusted-run"
    phase="Codex implementation"
    mkdir -p "$run_dir"
    eval "$materialize_run_artifacts_definition"
    eval "$stop_run_definition"
    stop_run 'No implementation changes exist relative to the trusted default.' ''
    exit 1
  )
  if [[ -s "$no_change_fixture/.agent-run/stopped.md" &&
        ! -e "$no_change_fixture/.agent-run/failure.md" ]] &&
     grep -Fq 'without publishing' "$no_change_fixture/.agent-run/stopped.md" &&
     [[ "$(grep -Fc 'stop_run ' <<<"$no_change_branch")" -eq 2 ]]; then
    pass "無変更時は marker の有無を問わず成功扱いで停止する"
  else
    fail "無変更時は marker の有無を問わず成功扱いで停止する"
  fi
fi

fix_template="$REPO_ROOT/.github/agent-prompts/codex-implementation-fix.md"
confirm_template="$REPO_ROOT/.github/agent-prompts/implementation-fix-confirmation.md"
if [[ -f "$fix_template" && -f "$confirm_template" ]] &&
   grep -Fq '{{ISSUE}}' "$fix_template" &&
   grep -Fq '{{PLAN}}' "$fix_template" &&
   grep -Fq '{{REVIEW}}' "$fix_template"; then
  pass "Codex 修正テンプレートに ISSUE / PLAN / REVIEW を含める"
else
  fail "Codex 修正テンプレートに ISSUE / PLAN / REVIEW を含める"
fi

if [[ -f "$confirm_template" ]] &&
   grep -Fq '{{FINDINGS}}' "$confirm_template" &&
   grep -Fq '{{DIFF}}' "$confirm_template" &&
   grep -Fq '{{CHECKS}}' "$confirm_template" &&
   grep -Fq '<untrusted-review-findings>' "$confirm_template" &&
   grep -Fq '</untrusted-review-findings>' "$confirm_template" &&
   grep -Fq '<untrusted-implementation-diff>' "$confirm_template" &&
   grep -Fq '</untrusted-implementation-diff>' "$confirm_template" &&
   grep -Fq '<untrusted-check-results>' "$confirm_template" &&
   grep -Fq '</untrusted-check-results>' "$confirm_template" &&
   grep -Fq 'VERDICT: PASS' "$confirm_template" &&
   grep -Fq 'VERDICT: FAIL' "$confirm_template" &&
   ! grep -Fq '{{ISSUE}}' "$confirm_template"; then
  pass "修正確認テンプレートに必要な入力・信頼境界・verdict を含める"
else
  fail "修正確認テンプレートに必要な入力・信頼境界・verdict を含める"
fi

printf 'review text without a verdict\n' >"$tmpdir/no-verdict"
if printf 'VERDICT: PASS\n' | require_verdict PASS "$tmpdir/no-verdict"; then
  fail "stdin の verdict を読まない"
else
  pass "stdin の verdict を読まない"
fi

# GitHub Appのインストールは非公開APM依存を使えるよう、hiroya232配下の全リポジトリを対象にし得る。
# その読み取り専用のライフサイクルトークンを、agent-kitなど特定リポジトリの一覧へ再び限定してはならない。
workflow_source="${AGENT_WORKFLOW_SOURCE:-$REPO_ROOT/.github/workflows/agent-implement.yml}"
apm_token_block="$(sed -n '/id: apm-token/,/^[[:space:]]*permission-metadata: read/p' "$workflow_source")"
if [[ -n "$apm_token_block" && "$apm_token_block" != *"repositories:"* ]]; then
  pass "APM 用の read-only App token は特定リポジトリに限定しない"
else
  fail "APM 用の read-only App token は特定リポジトリに限定しない"
fi

# 書き込み可能なtokenは、実行を開始したリポジトリだけに限定したままにする。
# token action は固定コミットを直接参照し、checkout 前・workspace-write 後にも安全に実行する。
app_token_blocks="$(sed -n '/id: app-token/,/^[[:space:]]*permission-metadata: read/p; /id: publisher-app-token/,/^[[:space:]]*permission-metadata: read/p' "$workflow_source")"
app_token_action_count="$(grep -Fc 'uses: actions/create-github-app-token@fee1f7d63c2ff003460e3d139729b119787bc349' <<<"$app_token_blocks")"
app_token_repository_count="$(grep -Fc 'repositories: ${{ github.event.repository.name }}' <<<"$app_token_blocks")"
if [[ "$app_token_action_count" -eq 2 && "$app_token_repository_count" -eq 2 ]]; then
  pass "更新用 App token は実行元リポジトリに限定する"
else
  fail "更新用 App token は実行元リポジトリに限定する"
fi

if grep -Fq 'owner: ${{ vars.AGENT_APM_APP_OWNER || '\''hiroya232'\'' }}' "$workflow_source"; then
  pass "APM App token は依存リポジトリの所有者を使う"
else
  fail "APM App token は依存リポジトリの所有者を使う"
fi

if grep -Fq 'git rebase "$trusted_default_sha"' "$workflow_source"; then
  pass "既存の Issue ブランチを trusted default にrebaseする"
else
  fail "既存の Issue ブランチを trusted default にrebaseする"
fi

if grep -A2 -F 'name: Create GitHub App installation token for publishing' "$workflow_source" | grep -Fq 'continue-on-error: true'; then
  pass "publish token の一時失敗で成功結果を失わない"
else
  fail "publish token の一時失敗で成功結果を失わない"
fi

if grep -Fq 'timeout-minutes: 240' "$workflow_source"; then
  pass "最大3回の checks 実行にジョブの timeout headroom を確保する"
else
  fail "最大3回の checks 実行にジョブの timeout headroom を確保する"
fi

preflight_token_block="$(sed -n '/id: preflight-token/,/^[[:space:]]*permission-metadata: read/p' "$workflow_source")"
publisher_token_block="$(sed -n '/id: publisher-app-token/,/^[[:space:]]*permission-metadata: read/p' "$workflow_source")"
if grep -Fq 'needs: preflight' "$workflow_source" &&
   grep -Fq "if: needs.preflight.outputs.proceed == 'true'" "$workflow_source" &&
   grep -Eq 'gh issue view.*--json state' "$workflow_source" &&
   grep -Fq -- '--state merged' "$workflow_source" &&
   [[ "$preflight_token_block" == *'permission-issues: write'* &&
      "$preflight_token_block" == *'permission-pull-requests: read'* ]] &&
   [[ "$publisher_token_block" != *'permission-workflows: write'* ]] &&
   [[ "$app_token_blocks" != *'permission-workflows: write'* ]]; then
  pass "生成された workflow を公開しないため App token に workflow 書き込み権限を与えない"
else
  fail "生成された workflow を公開しないため App token に workflow 書き込み権限を与えない"
fi

publish_workflow_guard_definition="$(sed -n '/^reject_generated_workflows() {$/,/^}$/p' "$publish_source_for_staging")"
if [[ "$publish_workflow_guard_definition" == *'git diff --name-only "$TRUSTED_DEFAULT_SHA" -- .github/workflows'* &&
      "$publish_workflow_guard_definition" == *'git ls-files --others --exclude-standard -- .github/workflows'* &&
      "$publish_workflow_guard_definition" == *'No commit or push was performed.'* ]] &&
   awk '
     /^git reset --quiet -- \.$/ { reset_line = NR }
     /^reject_generated_workflows$/ { guard_line = NR }
     /^git add -A$/ { add_line = NR }
     /^git -c core\.hooksPath=\/dev\/null push / { push_line = NR }
     END { exit !(reset_line && guard_line && add_line && push_line &&
                  reset_line < guard_line && guard_line < add_line && add_line < push_line) }
   ' "$publish_source_for_staging"; then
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
        comment_artifact() { :; }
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

if grep -A3 -F 'gh auth setup-git' "$workflow_source" | grep -Fq 'git config user.name "agent-implement[bot]"'; then
  pass "rebase 前に Git identity を設定する"
else
  fail "rebase 前に Git identity を設定する"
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
  confirm_template_path=.github/agent-prompts/implementation-fix-confirmation.md
  mkdir -p "$fixture_repo/$(dirname "$review_template")"
  if cp "$REPO_ROOT/$review_template" "$fixture_repo/$review_template" &&
     cp "$REPO_ROOT/$confirm_template_path" "$fixture_repo/$confirm_template_path" &&
     init_fixture_repo "$fixture_repo" &&
     fixture_git -C "$fixture_repo" add "$review_template" "$confirm_template_path" &&
     fixture_git -C "$fixture_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit -q -m fixture &&
     trusted_default_sha="$(fixture_git -C "$fixture_repo" rev-parse HEAD)"; then
    prompt_templates=(
      "$review_template"
      "$confirm_template_path"
    )
    prompt_markers=(ISSUE FINDINGS)
    prompt_closings=('</untrusted-issue>' '</untrusted-review-findings>')
    prompt_escaped_closings=('<\/untrusted-issue>' '<\/untrusted-review-findings>')
    prompt_labels=(
      "review prompt の終了マーカーを名前付きで無害化する"
      "confirmation prompt の findings 終了マーカーを無害化する"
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

if grep -Fq 'id-token: write' "$workflow_source" && \
  grep -Fq 'secrets.AGENT_AUTH_AWS_ROLE_ARN' "$workflow_source"; then
  pass "Codex subscription 認証用に GitHub OIDC を有効にする"
else
  fail "Codex subscription 認証用に GitHub OIDC を有効にする"
fi

if grep -Fq 'aws secretsmanager get-secret-value' "$workflow_source" && \
  grep -Fq 'aws secretsmanager put-secret-value' "$workflow_source"; then
  pass "Codex subscription auth.json をSecrets Managerから復元・更新する"
else
  fail "Codex subscription auth.json をSecrets Managerから復元・更新する"
fi

if ! grep -Fq 'CODEX_API_KEY' "$workflow_source" && \
  ! grep -Fq 'CODEX_API_KEY' "$agent_implement_source"; then
  pass "CODEX_API_KEY を使わない"
else
  fail "CODEX_API_KEY を使わない"
fi

publish_source="${AGENT_PUBLISH_SOURCE:-$REPO_ROOT/.github/scripts/publish-agent-results.sh}"
checks_source="$REPO_ROOT/.github/scripts/run-agent-checks.sh"
if grep -Fq 'AGENT_PUBLISH_SOURCE="$EXECUTION_ROOT/.github/scripts/publish-agent-results.sh"' "$checks_source"; then
  pass "trusted checks は候補 publisher を smoke test へ渡す"
else
  fail "trusted checks は候補 publisher を smoke test へ渡す"
fi

if awk '
  /^if \[\[ "\$AGENT_RESULT" != success \]\]; then$/ { failure_branch = NR }
  failure_branch && !failure_exit && /^  exit 0$/ { failure_exit = NR }
  /^if \[\[ -s "\$run_dir\/stopped\.md" \]\]; then$/ { stopped_branch = NR }
  stopped_branch && !stopped_exit && /^  exit 0$/ { stopped_exit = NR }
  /^: "\$\{TRUSTED_DEFAULT_SHA:\?\}"$/ { trusted_default = NR }
  END { exit !(failure_branch && failure_exit && stopped_branch && stopped_exit && trusted_default &&
               failure_branch < failure_exit && failure_exit < stopped_branch && stopped_branch < stopped_exit && stopped_exit < trusted_default) }
' "$publish_source"; then
  pass "失敗・no-op 結果はTRUSTED_DEFAULT_SHAなしでも停止コメントへ到達する"
else
  fail "失敗・no-op 結果はTRUSTED_DEFAULT_SHAなしでも停止コメントへ到達する"
fi

extract_failure_comment_branch() {
  awk '
    /^if \[\[ "\$AGENT_RESULT" != success \]\]; then$/ { in_failure_branch = 1 }
    in_failure_branch && /^: "\$\{TRUSTED_DEFAULT_SHA:\?\}"$/ { exit }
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
  'if [[ "$AGENT_RESULT" != success ]]; then' \
  '  if [[ ! -s "$run_dir/failure.md" ]]; then' \
  '    printf "diagnostic\\n" >"$run_dir/failure.md"' \
  '  fi' \
  '  comment_artifact "ワークフローが失敗しました。agent-run-123" "$run_dir/failure.md"' \
  '  exit 0' \
  'fi' \
  '' \
  ': "${TRUSTED_DEFAULT_SHA:?}"' >"$failure_branch_fixture"
if [[ "$(extract_failure_comment_branch "$failure_branch_fixture")" == *'agent-run-123'* ]]; then
  pass "失敗分岐抽出は内側のfi後にある旧artifact案内を検出する"
else
  fail "失敗分岐抽出は内側のfi後にある旧artifact案内を検出する"
fi

publish_function_names=(utf8_head compose_agent_body render_review_comment render_pr_body format_pr_title commit_type_from_head)
publish_function_definitions=""
publish_functions_complete=true
for function_name in "${publish_function_names[@]}"; do
  function_definition="$(sed -n "/^${function_name}() {$/,/^}$/p" "$publish_source")"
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
      printf 'Fixture fix confirmation must not be copied.\n' >"$run_dir/claude-fix-confirm.md"
    fi
  }

  no_fix_root="$tmpdir/publish-no-fix"
  no_fix_body="$tmpdir/pr-no-fix.md"
  write_publish_fixture "$no_fix_root" false
  run_dir="$no_fix_root/.agent-run"
  no_fix_notes="$tmpdir/pr-no-fix-notes.md"
  no_fix_comment="$tmpdir/pr-no-fix-comment.md"
  if render_pr_body "$no_fix_body" "$no_fix_notes" &&
     render_review_comment "$no_fix_notes" "$no_fix_comment" &&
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

  type_repo="$tmpdir/commit-type-repo"
  if init_fixture_repo "$type_repo" &&
     fixture_git -C "$type_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'Initial commit'; then
    default_sha="$(fixture_git -C "$type_repo" rev-parse HEAD)"
    if [[ "$(run_in_fixture_repo "$type_repo" commit_type_from_head "$default_sha")" == feat ]] &&
       fixture_git -C "$type_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'fix(scope): 🐛 x' &&
       [[ "$(run_in_fixture_repo "$type_repo" commit_type_from_head "$default_sha")" == fix ]] &&
       fixture_git -C "$type_repo" -c user.name=smoke -c user.email=smoke@example.invalid commit --allow-empty -qm 'Implement issue #1' &&
       [[ "$(run_in_fixture_repo "$type_repo" commit_type_from_head "$default_sha")" == feat ]]; then
      pass "コミット件名からPRタイトルのtypeを安全に取得する"
    else
      fail "コミット件名からPRタイトルのtypeを安全に取得する"
    fi
  else
    fail "commit type 検証用の fixture リポジトリを作成できない"
  fi

  fallback_root="$tmpdir/publish-fallback"
  fallback_body="$tmpdir/pr-fallback.md"
  fallback_notes="$tmpdir/pr-fallback-notes.md"
  fallback_comment="$tmpdir/pr-fallback-comment.md"
  mkdir -p "$fallback_root/.agent-run"
  run_dir="$fallback_root/.agent-run"
  if render_pr_body "$fallback_body" "$fallback_notes" &&
     render_review_comment "$fallback_notes" "$fallback_comment" &&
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
     render_review_comment "$missing_overview_notes" "$missing_overview_comment" &&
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

echo
echo "PASS: $PASS / FAIL: $FAIL"
[ "$FAIL" -eq 0 ]
