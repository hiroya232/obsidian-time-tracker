#!/bin/bash
# Anthropic 公式 init-firewall.sh をベースにした egress ファイアウォール
# 参照: https://github.com/anthropics/claude-code/blob/main/.devcontainer/init-firewall.sh
#
# 変更点:
#   - ipset add に -exist フラグを使用（重複 IP エラーのみ無視、その他のエラーは表面化）
#   - allowlist に claude.ai / console.anthropic.com を追加（サブスクリプション OAuth 認証用）
set -euo pipefail
IFS=$'\n\t'

# 1. Docker 内部 DNS ルールを保全してからテーブルをフラッシュ
DOCKER_DNS_RULES=$(iptables-save -t nat | grep "127\.0\.0\.11" || true)
iptables -F && iptables -X
iptables -t nat -F && iptables -t nat -X
iptables -t mangle -F && iptables -t mangle -X
ipset destroy allowed-domains 2>/dev/null || true  # destroy に -exist 相当はないため || true を維持

# 2. Docker 内部 DNS を復元
if [ -n "$DOCKER_DNS_RULES" ]; then
  echo "$DOCKER_DNS_RULES" | xargs -L 1 iptables -t nat
fi

# 3. 基本許可（DNS / SSH / Localhost）
iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
iptables -A INPUT  -p udp --sport 53 -j ACCEPT
iptables -A OUTPUT -p tcp --dport 22 -j ACCEPT
iptables -A INPUT  -p tcp --sport 22 -m state --state ESTABLISHED -j ACCEPT
iptables -A INPUT  -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

# 4. GitHub IP 範囲を動的取得
ipset create allowed-domains hash:net
gh_ranges=$(curl -s https://api.github.com/meta)
echo "$gh_ranges" | jq -r '(.web + .api + .git)[]' | grep -v ':' | sort -u | \
  while read -r cidr; do
    ipset add allowed-domains "$cidr" -exist  # 重複 CIDR を無視。他のエラーは表面化する
  done

# 5. 固定ドメインを DNS 解決して allowlist に追加
# プロジェクトに応じて追加ドメインをここに記載する
# 追加例: "pypi.org" "files.pythonhosted.org" "pkg.go.dev"
ALLOWED_DOMAINS=(
  "api.anthropic.com"
  "claude.ai"               # サブスクリプション OAuth 認証
  "console.anthropic.com"   # サブスクリプション OAuth 認証
  "registry.npmjs.org"
  "sentry.io"
  "statsig.anthropic.com"
  "statsig.com"
  "marketplace.visualstudio.com"
  "vscode.blob.core.windows.net"
  "update.code.visualstudio.com"
)

for domain in "${ALLOWED_DOMAINS[@]}"; do
  # コメント行をスキップ
  [[ "$domain" == \#* ]] && continue
  ips=$(dig +noall +answer A "$domain" | awk '$4 == "A" {print $5}')
  while read -r ip; do
    [ -n "$ip" ] && ipset add allowed-domains "$ip" -exist  # 重複 IP を無視
  done < <(echo "$ips")
done

# 6. デフォルトゲートウェイ（Docker ホストネットワーク）を許可
HOST_NETWORK=$(ip route | awk '/^default/ {print $3}' | head -1)
if [ -n "$HOST_NETWORK" ]; then
  ipset add allowed-domains "$HOST_NETWORK" -exist
fi

# 7. デフォルト DROP + allowlist ACCEPT
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP
iptables -A INPUT  -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m set --match-set allowed-domains dst -j ACCEPT
iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited

# 8. 自己検証
if curl --connect-timeout 5 https://example.com >/dev/null 2>&1; then
  echo "FIREWALL ERROR: example.com should be blocked" >&2
  exit 1
fi
if ! curl --connect-timeout 5 https://api.github.com/zen >/dev/null 2>&1; then
  echo "FIREWALL ERROR: api.github.com should be accessible" >&2
  exit 1
fi

echo "Firewall configuration complete"
