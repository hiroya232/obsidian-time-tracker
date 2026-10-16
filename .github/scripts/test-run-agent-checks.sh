#!/usr/bin/env bash
# run-agent-checks.sh の package manager 判定を、スタブの npm / pnpm で検証する。
# 使い方: .github/scripts/test-run-agent-checks.sh
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="$script_dir/run-agent-checks.sh"

tmp_root="$(mktemp -d)"
trap 'rm -rf "$tmp_root"' EXIT

failures=0

# 各テストの作業ディレクトリを作る。
# 呼び出しを記録するスタブ npm / pnpm と、何もしない check-claude-workflow.sh を置く。
# 第2引数が with-pnpm のときだけ pnpm スタブを PATH に置く。
setup_case() {
  local name="$1" pnpm_mode="${2:-with-pnpm}"
  case_dir="$tmp_root/$name"
  mkdir -p "$case_dir/bin" "$case_dir/.github/scripts"
  : >"$case_dir/calls.log"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$case_dir/.github/scripts/check-claude-workflow.sh"
  for tool in npm $([[ "$pnpm_mode" == "with-pnpm" ]] && echo pnpm); do
    printf '#!/usr/bin/env bash\necho "%s $*" >>"%s/calls.log"\n' "$tool" "$case_dir" >"$case_dir/bin/$tool"
    chmod +x "$case_dir/bin/$tool"
  done
  printf '{"scripts":{"lint":"x","test":"x","build":"x"}}\n' >"$case_dir/package.json"
}

# pnpm が無い環境を再現するため、jq と bash の入ったディレクトリだけを PATH に置く。
minimal_path() {
  local dir="$case_dir/minimal-bin"
  mkdir -p "$dir"
  ln -sf "$(command -v jq)" "$dir/jq"
  ln -sf "$(command -v bash)" "$dir/bash"
  ln -sf "$(command -v dirname)" "$dir/dirname"
  echo "$case_dir/bin:$dir"
}

# run_case <期待する終了コード> <期待する calls.log の内容> [PATH]
run_case() {
  local expected_status="$1" expected_calls="$2" path_override="${3:-$case_dir/bin:$PATH}"
  local status=0
  (cd "$case_dir" && PATH="$path_override" bash "$target" >"$case_dir/out.log" 2>&1) || status=$?
  local actual_calls
  actual_calls="$(cat "$case_dir/calls.log")"
  if [[ "$status" == "$expected_status" && "$actual_calls" == "$expected_calls" ]]; then
    echo "ok: $current"
  else
    echo "NG: $current (status=$status, expected=$expected_status)" >&2
    echo "--- calls ---" >&2
    echo "$actual_calls" >&2
    echo "--- output ---" >&2
    cat "$case_dir/out.log" >&2
    failures=$((failures + 1))
  fi
}

current="npm のみ: npm ci と npm run を実行する"
setup_case npm-only
touch "$case_dir/package-lock.json"
run_case 0 "npm ci
npm run lint
npm run test
npm run build"

current="pnpm のみ: pnpm install --frozen-lockfile と pnpm run を実行する"
setup_case pnpm-only
touch "$case_dir/pnpm-lock.yaml"
run_case 0 "pnpm install --frozen-lockfile
pnpm run lint
pnpm run test
pnpm run build"

current="両方あり: 理由を出力して失敗し、何も実行しない"
setup_case both-locks
touch "$case_dir/package-lock.json" "$case_dir/pnpm-lock.yaml"
run_case 1 ""
grep -q "どちらを使うか決められない" "$case_dir/out.log" || {
  echo "NG: $current (理由が出力されていない)" >&2
  failures=$((failures + 1))
}

current="ロックファイルなし: インストールせず npm run を実行する"
setup_case no-lock
run_case 0 "npm run lint
npm run test
npm run build"

current="pnpm が無い: 原因が分かるメッセージで失敗する"
setup_case pnpm-missing without-pnpm
touch "$case_dir/pnpm-lock.yaml"
run_case 1 "" "$(minimal_path)"
grep -q "pnpm が見つからない" "$case_dir/out.log" || {
  echo "NG: $current (原因が出力されていない)" >&2
  failures=$((failures + 1))
}

if ((failures > 0)); then
  echo "$failures 件のテストが失敗した" >&2
  exit 1
fi
echo "全テスト成功"
