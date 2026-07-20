FROM node:22-trixie-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    bubblewrap \
    curl \
    sudo \
    jq \
    iptables \
    ipset \
    iproute2 \
    dnsutils \
    zsh \
    zsh-autosuggestions \
    zsh-syntax-highlighting \
    && rm -rf /var/lib/apt/lists/* \
    && chsh -s /usr/bin/zsh node

RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | tee /etc/apt/sources.list.d/github-cli.list > /dev/null \
    && apt-get update && apt-get install -y gh \
    && rm -rf /var/lib/apt/lists/*

COPY init-firewall.sh /usr/local/bin/init-firewall.sh
RUN chmod +x /usr/local/bin/init-firewall.sh

# postStartCommand で sudo を使うために必要
RUN echo "node ALL=(root) NOPASSWD: /usr/local/bin/init-firewall.sh" \
    > /etc/sudoers.d/node-firewall \
    && chmod 0440 /etc/sudoers.d/node-firewall

# devcontainer.json の named volume に任せると root:root になり node ユーザーが書き込めなくなるため、
# Dockerfile 側で node:node として事前に作成しておく
RUN mkdir -p /home/node/.claude /home/node/.codex /commandhistory \
    && chown -R node:node /home/node/.claude /home/node/.codex /commandhistory

# OpenAI Codex CLI — root 段階で npm global インストールする。
# 公式推奨の curl 版はバイナリを ~/.codex に置くが、~/.codex は named volume で覆われ
# ビルド時のバイナリが初回起動で隠れてしまうため。npm 版はバイナリを /usr/local 配下に置き、
# ~/.codex は認証・設定の永続化専用として衝突しない。
RUN npm install -g @openai/codex

# APM (Agent Package Manager) — マーケットプレイス publisher/consumer 運用に使用
RUN curl -fsSL https://aka.ms/apm-unix | sh && apm --version

USER node

ENV PATH=/home/node/.local/bin:${PATH}

RUN curl -fsSL https://claude.ai/install.sh | bash

# RTK (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用するため image に同梱する
RUN curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh
