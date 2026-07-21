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
- 「同梱ツール」「セキュリティ構成」以降は、使うツール構成が変わらなければそのまま流用可。「使い方」はプロジェクト内容に応じて書き換える

過去の実例: `dotfiles` リポジトリ（Codex不要のため `.codex` 関連mountを削除、service名・container_nameは `cc`／`dotfiles-cc`）、`agent-kit` リポジトリ（service名・container_name共に `agent-kit`）

## 同梱ツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）:

- [Claude Code](https://claude.ai/) — `curl -fsSL https://claude.ai/install.sh | bash`
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用。ユーザレベルのセットアップ (`~/.claude/RTK.md` 等) は `postStartCommand` で `rtk init -g --auto-patch` を実行して整える（dotfiles 展開後のタイミングで走らせる必要があるため）
- [Codex CLI](https://github.com/openai/codex) (`@openai/codex`) — `npm install -g @openai/codex` でグローバルインストール済み（公式推奨の curl 版はバイナリを `~/.codex` に置くが、`~/.codex` は named volume で覆われるため npm 版を採用）。VS Code 拡張 (`openai.chatgpt`) も同梱
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — `curl -fsSL https://aka.ms/apm-unix | sh && apm --version` でインストール済み。マーケットプレイスの publisher/consumer 運用に使用

## セキュリティ構成

2 層防御:

- **L2: [`.devcontainer/init-firewall.sh`](.devcontainer/init-firewall.sh)**
  egress allowlist 以外をブロック（`postStartCommand` で起動時実行）
- **L1: ユーザレベルの `~/.claude/`（dotfiles 経由で配布）**
  危険コマンド deny / 機密パスアクセス検知 / プロンプトインジェクション検知。
  このテンプレートには同梱せず、dotfiles の `claude/settings.json` + `claude/hooks/` が
  コンテナ起動後に `~/.claude/` へ展開されて有効化される。

許可ドメインの追加は [`init-firewall.sh`](.devcontainer/init-firewall.sh) を直接編集する。deny ルールの追加は dotfiles の `claude/settings.json` を編集する（このリポジトリの管理外）。デフォルトで許可しているドメイン:

- **Anthropic**: `api.anthropic.com`, `claude.ai`, `downloads.claude.ai`, `console.anthropic.com`
- **OpenAI / Codex**: `auth.openai.com`, `chatgpt.com`, `api.openai.com`
- **その他**: GitHub, npm, VS Code Marketplace, Statsig, Sentry

### Codex CLI 用の seccomp 緩和

`/codex:review`（Codex CLI）は内部サンドボックスに `bwrap`（bubblewrap）を使い、非特権ユーザー名前空間
（`CLONE_NEWUSER`）の作成を要求する。Docker のデフォルト seccomp プロファイルはこれを拒否するため、
`compose.yaml` の該当サービスに `security_opt: [seccomp:unconfined]` を設定して無効化している。

- **境界は崩さない**: `SYS_ADMIN` や `privileged: true` は付与しない。コンテナの capability 制限（`cap_add: NET_ADMIN/NET_RAW` のみ）と
  `init-firewall.sh` による egress ホワイトリストが、Claude Code を `--dangerously-skip-permissions` で
  安全に運用するための境界として維持される。OpenAI 公式の secure devcontainer 実装
  （[openai/codex PR #17547](https://github.com/openai/codex/pull/17547)）も同じ方針（`SYS_ADMIN`/カスタム
  seccomp プロファイルではなく `seccomp:unconfined`）を採用している
- 反映には DevContainer の Rebuild が必要（`security_opt` はランタイム反映不可）

## ⚠️ 信頼できないリポジトリで起動しない

`.claude/settings.json` の `SessionStart` フック等を悪用する攻撃（GHSA-ph6w-f82w-28w6）が実証されている。
このテンプレート自体は `.claude/` を同梱しないが、開発対象としてクローンするリポジトリが独自に
`.claude/` や `.mcp.json` を持ち込む場合は、Claude Code 起動前に削除すること:

```bash
rm -rf .claude/ .mcp.json
```
