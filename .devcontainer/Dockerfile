FROM node:24-trixie-slim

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

# APM (Agent Package Manager) — マーケットプレイス publisher/consumer 運用に使用
RUN curl -fsSL https://aka.ms/apm-unix | sh && apm --version

USER node

ENV PATH=/home/node/.local/bin:${PATH}

RUN curl -fsSL https://claude.ai/install.sh | bash

# OpenAI Codex CLI — node ユーザの npm global インストールとする。
# 公式推奨の curl 版はバイナリを ~/.codex に置くが、~/.codex は named volume で覆われ
# ビルド時のバイナリが初回起動で隠れてしまうため npm 版を採用する。
# root でインストールすると /usr/local 配下が root 所有になり、Codex の自己更新
# （node 権限での npm install -g）が EACCES で失敗するため、prefix を ~/.local
# （node 所有・named volume 対象外）に向けて node ユーザとしてインストールする。
ENV NPM_CONFIG_PREFIX=/home/node/.local
RUN npm install -g @openai/codex && codex --version

# RTK (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用するため image に同梱する
RUN curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh

# uv (Python パッケージマネージャ) — codd-dev（PyPI配布、Python製）の導入に使用。
# node ユーザとして ~/.local/bin にインストールする（上の ENV PATH で解決済み）。
# Debian trixie は PEP 668（externally-managed-environment）のため素の pip は使えない。
RUN curl -fsSL https://astral.sh/uv/install.sh | sh && uv --version

# codd-dev — 実装とドキュメントの乖離を検知する整合性チェックツール（Issue #6）。
# 1日に複数回リリースされるほど更新頻度が高いため、`npm パッケージ（0.x系）`
# と同じ方針（tech-stack.md 5）でバージョンを完全固定する。3.37.0 は
# 2026-07-12時点の最新版で、既知の重大バグ（frontmatterのdepends_on/
# depended_byがnullだとscanがクラッシュする件、上流issue #33）の修正を含む。
RUN uv tool install codd-dev==3.37.0 && codd version
