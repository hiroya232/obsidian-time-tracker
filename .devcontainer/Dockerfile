FROM node:22-bookworm-slim

# ca-certificates/curl: HTTPS 通信および gh セットアップ・init-firewall.sh の自己検証に必須
# sudo: postStartCommand から init-firewall.sh を root 権限で実行するために必須
# iptables/ipset: init-firewall.sh の実行に必須
# jq: hooks スクリプトの JSON 解析に必須
# dnsutils (dig): init-firewall.sh のドメイン解決に必須
# iproute2 (ip): init-firewall.sh のデフォルトゲートウェイ検出に必須
# zsh / zsh-autosuggestions / zsh-syntax-highlighting: dotfiles の .zshrc を適用するためのシェル環境
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    sudo \
    iptables \
    ipset \
    jq \
    dnsutils \
    iproute2 \
    zsh \
    zsh-autosuggestions \
    zsh-syntax-highlighting \
    && rm -rf /var/lib/apt/lists/* \
    && chsh -s /usr/bin/zsh node

# GitHub CLI
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | tee /etc/apt/sources.list.d/github-cli.list > /dev/null \
    && apt-get update && apt-get install -y gh \
    && rm -rf /var/lib/apt/lists/*

# Claude Code（グローバルインストール）
RUN npm install -g @anthropic-ai/claude-code

# init-firewall.sh をシステムの PATH に配置
COPY init-firewall.sh /usr/local/bin/init-firewall.sh
RUN chmod +x /usr/local/bin/init-firewall.sh

# node ユーザーがパスワードなしで init-firewall.sh を実行できるよう設定
# postStartCommand で sudo を使うために必要
RUN echo "node ALL=(root) NOPASSWD: /usr/local/bin/init-firewall.sh" \
    > /etc/sudoers.d/node-firewall \
    && chmod 0440 /etc/sudoers.d/node-firewall

# named volume の初回マウント時に node:node が伝播するようディレクトリを先に作成する
# Docker は空の named volume をこのパスにマウントする際、イメージ側の内容と所有権をコピーする
RUN mkdir -p /home/node/.claude /commandhistory \
    && chown -R node:node /home/node/.claude /commandhistory
