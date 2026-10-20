# .github のワークフロー

## ワークフロー一覧

| workflow | トリガー | 実行環境 | 役割 | 詳細 |
| --- | --- | --- | --- | --- |
| `verify-devcontainer` | `push`（main）/ `pull_request` | DevContainer | DevContainer の build と起動の検証 | [verify-devcontainer.md](verify-devcontainer.md) |
| `claude` | `@claude` メンション | runner 直（apm CLI のみ） | 人間が対話的に指示する軽量経路 | [claude-mention.md](claude-mention.md) |

各「詳細」リンク先には 必要なセットアップ手順もある。  

一覧表だけでは見えない workflow 間の接続は次のとおり。  

- `claude` が作った PR は `verify-devcontainer` の `pull_request` を発火させる。  
  [.github/claude-mention.md](claude-mention.md) (63)  

## `.github/scripts/`

| script | 呼び出し元 | 役割 |
| --- | --- | --- |
| `check-claude-workflow.sh` | `verify-devcontainer.yml` | `claude.yml` のセキュリティ前提の静的検査 |
