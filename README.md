# obsidian-time-tracker

タスクノート単位で作業時間を計測・記録する Obsidian プラグイン。

## 概要

Obsidian で 1タスク=1ノートのタスク管理をしていると、**そのタスクに実際どれだけ時間をかけたかを記録する手段がない**。  
このプラグインはノートを対象にストップウォッチで計測し、結果を vault 内に蓄積する。  

- 1セッション1行の明細を Markdown テーブル（`time-log.md`）に積み上げる。  
- 各タスクノートの frontmatter に、明細から算出した累計時間・日付ごとの内訳（`daily_minutes`）を書き戻す。  
- 累計・今日/今月/先月の集計を Bases のテーブルで表示できる（サンプル: [docs/samples/work-time.base](docs/samples/work-time.base)）。  
  タグ別のグループ化や日別・月別の推移表示は運用・拡張で扱う。  

集計軸をどう束ねるか（タグ／リンク／プロパティ）は運用側の判断とし、プラグインは「対象ノートに紐づく時間を正確に記録する」ことだけに責任を持つ。  

## ドキュメント

| ファイル | 内容 |
| --- | --- |
| [docs/requirements.md](docs/requirements.md) | 要件定義 — 背景・スコープ・機能要求・制約 |
| [docs/spec.md](docs/spec.md) | 仕様 — データモデル・機能仕様・受け入れ基準 |
| [docs/architecture.md](docs/architecture.md) | アーキテクチャ — 層構成・依存ルール・実装上の不変条件 |
| [docs/tech-stack.md](docs/tech-stack.md) | 技術選定 — 採用技術と選定理由 |
| [plugins/time-tracker/](plugins/time-tracker/) | スキル — エージェントが Obsidian の外から計測を操作する APM パッケージ |
| [AGENTS.md](AGENTS.md) | 開発方針 — 記述規約・段階的実装・YAGNI |

## AI駆動開発環境

開発環境・同梱機能は [.aidd-template/README.md](.aidd-template/README.md) を参照。  
セキュリティ構成と信頼できないリポジトリを開く際の注意事項は [.aidd-template/README.md の「セキュリティ」](.aidd-template/README.md#セキュリティ) を参照。  
