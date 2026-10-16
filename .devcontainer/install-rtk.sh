#!/bin/sh
# RTK (Token Killer) を固定バージョン・固定ダイジェストでインストールする。
# DevContainer の Dockerfile が使う。
# 利用側のホスト向けセットアップからも同じスクリプトを呼べる（導入先は RTK_INSTALL_DIR で変える）。
#
# 上流のリリースはアセットを後から差し替えられる (immutable release ではない)。
# アーカイブと同じリリースの checksums.txt では、両方が差し替えられても検査を通る。
# そのため期待する SHA-256 をこのファイルに固定する。
#
# 更新手順: RTK_VERSION と下の 4 つのダイジェストを揃えて書き換える。
#   gh api repos/rtk-ai/rtk/releases/tags/<tag> --jq '.assets[] | "\(.name) \(.digest)"'
set -eu

RTK_VERSION=v0.49.0
INSTALL_DIR="${RTK_INSTALL_DIR:-$HOME/.local/bin}"

case "$(uname -s)/$(uname -m)" in
  Linux/x86_64 | Linux/amd64)
    target=x86_64-unknown-linux-musl
    expected=7278231dfd7e6a730a4ab7f847b195bcf02289c2d57622b0dab75a6411100c8f
    ;;
  Linux/aarch64 | Linux/arm64)
    target=aarch64-unknown-linux-gnu
    expected=c8ea4b6560841e73157c134fd4a3293914c6ede42e786ee985cf491fde691ba7
    ;;
  Darwin/x86_64)
    target=x86_64-apple-darwin
    expected=d297388f4a8a786e79abe5f55b80451725bfe8c5835b4736c05d7cff4d68f627
    ;;
  Darwin/arm64 | Darwin/aarch64)
    target=aarch64-apple-darwin
    expected=bbbfebabb22686993a80da731aa4d5d35116fb8ae24abb00608efa028e13ae01
    ;;
  *)
    echo "rtk: unsupported platform: $(uname -s)/$(uname -m)" >&2
    exit 1
    ;;
esac

if command -v sha256sum >/dev/null 2>&1; then
  sha256() { sha256sum "$1" | awk '{print $1}'; }
else
  sha256() { shasum -a 256 "$1" | awk '{print $1}'; }
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL "https://github.com/rtk-ai/rtk/releases/download/${RTK_VERSION}/rtk-${target}.tar.gz" -o "$tmp/rtk.tar.gz"

actual=$(sha256 "$tmp/rtk.tar.gz")
if [ "$actual" != "$expected" ]; then
  echo "rtk: checksum mismatch for ${target}: expected=${expected} actual=${actual}" >&2
  exit 1
fi

# 検証済みアーカイブから rtk だけを取り出す。
tar -xzf "$tmp/rtk.tar.gz" -C "$tmp" rtk
mkdir -p "$INSTALL_DIR"
mv "$tmp/rtk" "$INSTALL_DIR/rtk"
chmod +x "$INSTALL_DIR/rtk"
echo "rtk ${RTK_VERSION} installed to ${INSTALL_DIR}/rtk"
