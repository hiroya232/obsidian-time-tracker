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

COPY .devcontainer/init-firewall.sh /usr/local/bin/init-firewall.sh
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

# mise — ランタイムと CLI の導入に使う。
# 公式イメージは署名付きチェックサムで検証済みのバイナリを格納しており、digest を固定して差し替えを防ぐ。
COPY --from=ghcr.io/jdx/mise:2026.10.7@sha256:66d03744d53f7da73eb3065b166151d48314c652985bdc420881376a4458aa67 /usr/local/bin/mise /usr/local/bin/mise

USER node

# mise が入れたツールの shim。
ENV PATH=/home/node/.local/share/mise/shims:/home/node/.local/bin:${PATH}

# 実行時の mise.toml は bind mount された /workspace にあり、編集のたびに信頼状態が外れるため配下をまとめて信頼する。
ENV MISE_TRUSTED_CONFIG_PATHS=/workspace

# node ユーザで npm global パッケージを管理し、self-update 時の EACCES を防ぐ
ENV NPM_CONFIG_PREFIX=/home/node/.local

# APM (Agent Package Manager) — マーケットプレイス publisher/consumer 運用に使用
# root 段階ではインストーラが拒否するため node ユーザとして ~/.local に入れる
# インストーラは aka.ms（main ブランチ）ではなく、リリース tag の commit SHA で固定する。
# VERSION は導入する CLI の版。apm.lock.yaml の apm_version と両方そろえる。
# 更新: apm_version を上げたら、gh api repos/microsoft/apm/commits/vX.Y.Z --jq .sha で commit SHA を取り、
# 下の URL の SHA と VERSION= を書き換える。
RUN curl -fsSL https://raw.githubusercontent.com/microsoft/apm/8fd10ac5eafee7ca77d41cc34ba139d812fdacd5/install.sh | VERSION=v0.31.0 sh && apm --version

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
# バージョンとアーカイブの SHA-256 は .devcontainer/install-rtk.sh に固定している。
# USER node で root 所有のファイルを /tmp から消せないため、node 所有で COPY する。
COPY --chown=node:node .devcontainer/install-rtk.sh /tmp/install-rtk.sh
RUN sh /tmp/install-rtk.sh && rm /tmp/install-rtk.sh && rtk --version

# リポジトリの mise.toml / mise.lock / .mise/ に書かれたランタイムと CLI を、ビルド時に入れる。
# 実行時はファイアウォールが導入先を塞ぐ。
# どれも無ければ何も入れない。
# ワイルドカードは一致が無くても COPY を失敗させない。
# .mise/ は pypi: ツールの依存ロック（サイドカー）で、mise.lock が相対パスで参照する。
# [.]mise は .mise ディレクトリだけに一致する。
# 素の .mise だと無い場合に COPY が失敗する。
WORKDIR /tmp/mise
COPY --chown=node:node mise.toml* mise.lock* ./
COPY --chown=node:node [.]mise ./.mise/
RUN if [ -f mise.toml ]; then mise trust && mise install --locked; fi \
    && rm -rf /home/node/.cache/mise

# uv (Python パッケージマネージャ) — codd-dev（PyPI配布）の導入に使用。
# Debian trixie は PEP 668 のため素の pip は使えない。
RUN curl -fsSL https://astral.sh/uv/install.sh | sh && uv --version

# codd-dev — 実装とドキュメントの乖離検知ツール（Issue #6）。バージョンは
# tech-stack.md 5.4 の完全固定方針に従う。
RUN uv tool install codd-dev==3.37.0 && codd version
