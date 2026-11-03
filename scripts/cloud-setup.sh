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

# RTK (Token Killer)
# 上流のリリースはアセットを後から差し替えられる（immutable release ではない）。
# アーカイブと同じリリースの checksums.txt では、両方が差し替えられても検査を通る。
# そのため期待する SHA-256 をこのファイルに固定する。
# 更新手順: RTK_VERSION と下のダイジェストを揃えて書き換える。
#   gh api repos/rtk-ai/rtk/releases/tags/<tag> --jq '.assets[] | "\(.name) \(.digest)"'
RTK_VERSION=v0.49.0
case "$(uname -m)" in
  x86_64 | amd64)
    rtk_target=x86_64-unknown-linux-musl
    rtk_expected=7278231dfd7e6a730a4ab7f847b195bcf02289c2d57622b0dab75a6411100c8f
    ;;
  aarch64 | arm64)
    rtk_target=aarch64-unknown-linux-gnu
    rtk_expected=c8ea4b6560841e73157c134fd4a3293914c6ede42e786ee985cf491fde691ba7
    ;;
  *)
    echo "rtk: unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

curl -fsSL "https://github.com/rtk-ai/rtk/releases/download/${RTK_VERSION}/rtk-${rtk_target}.tar.gz" -o "$tmp/rtk.tar.gz"
rtk_actual=$(sha256sum "$tmp/rtk.tar.gz" | awk '{print $1}')
if [ "$rtk_actual" != "$rtk_expected" ]; then
  echo "rtk: checksum mismatch for ${rtk_target}: expected=${rtk_expected} actual=${rtk_actual}" >&2
  exit 1
fi
tar -xzf "$tmp/rtk.tar.gz" -C "$tmp" rtk
install -m 0755 "$tmp/rtk" /usr/local/bin/rtk
rtk --version

# RTK のフックを ~/.claude/settings.json に追加する。
mkdir -p ~/.claude
rtk init -g --auto-patch
