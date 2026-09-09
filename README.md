# obsidian-time-tracker

タスクノート単位で作業時間を計測・記録する Obsidian プラグイン。

## 概要

Obsidian で 1タスク=1ノートのタスク管理をしていると、**そのタスクに実際どれだけ時間をかけたかを記録する手段がない**。このプラグインはノートを対象にストップウォッチで計測し、結果を vault 内に蓄積する。

- 1セッション1行の明細を Markdown テーブル（`time-log.md`）に積み上げる
- 各タスクノートの frontmatter に、明細から算出した累計時間・日付ごとの内訳（`daily_minutes`）を書き戻す
- 累計・今日/今月の集計を Bases のテーブルで表示できる（サンプル: [docs/samples/work-time.base](docs/samples/work-time.base)）。タグ別のグループ化や日別・月別の推移表示は今後の運用・拡張で扱う

集計軸をどう束ねるか（タグ／リンク／プロパティ）は運用側の判断とし、プラグインは「対象ノートに紐づく時間を正確に記録する」ことだけに責任を持つ。

## ドキュメント

| ファイル | 内容 |
| --- | --- |
| [docs/requirements.md](docs/requirements.md) | 要件定義 — 背景・スコープ・機能要求・制約 |
| [docs/spec.md](docs/spec.md) | 仕様 — データモデル・機能仕様・受け入れ基準 |
| [docs/tech-stack.md](docs/tech-stack.md) | 技術選定 — 採用技術と選定理由 |
| [AGENTS.md](AGENTS.md) | 開発ガイド — 実装上の不変条件・vault 運用 |
| [SECURITY.md](SECURITY.md) | セキュリティ — ファイアウォール構成・注意事項 |

## PR テンプレート

共通 PR テンプレートは [`.github/PULL_REQUEST_TEMPLATE.md`](.github/PULL_REQUEST_TEMPLATE.md) に置く。GitHub が PR 作成時に自動適用するのはこの単一ファイルだけである。

各プロジェクトは aidd-template を remote として登録し、更新をマージして取り込む。共通ファイルは編集しない。

```bash
git remote add aidd-template https://github.com/hiroya232/aidd-template.git
git fetch aidd-template
git merge aidd-template/main   # 履歴が繋がらない場合は --allow-unrelated-histories
```

### プロジェクト固有のテンプレート

共通テンプレートを残したまま、用途別のテンプレートを追加できる。`.github/PULL_REQUEST_TEMPLATE.md` は編集しない。

1. `.github/PULL_REQUEST_TEMPLATE/<name>.md` を作成する
2. `AGENTS.md` の `<!-- apm:end -->` より外側に、次の1行を追記する（マーカー内側は `apm compile` が上書きする）

    ```markdown
    PR本文は `.github/PULL_REQUEST_TEMPLATE/<name>.md` に従う。
    ```

3. 人間が Web UI から固有テンプレートを使う場合は、PR 作成 URL に `?quick_pull=1&template=<name>.md` を付ける

ディレクトリ配下のファイルは GitHub Web UI では自動適用されない。固有テンプレートを持つプロジェクトでも、Web UI から PR を作ると共通テンプレートが入る。`AGENTS.md` の指示はエージェント向けであり、Web UI の挙動は変えない。

`template` クエリパラメータの仕様は [Using query parameters to create a pull request](https://docs.github.com/en/pull-requests/reference/using-query-parameters-to-create-a-pull-request) を参照。`expand=1` は公式ドキュメントにない。

## 同梱ツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）:

- [Claude Code](https://claude.ai/) — `curl -fsSL https://claude.ai/install.sh | bash`
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用。ユーザレベルのセットアップ (`~/.claude/RTK.md` 等) は `postStartCommand` で `rtk init -g --auto-patch` を実行して整える（dotfiles 展開後のタイミングで走らせる必要があるため）
- [Codex CLI](https://github.com/openai/codex) (`@openai/codex`) — `npm install -g @openai/codex` でグローバルインストール済み（公式推奨の curl 版はバイナリを `~/.codex` に置くが、`~/.codex` は named volume で覆われるため npm 版を採用）。VS Code 拡張 (`openai.chatgpt`) も同梱
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — `curl -fsSL https://aka.ms/apm-unix | sh && apm --version` でインストール済み。マーケットプレイスの publisher/consumer 運用に使用

## セキュリティ

2 層防御によるファイアウォール構成、Codex CLI 用の seccomp 緩和、信頼できないリポジトリを開く際の注意事項は [SECURITY.md](SECURITY.md) を参照。
