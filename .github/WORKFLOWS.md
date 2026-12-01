# .github のワークフロー

## ワークフロー一覧

| workflow | トリガー | 実行環境 | 役割 | 詳細 |
| --- | --- | --- | --- | --- |
| `verify-devcontainer` | `push`（main）/ `pull_request` | DevContainer | DevContainer の build と起動の検証 | [verify-devcontainer.md](verify-devcontainer.md) |
| `ci` | `push`（main）/ `pull_request` | GitHub ホストランナー | 利用側の `mise.toml` に定義した `lint`・`test`・`build` タスクの実行 | [ci.md](ci.md) |
| `llm-test` | `pull_request` / `workflow_dispatch` | GitHub ホストランナー | 利用側の `mise.toml` に定義した `test:llm` タスクの非ブロッキング実行 | [llm-test.md](llm-test.md) |

各「詳細」リンク先には 必要なセットアップ手順もある。  
