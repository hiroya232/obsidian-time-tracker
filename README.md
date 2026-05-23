# cc-devkit

GitHub Codespaces / Dev Container 上で Claude Code をセキュアに実行するためのテンプレート。

## 使い方

- Codespaces または Dev Container でこのリポジトリを開く
- 個人設定（zsh / `~/.claude/`）は dotfiles リポジトリ経由で取り込む

## 同梱ツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）:

- [Claude Code](https://claude.ai/) — `curl -fsSL https://claude.ai/install.sh | bash`
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用。ユーザレベルのセットアップ (`~/.claude/RTK.md` 等) は `postStartCommand` で `rtk init -g --auto-patch` を実行して整える（dotfiles 展開後のタイミングで走らせる必要があるため）

## セキュリティ構成

2 層防御:

- **L2: [`.devcontainer/init-firewall.sh`](.devcontainer/init-firewall.sh)**
  egress allowlist 以外をブロック（`postStartCommand` で起動時実行）
- **L1: [`.claude/settings.json`](.claude/settings.json) + [`.claude/hooks/`](.claude/hooks/)**
  危険コマンド deny / 機密パスアクセス検知 / プロンプトインジェクション検知

許可ドメインや deny ルールの追加は各ファイルを直接編集する。

## ⚠️ 信頼できないリポジトリで起動しない

`.claude/settings.json` の `SessionStart` フックを悪用する攻撃（GHSA-ph6w-f82w-28w6）が実証されている。
信頼できないリポジトリでは Claude Code 起動前に削除すること:

```bash
rm -rf .claude/ .mcp.json
```
