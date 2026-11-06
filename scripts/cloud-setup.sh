#!/bin/bash
# クラウド開発環境のセットアップスクリプトに、全体をそのまま貼り付けて使う。
# セットアップスクリプトは private のリポジトリを取得できないため、呼び出しではなく貼り付けで使う。
# リポジトリと mise が使える前に動くので、CLI は mise で入れる規約（AGENTS.md）の例外として直接入れる。
#
# 行うのはセットアップ時に1回の処理（CLI の導入）だけである。
# セッション開始のたびに行う処理は scripts/cloud-start.sh にある。
set -euo pipefail

# APM (Agent Package Manager)
# インストーラは main ブランチではなく、リリース tag の commit SHA で固定する。
# 更新手順: apm.lock.yaml の apm_version を上げたら、次のコマンドで commit SHA を取り、
# APM_VERSION と APM_INSTALLER_SHA を揃えて書き換える。
#   gh api repos/microsoft/apm/commits/vX.Y.Z --jq .sha
APM_VERSION=v0.31.0
APM_INSTALLER_SHA=8fd10ac5eafee7ca77d41cc34ba139d812fdacd5

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# パイプで sh に渡すと、取得に失敗しても空の入力で成功扱いになるため、いったんファイルに保存する。
curl -fsSL "https://raw.githubusercontent.com/microsoft/apm/${APM_INSTALLER_SHA}/install.sh" -o "$tmp/apm-install.sh"
VERSION="$APM_VERSION" APM_INSTALL_DIR=/usr/local/bin APM_LIB_DIR=/usr/local/lib/apm sh "$tmp/apm-install.sh"
apm --version

# RTK (Token Killer) と mise
# 上流のリリースはアセットを後から差し替えられる（immutable release ではない）。
# アーカイブと同じリリースの checksums.txt では、両方が差し替えられても検査を通る。
# そのため期待する SHA-256 をこのファイルに固定する。
# 更新手順: 版と、アーキテクチャごとのダイジェストを揃えて書き換える。
#   RTK:  gh api repos/rtk-ai/rtk/releases/tags/<tag> --jq '.assets[] | "\(.name) \(.digest)"'
#   mise: curl -fsSL https://github.com/jdx/mise/releases/download/<tag>/SHASUMS256.txt
# mise の版は .github/workflows/ci.yml の mise と同じにする。
# mise で入れるツール（Playwright CLI など）は .mise/conf.d/ にあり、セッション開始のたびに scripts/cloud-start.sh が入れる。
RTK_VERSION=v0.49.0
MISE_VERSION=v2026.10.7
case "$(uname -m)" in
  x86_64 | amd64)
    rtk_target=x86_64-unknown-linux-musl
    rtk_expected=7278231dfd7e6a730a4ab7f847b195bcf02289c2d57622b0dab75a6411100c8f
    mise_target=linux-x64
    mise_expected=3d31e3a53e8041b278ca999a4772d4575583098025384126e7aa8a31e0dac11c
    ;;
  aarch64 | arm64)
    rtk_target=aarch64-unknown-linux-gnu
    rtk_expected=c8ea4b6560841e73157c134fd4a3293914c6ede42e786ee985cf491fde691ba7
    mise_target=linux-arm64
    mise_expected=67bfc43bcc28de3a461b29fcf13a94a06019e4a1d3be37e4ff2c1347a576449b
    ;;
  *)
    echo "unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

# install_cli <名前> <URL> <期待する SHA-256> <アーカイブ内の実行ファイルのパス>
# 検査に失敗すると sha256sum が非 0 で終わり、set -e で止まる。
install_cli() {
  curl -fsSL "$2" -o "$tmp/$1.tar.gz"
  echo "$3  $tmp/$1.tar.gz" | sha256sum -c --quiet -
  tar -xzf "$tmp/$1.tar.gz" -C "$tmp" "$4"
  install -m 0755 "$tmp/$4" "/usr/local/bin/$1"
  "$1" --version
}

install_cli rtk "https://github.com/rtk-ai/rtk/releases/download/${RTK_VERSION}/rtk-${rtk_target}.tar.gz" "$rtk_expected" rtk
install_cli mise "https://github.com/jdx/mise/releases/download/${MISE_VERSION}/mise-${MISE_VERSION}-${mise_target}.tar.gz" "$mise_expected" mise/bin/mise

# RTK のフックを ~/.claude/settings.json に追加する。
mkdir -p ~/.claude
rtk init -g --auto-patch
