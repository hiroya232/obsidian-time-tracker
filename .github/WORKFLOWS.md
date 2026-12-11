# .github のワークフロー

## ワークフロー一覧

| workflow | トリガー | 実行環境 | 役割 | 詳細 |
| --- | --- | --- | --- | --- |
| `verify-devcontainer` | `push`（main）/ `pull_request` | DevContainer | DevContainer の build と起動の検証 | [verify-devcontainer.md](verify-devcontainer.md) |
| `ci` | `push`（main）/ `pull_request` | GitHub ホストランナー | 利用側の `mise.toml` に定義した `lint`・`test`・`build` タスクの実行 | [ci.md](ci.md) |
| `llm-test` | `pull_request` / `workflow_dispatch` | GitHub ホストランナー | 利用側の `mise.toml` に定義した `test:llm` タスクの非ブロッキング実行 | [llm-test.md](llm-test.md) |
| `skill-evals` | `push`（main、スキルの変更） | GitHub ホストランナー | 変更したスキルの eval の実行（aidd だけで動き、利用側には配らない） | [README.md](../README.md#eval) |

各「詳細」リンク先には 必要なセットアップ手順もある。  

## スクリプト一覧

| スクリプト | 呼び出し元 | 役割 | 詳細 |
| --- | --- | --- | --- |
| `scripts/llm-test-report.sh` | `llm-test` | `test:llm` の結果の判定と、PR の Sticky Comment での報告 | [llm-test.md](llm-test.md) |
| `scripts/preview-urls.sh` | 利用側のワークフロー | PR 本文の「## プレビュー」節への、プレビュー環境の URL の書き込み・削除 | [preview-urls.md](preview-urls.md) |
