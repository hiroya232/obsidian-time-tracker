#!/usr/bin/env bash
# テンプレートの更新を、基点を共通祖先とする3-wayマージとして作業ツリーに当てる。
# 使い方: bash sync.sh [基点の SHA | empty]（empty は初回同期）
# 基点を省略すると、.aidd-template/.version の最初の SHA を使う。
# SHA が無く、履歴にも SHA が無ければ初回同期になる。
# コミットは作らず、HEAD は変えない。競合は未マージのエントリとして残る。
set -eu

# 利用側が自分で持つファイル。テンプレートの変更を反映しない。
# AGENTS.md は apm.yml から生成されるため、apm.yml と同じ扱いにする。
excluded=(apm.lock.yaml apm.yml README.md AGENTS.md .aidd-template/.version)
version=.aidd-template/.version

cd "$(git rev-parse --show-toplevel)"
test -z "$(git status --porcelain)" || {
  echo "作業ツリーがクリーンではない" >&2
  exit 1
}

# 除外パスを取り除いたツリーを作る。
filtered_tree() {
  local index
  index=$(mktemp -u)
  GIT_INDEX_FILE=$index git read-tree "$1"
  GIT_INDEX_FILE=$index git rm -rfq --cached --ignore-unmatch -- "${excluded[@]}"
  GIT_INDEX_FILE=$index git write-tree
  rm -f "$index"
}

head=$(git rev-parse HEAD)
base_ref=${1-}
if [ -z "$base_ref" ]; then
  # SHA が無くても、過去に書かれたことがあれば初回同期ではない（.version が消えた・空になった）。
  [ -f "$version" ] && base_ref=$(awk '!/^#/ && NF { print $1; exit }' "$version")
  if [ -z "$base_ref" ]; then
    if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
      echo "浅い clone では $version の履歴を判定できない。git fetch --unshallow してから実行する" >&2
      exit 1
    fi
    if git log -p --format= -- "$version" | grep -Eq '^[-+][0-9a-f]{40,}$'; then
      echo "$version の履歴に SHA があるが、今は無い。復元するか、基点を引数で指定する" >&2
      exit 1
    fi
    base_ref=empty
  fi
fi

if [ "$base_ref" = empty ]; then
  base_tree=$(git mktree </dev/null)
else
  base_tree=$(git rev-parse --verify "$base_ref^{tree}") || {
    echo "基点 $base_ref が見つからない" >&2
    exit 1
  }
fi

# 基点を親に持つ2つのコミットを作り、通常の merge の共通祖先にする。
base=$(git commit-tree "$(filtered_tree "$base_tree")" -m base)
ours=$(git commit-tree "$(git rev-parse 'HEAD^{tree}')" -p "$base" -m ours)
theirs=$(git commit-tree "$(filtered_tree template/main)" -p "$base" -m theirs)

git update-ref HEAD "$ours"
git merge --no-commit --no-ff -q "$theirs" >/dev/null || true
git merge --quit
git update-ref HEAD "$head"
