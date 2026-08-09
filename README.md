# aidd-template

GitHub Codespaces / Dev Container 上で Claude Code・Codex CLI をセキュアに実行するためのテンプレート。

## 使い方

- Codespaces または Dev Container でこのリポジトリを開く
- 個人設定（zsh / `~/.claude/`）は dotfiles リポジトリ経由で取り込む

## 初期セットアップ（「Use this template」でコピーした直後にやること）

テンプレートのプレースホルダーを新プロジェクトの内容に置き換える。

### `.devcontainer/devcontainer.json`

- `name`: `"Your Project Name"` → プロジェクト名
- `service`: `"aidd"` → リポジトリ名、または短い識別子に変更し、`compose.yaml` のサービスキーと必ず一致させる（例: `dotfiles`は`cc`、`agent-kit`はリポジトリ名そのまま）
- `mounts` の `source=aidd-...`: プレフィックスを上記 `service` に合わせて変更（例: `agent-kit-bashhistory-...`）

### `.devcontainer/compose.yaml`

- サービスキー `aidd:` → `devcontainer.json` の `service` と同じ値
- `container_name: your_app_name-aidd` → `service` と同じ値、または `<リポジトリ名>-<service>`。本番/開発の環境区別があるわけではないので `-dev` 等の環境接尾辞は付けない

### `README.md`

- タイトル `# aidd-template` → プロジェクト名
- 「同梱ツール」は、使うツール構成が変わらなければそのまま流用可。「使い方」はプロジェクト内容に応じて書き換える
- `SECURITY.md` は、セキュリティ構成を変える予定がなければそのまま流用可

過去の実例: `dotfiles` リポジトリ（Codex不要のため `.codex` 関連mountを削除、service名・container_nameは `cc`／`dotfiles-cc`）、`agent-kit` リポジトリ（service名・container_name共に `agent-kit`）

## 同梱ツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）:

- [Claude Code](https://claude.ai/) — `curl -fsSL https://claude.ai/install.sh | bash`
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用。ユーザレベルのセットアップ (`~/.claude/RTK.md` 等) は `postStartCommand` で `rtk init -g --auto-patch` を実行して整える（dotfiles 展開後のタイミングで走らせる必要があるため）
- [Codex CLI](https://github.com/openai/codex) (`@openai/codex`) — `npm install -g @openai/codex` でグローバルインストール済み（公式推奨の curl 版はバイナリを `~/.codex` に置くが、`~/.codex` は named volume で覆われるため npm 版を採用）。VS Code 拡張 (`openai.chatgpt`) も同梱
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — `curl -fsSL https://aka.ms/apm-unix | sh && apm --version` でインストール済み。マーケットプレイスの publisher/consumer 運用に使用

## セキュリティ

2 層防御によるファイアウォール構成、Codex CLI 用の seccomp 緩和、信頼できないリポジトリを開く際の注意事項は [SECURITY.md](SECURITY.md) を参照。
