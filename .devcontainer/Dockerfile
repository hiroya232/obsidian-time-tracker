FROM node:24-trixie-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    bubblewrap \
    socat \
    curl \
    sudo \
    jq \
    yq \
    iptables \
    ipset \
    iproute2 \
    dnsutils \
    procps \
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

# postStartCommand で sudo を使うために必要。Workflowから渡す短命トークンは
# init-firewall.sh のGitHub Meta API取得にだけ使い、値をsudoersへ保存しない。
RUN printf '%s\n' \
    'Defaults!/usr/local/bin/init-firewall.sh env_keep += "GITHUB_APM_PAT GITHUB_TOKEN"' \
    'node ALL=(root) NOPASSWD: /usr/local/bin/init-firewall.sh' \
    > /etc/sudoers.d/node-firewall \
    && chmod 0440 /etc/sudoers.d/node-firewall

# devcontainer.json の named volume に任せると root:root になり node ユーザーが書き込めなくなるため、
# Dockerfile 側で node:node として事前に作成しておく
RUN mkdir -p /home/node/.claude /home/node/.codex /commandhistory \
    && chown -R node:node /home/node/.claude /home/node/.codex /commandhistory

USER node

ENV PATH=/home/node/.local/bin:${PATH}

# node ユーザで npm global パッケージを管理し、self-update 時の EACCES を防ぐ
ENV NPM_CONFIG_PREFIX=/home/node/.local

# APM (Agent Package Manager) — マーケットプレイス publisher/consumer 運用に使用
# root 段階ではインストーラが拒否するため node ユーザとして ~/.local に入れる
# apm.lock.yaml の apm_version と揃えて固定し、無指定インストールによる再現性の崩れを防ぐ
RUN curl -fsSL https://aka.ms/apm-unix | VERSION=v0.31.0 sh && apm --version

RUN curl -fsSL https://claude.ai/install.sh | bash

# OpenAI Codex CLI — 公式 curl インストーラで node ユーザとして導入する。
# インストーラは本体を $CODEX_HOME/packages/standalone に置き、$CODEX_INSTALL_DIR/codex に
# シンボリックリンクを張る。background server（codex agents）はこのパスを固定参照するため
# CODEX_HOME は既定（~/.codex）のままにする。~/.codex は named volume だが、fresh volume は
# Docker が image の同パス内容で初期化するので本体はそのまま volume に入る（上の owner 継承と同じ仕組み）。
# 既存 volume には入らないため post-create.sh が補う。
RUN CODEX_INSTALL_DIR=/home/node/.local/bin \
    bash -o pipefail -c 'curl -fsSL https://chatgpt.com/codex/install.sh | sh' \
    && codex --version

# RTK (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用するため image に同梱する
# 無指定だとインストーラがその時点の latest を取得し再現性が崩れるため、バージョンを固定する
RUN curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | RTK_VERSION=v0.49.0 sh && rtk --version

# uv (Python パッケージマネージャ) — codd-dev（PyPI配布）の導入に使用。
# Debian trixie は PEP 668 のため素の pip は使えない。
RUN curl -fsSL https://astral.sh/uv/install.sh | sh && uv --version

# codd-dev — 実装とドキュメントの乖離検知ツール（Issue #6）。バージョンは
# tech-stack.md 5.4 の完全固定方針に従う。
RUN uv tool install codd-dev==3.37.0 && codd version
