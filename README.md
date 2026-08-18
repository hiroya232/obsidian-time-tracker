# obsidian-time-tracker

タスクノート単位で作業時間を計測・記録する Obsidian プラグイン。

## 概要

Obsidian で 1タスク=1ノートのタスク管理をしていると、**そのタスクに実際どれだけ時間をかけたかを記録する手段がない**。このプラグインはノートを対象にストップウォッチで計測し、結果を vault 内に蓄積する。

- 1セッション1行の明細を Markdown テーブル（`time-log.md`）に積み上げる
- 各タスクノートの frontmatter に、明細から算出した累計時間・日付ごとの内訳（`daily_minutes`）を書き戻す
- 累計・今日/今月の集計を Bases のテーブルで表示できる（サンプル: [docs/samples/work-time.base](docs/samples/work-time.base)）。タグ別のグループ化や日別・月別の推移表示は今後の運用・拡張で扱う

集計軸をどう束ねるか（タグ／リンク／プロパティ）は運用側の判断とし、プラグインは「対象ノートに紐づく時間を正確に記録する」ことだけに責任を持つ。

> [!note]
> **MVP（第1〜2段階）は実装・検証vaultでの動作確認まで完了。`daily_minutes` 追加（第3段階）以降の受け入れ確認は未実施。** 現在の進捗と次の確認手順は [AGENTS.md](AGENTS.md) を参照。

## ドキュメント

| ファイル | 内容 |
| --- | --- |
| [docs/requirements.md](docs/requirements.md) | 要件定義 — 背景・スコープ・機能要求・制約 |
| [docs/spec.md](docs/spec.md) | 仕様 — データモデル・機能仕様・受け入れ基準 |
| [docs/phases.md](docs/phases.md) | 実装フェーズ — MVP とフェーズ2以降の切り分け |
| [docs/tech-stack.md](docs/tech-stack.md) | 技術選定 — 採用技術と選定理由 |
| [AGENTS.md](AGENTS.md) | 開発ガイド — 環境構築・動作確認・テスト方針 |
| [SECURITY.md](SECURITY.md) | セキュリティ — ファイアウォール構成・注意事項 |

## 開発

Codespaces または Dev Container でこのリポジトリを開く。手順とワークフローは [AGENTS.md](AGENTS.md) を参照。

## 同梱ツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）:

- [Claude Code](https://claude.ai/) — `curl -fsSL https://claude.ai/install.sh | bash`
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用。ユーザレベルのセットアップ (`~/.claude/RTK.md` 等) は `postStartCommand` で `rtk init -g --auto-patch` を実行して整える（dotfiles 展開後のタイミングで走らせる必要があるため）
- [Codex CLI](https://github.com/openai/codex) (`@openai/codex`) — `npm install -g @openai/codex` でグローバルインストール済み（公式推奨の curl 版はバイナリを `~/.codex` に置くが、`~/.codex` は named volume で覆われるため npm 版を採用）。VS Code 拡張 (`openai.chatgpt`) も同梱
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — `curl -fsSL https://aka.ms/apm-unix | sh && apm --version` でインストール済み。マーケットプレイスの publisher/consumer 運用に使用

## セキュリティ

2 層防御によるファイアウォール構成、Codex CLI 用の seccomp 緩和、信頼できないリポジトリを開く際の注意事項は [SECURITY.md](SECURITY.md) を参照。
