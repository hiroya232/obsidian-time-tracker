# cc-devkit

GitHub Codespaces / Dev Container 上で Claude Code をセキュアに実行するためのテンプレートです。

## セットアップ

### 1. このリポジトリを使う

GitHub のテンプレートリポジトリとして設定しているため、**「Use this template」ボタン**から新規リポジトリを作成してください。

```bash
# GitHub CLI で作成する場合
gh repo create <new-repo-name> --template <your-username>/cc-devkit --private
```

作成後、VS Code や GitHub Codespaces でそのリポジトリを開くだけでセキュア環境が起動します。

### 2. シェル環境・個人設定の適用（dotfiles 経由）

シェル設定（zsh、エイリアス等）や `~/.claude/settings.json` はホストの設定をそのまま引き継ぎます。

**GitHub Codespaces の場合:**

GitHub アカウント設定 → **Settings → Codespaces → Dotfiles** で自分の dotfiles リポジトリを指定してください。全 Codespace に自動適用されます。

**ローカル Dev Container の場合:**

VS Code 設定に以下を追加します（`cmd + ,` → 検索: `dotfiles`）:

```json
{
  "dotfiles.repository": "<your-username>/dotfiles",
  "dotfiles.targetPath": "~/dotfiles",
  "dotfiles.installCommand": "install.sh"
}
```

dotfiles リポジトリに `~/.claude/settings.json` を含めておくと、コンテナ起動時に自動配置されます。

### 3. Claude Code へのログイン

コンテナ起動後、ターミナルで Claude Code を起動します:

```bash
claude
```

ブラウザが開くので、Claude Pro/Max アカウントで OAuth ログインします。認証情報は `~/.claude/` の named volume に保存されるため、リビルド後も再ログイン不要です。

> **API キーで利用する場合:**
> Codespaces Secrets に `ANTHROPIC_API_KEY` を設定し、`devcontainer.json` の `containerEnv` のコメントを外してください。

---

## セキュリティ構成

### ネットワーク制御（L2: Codespaces / Dev Container 層）

`postStartCommand` で `init-firewall.sh` が実行され、**allowlist 以外へのアウトバウンド通信を全てブロック**します。

デフォルトで許可されているドメイン:

| ドメイン | 用途 |
|---|---|
| `api.anthropic.com` | Claude API |
| `claude.ai` / `console.anthropic.com` | サブスクリプション OAuth 認証 |
| `registry.npmjs.org` | npm パッケージ |
| GitHub IP 範囲 | GitHub / Codespaces |
| `sentry.io` / `statsig.anthropic.com` 等 | Claude Code 内部利用 |
| `marketplace.visualstudio.com` 等 | VS Code 拡張機能 |

**プロジェクト固有のドメインを追加する場合:**

`init-firewall.sh` の `ALLOWED_DOMAINS` 配列に追加してください:

```bash
ALLOWED_DOMAINS=(
  # ... 既存の設定 ...
  "pypi.org"
  "files.pythonhosted.org"
)
```

### Claude Code 設定（L1: Claude Code 層）

`.claude/settings.json` で以下を設定しています:

| 設定 | 内容 |
|---|---|
| deny: `Bash(curl *)` / `Bash(wget *)` | 任意のネットワークリクエストをブロック |
| deny: `Bash(rm -rf *)` | 再帰削除をブロック |
| deny: `Bash(sudo *)` / `Bash(dd *)` / `Bash(nc *)` | 危険なコマンドをブロック |
| PreToolUse hook | `~/.ssh` / `~/.aws` 等の機密パスへのアクセスをブロック |
| PostToolUse hook | ツール出力内のプロンプトインジェクションパターンを検出・警告 |

> **重要**: `deny` ルールは `Bash` サブプロセス経由の `cat .env` はブロックしません（Claude の組み込みファイルツールにのみ適用）。重要な制御は hooks で行っています。

---

## 注意事項

### 信頼できないリポジトリで Claude Code を起動しない

`.claude/settings.json` の `SessionStart` フックを悪用する攻撃（GHSA-ph6w-f82w-28w6）が実証されています。信頼できないリポジトリを操作する場合は、**Claude Code を起動する前に** `.claude/` と `.mcp.json` を削除してください:

```bash
rm -rf .claude/ .mcp.json
# 必要であれば自分の設定を配置
```

git の追跡から外したい場合:

```bash
echo ".claude/" >> .git/info/exclude
echo ".mcp.json" >> .git/info/exclude
```

### コンテナにマウントしないもの

- `~/.ssh` / `~/.aws` / `~/.config/gcloud` — 機密認証情報はコンテナに入れない
- Codespaces の自動発行 `GITHUB_TOKEN` はデフォルトでマウントされます。必要最小権限に絞る場合は `devcontainer.json` の `permissions` セクションを編集してください

---

## 他の言語で使う場合

`Dockerfile` のベースイメージを変更し、Node.js を追加インストールしてください（Claude Code 自体が Node 製のため必要）:

```dockerfile
# Python の場合
FROM mcr.microsoft.com/devcontainers/python:1-3.12-bookworm

RUN apt-get update && apt-get install -y nodejs npm && rm -rf /var/lib/apt/lists/*
RUN npm install -g @anthropic-ai/claude-code
```

または VS Code Dev Containers の Features を使う方法もあります:

```json
// devcontainer.json に追加
{
  "features": {
    "ghcr.io/devcontainers/features/node:1": {}
  }
}
```

---

## 参考

- [Claude Code セキュリティドキュメント](https://code.claude.com/docs/en/security)
- [Anthropic 公式 devcontainer](https://github.com/anthropics/claude-code/tree/main/.devcontainer)
- [GitHub Codespaces dotfiles](https://docs.github.com/en/codespaces/setting-your-user-preferences/personalizing-github-codespaces-for-your-account)
- [deep-research レポート](../Documents/deep-research/2026-05-01_codespaces-claude-code-security/FINAL-report.md)（調査元）
