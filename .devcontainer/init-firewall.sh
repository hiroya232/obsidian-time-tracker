#!/bin/bash
# Anthropic 公式 init-firewall.sh をベースにした egress ファイアウォール
# 参照: https://github.com/anthropics/claude-code/blob/main/.devcontainer/init-firewall.sh
set -euo pipefail
IFS=$'\n\t'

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
iptables -A OUTPUT -p tcp --dport 22 -j ACCEPT
iptables -A INPUT  -p tcp --sport 22 -m state --state ESTABLISHED -j ACCEPT
iptables -A INPUT  -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

ipset create allowed-domains hash:net
gh_ranges=$(curl -s https://api.github.com/meta)
echo "$gh_ranges" | jq -r '(.web + .api + .git)[]' | grep -v ':' | sort -u | \
  while read -r cidr; do
    ipset add allowed-domains "$cidr" -exist
  done

# プロジェクトに応じて追加ドメインをここに記載する
ALLOWED_DOMAINS=(
  "api.anthropic.com"
  "claude.ai"
  "downloads.claude.ai"
  "console.anthropic.com"
  "registry.npmjs.org"
  # codd-dev（PyPI, Python） — 実装とドキュメントの乖離検知（Issue #6）に使用。
  # tech-stack.md 5.3/5.4 の完全固定方針どおり codd-dev==3.37.0 に固定済み
  # （Dockerfile 参照）。ここは実行時の再インストール・更新確認用の許可。
  "pypi.org"
  "files.pythonhosted.org"
  "sentry.io"
  "statsig.anthropic.com"
  "statsig.com"
  "marketplace.visualstudio.com"
  "vscode.blob.core.windows.net"
  "update.code.visualstudio.com"
  # OpenAI Codex CLI (ChatGPT ログイン / API 通信)
  "auth.openai.com"
  "chatgpt.com"
  "api.openai.com"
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
