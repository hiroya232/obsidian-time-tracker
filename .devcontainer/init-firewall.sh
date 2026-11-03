#!/bin/bash
# Anthropic 公式 init-firewall.sh をベースにした egress ファイアウォール
# 参照: https://github.com/anthropics/claude-code/blob/main/.devcontainer/init-firewall.sh
set -euo pipefail
IFS=$'\n\t'

# 名前解決やルール更新に失敗した場合でも、許可的な既定値を持つ中途半端な
# ファイアウォールを残さない。フィルターポリシーがまだ ACCEPT の初回実行も保護する。
fail_closed() {
  local status=$?
  trap - EXIT
  if (( status != 0 )); then
    set +e
    iptables -P INPUT DROP
    iptables -P FORWARD DROP
    iptables -P OUTPUT DROP
    iptables -F
    iptables -X
  fi
  exit "$status"
}
trap fail_closed EXIT

# GitHub Actions runner は送信元IPを共有するため、未認証APIの利用上限に
# 達し得る。ワークフロー実行時は短命のAppトークンを使い、ローカルの
# Dev Container/Codespacesでは未認証リクエストを維持する。
GITHUB_META_URL="https://api.github.com/meta"
github_meta_curl_args=(
  --fail
  --silent
  --show-error
  --location
  --retry 3
  --retry-delay 1
  --retry-max-time 45
  --connect-timeout 10
  --max-time 30
  --header 'Accept: application/vnd.github+json'
)
if [[ -n "${GITHUB_APM_PAT:-}" ]]; then
  github_meta_curl_args+=(--header "Authorization: Bearer ${GITHUB_APM_PAT}")
elif [[ -n "${GITHUB_TOKEN:-}" ]]; then
  github_meta_curl_args+=(--header "Authorization: Bearer ${GITHUB_TOKEN}")
fi

if ! gh_ranges=$(curl "${github_meta_curl_args[@]}" "$GITHUB_META_URL"); then
  echo "FIREWALL ERROR: failed to fetch GitHub Meta API ($GITHUB_META_URL); refusing to continue (fail-closed)." >&2
  exit 1
fi

# エラーレスポンスにもJSONはあるが、期待する配列を含まない場合がある。不正な
# レスポンスや空のIPv4許可リストは、不完全なファイアウォールを黙って作らず失敗にする。
if ! gh_cidrs=$(jq -r '
  if type != "object" then
    error("response is not a JSON object")
  else
    [ .web, .api, .git ]
    | map(if . == null then [] elif type == "array" then . else error("address list is not an array") end)
    | add
    | .[]
    | select(type == "string")
    | select(contains(":") | not)
  end
' <<<"$gh_ranges" | sort -u); then
  echo "FIREWALL ERROR: GitHub Meta API returned invalid address data; refusing to continue (fail-closed)." >&2
  exit 1
fi
if [[ -z "$gh_cidrs" ]]; then
  echo "FIREWALL ERROR: GitHub Meta API returned no IPv4 ranges; refusing to continue (fail-closed)." >&2
  exit 1
fi

DOCKER_DNS_RULES=$(iptables-save -t nat | grep "127\.0\.0\.11" || true)
iptables -F && iptables -X
iptables -t nat -F && iptables -t nat -X
iptables -t mangle -F && iptables -t mangle -X
ipset destroy allowed-domains 2>/dev/null || true

if [ -n "$DOCKER_DNS_RULES" ]; then
  # iptables-save は ":DOCKER_OUTPUT - [0:0]" 等のチェーン定義行を 127.0.0.11 grep で拾えないので、
  # ルール再適用前にチェーンを明示的に再作成する（Docker Desktop / Docker-in-Docker で必須）
  iptables -t nat -N DOCKER_OUTPUT 2>/dev/null || true
  iptables -t nat -N DOCKER_POSTROUTING 2>/dev/null || true
  echo "$DOCKER_DNS_RULES" | xargs -L 1 iptables -t nat
fi

iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
iptables -A INPUT  -p udp --sport 53 -j ACCEPT
# SSH は専用の許可を設けない。
# GitHub 宛ては allowed-domains の ACCEPT で通る。
# それ以外の宛先への SSH は外部への持ち出し経路になるため塞ぐ。
iptables -A INPUT  -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

ipset create allowed-domains hash:net
while IFS= read -r cidr; do
  ipset add allowed-domains "$cidr" -exist
done <<<"$gh_cidrs"

# プロジェクトに応じて追加ドメインをここに記載する
ALLOWED_DOMAINS=(
  "api.anthropic.com"
  "claude.ai"
  "downloads.claude.ai"
  "console.anthropic.com"
  # パッケージマネージャー（規約のツールチェーン: pnpm・uv）
  "registry.npmjs.org"
  # PyPI — codd-dev の導入用（.devcontainer/Dockerfile の uv tool install 参照）
  "pypi.org"
  "files.pythonhosted.org"
  # mise（ツールの版の一覧と、よく使うランタイムの取得先）
  "mise-versions.jdx.dev"
  "nodejs.org"
  # GitHub のリリースと raw ファイル（mise の多くのツールの取得先。GitHub の IP 範囲の外にある）
  "release-assets.githubusercontent.com"
  "raw.githubusercontent.com"
  "sentry.io"
  "statsig.anthropic.com"
  "statsig.com"
  "marketplace.visualstudio.com"
  "vscode.blob.core.windows.net"
  "update.code.visualstudio.com"
  "objects.githubusercontent.com"
)

for domain in "${ALLOWED_DOMAINS[@]}"; do
  [[ "$domain" == \#* ]] && continue
  ips=$(dig +noall +answer A "$domain" | awk '$4 == "A" {print $5}')
  while read -r ip; do
    [ -n "$ip" ] && ipset add allowed-domains "$ip" -exist
  done < <(echo "$ips")
done

HOST_NETWORK=$(ip route | awk '/^default/ {print $3}' | head -1)
if [ -n "$HOST_NETWORK" ]; then
  ipset add allowed-domains "$HOST_NETWORK" -exist
fi

iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP
# postCreateCommand 中に確立された SSH セッションは conntrack に残り、下の ESTABLISHED 許可で通ってしまう。
# ESTABLISHED の許可より前に、許可リスト外への tcp/22 を確立済みの接続も含めて塞ぐ。
iptables -A OUTPUT -p tcp --dport 22 -m set ! --match-set allowed-domains dst -j REJECT --reject-with icmp-admin-prohibited
iptables -A INPUT  -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m set --match-set allowed-domains dst -j ACCEPT
iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited

if curl --connect-timeout 5 https://example.com >/dev/null 2>&1; then
  echo "FIREWALL ERROR: example.com should be blocked" >&2
  exit 1
fi
if ! curl --connect-timeout 5 https://api.github.com/zen >/dev/null 2>&1; then
  echo "FIREWALL ERROR: api.github.com should be accessible" >&2
  exit 1
fi

echo "Firewall configuration complete"
