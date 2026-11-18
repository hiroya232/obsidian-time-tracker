#!/bin/bash
# クラウド開発環境のセットアップスクリプトの欄に、全体をそのまま貼り付ける。
# 理由と版の更新手順は .aidd/README.md の「クラウド開発環境のセットアップ」にある。
set -euo pipefail

# ===== セットアップ時に1回実行する部分（CLI の導入） =====
APM_VERSION=v0.31.0
APM_INSTALLER_SHA=8fd10ac5eafee7ca77d41cc34ba139d812fdacd5
RTK_VERSION=v0.49.0
MISE_VERSION=v2026.10.7

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# パイプで sh に渡すと、取得に失敗しても空の入力で成功扱いになるため、保存してから実行する。
curl -fsSL "https://raw.githubusercontent.com/microsoft/apm/${APM_INSTALLER_SHA}/install.sh" -o "$tmp/apm-install.sh"
VERSION="$APM_VERSION" APM_INSTALL_DIR=/usr/local/bin APM_LIB_DIR=/usr/local/lib/apm sh "$tmp/apm-install.sh"
apm --version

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
install_cli() {
  curl -fsSL "$2" -o "$tmp/$1.tar.gz"
  echo "$3  $tmp/$1.tar.gz" | sha256sum -c --quiet -
  tar -xzf "$tmp/$1.tar.gz" -C "$tmp" "$4"
  install -m 0755 "$tmp/$4" "/usr/local/bin/$1"
  "$1" --version
}

install_cli rtk "https://github.com/rtk-ai/rtk/releases/download/${RTK_VERSION}/rtk-${rtk_target}.tar.gz" "$rtk_expected" rtk
install_cli mise "https://github.com/jdx/mise/releases/download/${MISE_VERSION}/mise-${MISE_VERSION}-${mise_target}.tar.gz" "$mise_expected" mise/bin/mise
mkdir -p ~/.claude
rtk init -g --auto-patch

# ===== セッション開始のたびに実行する部分（cloud-start） =====
# private の APM 依存の取得に要る認証はセッション開始後にしか無いため、ファイルに書き出して SessionStart フックで実行する。

cat >/usr/local/bin/cloud-start <<'SCRIPT'
#!/bin/bash
# 1つの失敗で他のリポジトリの導入を止めないよう、set -e は使わない。
exec >/tmp/cloud-start.log 2>&1

/usr/bin/python3 -c 'import glob, os, sys, yaml; print("hiroya232/aidd/plugins/core\nhiroya232/aidd/plugins/dev")
for f in glob.glob("/home/user/*/apm.yml"):
  try: deps = ((yaml.safe_load(open(f)) or {}).get("dependencies") or {}).get("apm") or []
  except Exception as e: deps = []; print(f, e, file=sys.stderr)
  for d in deps:
    if isinstance(d, str) and d: print(os.path.normpath(os.path.join(os.path.dirname(f), d)) if d.startswith((".", "/")) else d)' | sort -u | xargs -r -d '\n' apm install -g -t claude --

for repo in /home/user/*/; do
  cd "$repo" || continue
  [ -f apm.yml ] || continue
  # .githooks/ が無いリポジトリで設定すると、.git/hooks/ のフックも動かなくなる。
  if [ -d .githooks ]; then
    git config core.hooksPath .githooks
  fi
  mise install
  # .githooks/pre-push は CoDD を .venv/bin/codd から使う。
  [ -f uv.lock ] && mise exec -- uv sync --locked
  if [ -f .mise/conf.d/aidd.toml ]; then
    mkdir -p ~/.config/mise/conf.d
    cp .mise/conf.d/aidd.toml ~/.config/mise/conf.d/
  fi
  mise which playwright-cli >/dev/null 2>&1 && mise exec -- playwright-cli install --skills -g
done

if [ -f ~/.config/mise/conf.d/aidd.toml ]; then
  (cd ~ && mise install)
fi

if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
  # shellcheck disable=SC2016 # $PATH は書き込んだ先で展開する
  echo 'export PATH="$HOME/.local/share/mise/shims:$PATH"' >>"${CLAUDE_ENV_FILE}"
  echo 'export SKIP_APM_INSTALL=1' >>"${CLAUDE_ENV_FILE}"
fi
SCRIPT
chmod +x /usr/local/bin/cloud-start

# matcher を指定せず、startup・resume・clear・compact・fork のすべてで実行する。
f=~/.claude/settings.json
[ -f "$f" ] || echo '{}' >"$f"
jq '.hooks.SessionStart += [{hooks: [{type: "command", command: "cloud-start", timeout: 300}]}] | .attribution.sessionUrl = false' "$f" >"$f.tmp" && mv "$f.tmp" "$f"

# ===== セットアップ時に1回実行する部分（bats-core の導入） =====
# bats-core はリリースに配布物が無く、mise はソースを GitHub API から取るので、セッションに付けていないリポジトリとして 403 になる。
/usr/bin/python3 -c 'import glob, sys, tomllib
for f in glob.glob("/home/user/*/mise.toml"):
  try: v = tomllib.load(open(f, "rb")).get("tools", {}).get("bats")
  except Exception as e: v = None; print(f, e, file=sys.stderr)
  if isinstance(v, str) and v[:1].isdigit(): print(v)' | sort -u | while read -r v; do
  d=~/.local/opt/bats/$v
  if [ ! -x "$d/bin/bats" ]; then
    git -c advice.detachedHead=false clone -q --depth 1 -b "v$v" https://github.com/bats-core/bats-core.git "$tmp/bats-$v"
    "$tmp/bats-$v/install.sh" "$d"
  fi
  mise link "bats@$v" "$d"
done
# mise link は shim を作らないため、作り直さないと bats が PATH から見つからない。
mise reshim
