# .github のワークフロー

## ワークフロー一覧

| workflow | トリガー | 実行環境 | 役割 | 詳細 |
| --- | --- | --- | --- | --- |
| `ci` | `push`（main）/ `pull_request` | DevContainer | lint・test・build と smoke test | [ci-checks.md](ci-checks.md) |
| `claude` | `@claude` メンション | runner 直（apm CLI のみ） | 人間が対話的に指示する軽量経路 | [claude-mention.md](claude-mention.md) |
| `agent-implement` | `agent` ラベル付与 | DevContainer | 自律実装して PR を作成・更新 | [agent-automation.md](agent-automation.md) |

各「詳細」リンク先には secrets・variables を含むセットアップ手順もある。  

一覧表だけでは見えない workflow 間の接続は次のとおり。  

- `claude` が作った PR は `ci` の `pull_request` を発火させる。  
  [.github/claude-mention.md](claude-mention.md) (63)  
- `ci` は `agent-implement` とその実行スクリプトのテストハーネスでもある。  
  [.github/agent-automation.md](agent-automation.md) (196)  

`claude` は対話的な軽量経路（30 分）、`agent-implement` は自律実装（240 分）という使い分け。  
[.github/workflows/claude.yml](workflows/claude.yml) (24-26)  

## `.github/scripts/`

| script | 呼び出し元 | 役割 |
| --- | --- | --- |
| `run-agent-checks.sh` | `ci.yml`、`agent-implement.sh` の checks フェーズ | lint・test・build と smoke test の入口 |
| `print-oidc-claims.sh` | `agent-implement.yml` | OIDC JWT の非機密 claim だけを出力し IAM trust policy との照合に使う |
| `codex-auth.sh` | `agent-implement.yml`（runner 側、サブコマンド `restore`/`install`/`read-updated`/`persist`） | Codex 認証情報の復元・DevContainer への投入・更新検証・Secrets Manager への書き戻し |
| `prepare-issue-branch.sh` | `agent-implement.yml`（runner 側） | `agent/issue-<N>` ブランチの作成・rebase と Issue 本文の取得 |
| `start-devcontainer.sh` | `agent-implement.yml`（runner 側） | `devcontainer up` の起動と `AGENT_CONTAINER_ID` の記録 |
| `agent-implement.sh` | `agent-implement.yml`（DevContainer 内） | 計画・実装・レビュー・gate 評価。成果物は `.agent-run/` |
| `publish-agent-results.sh` | `agent-implement.yml`（runner 側） | commit・push・PR 作成/更新・コメント |

`ci.yml` が直接呼ぶ `run-agent-implement-smoke-as-trusted.sh` はリポジトリルートの `scripts/` にあり、`.github/scripts/` ではない。  

## `.github/agent-prompts/`

`claude-*` / `codex-*` の 10 件が `agent-implement.sh` の各サブフェーズに対応する。  
命名は `<担当>-<サブフェーズ>.md`。  
サブフェーズ一覧は [.github/agent-automation.md](agent-automation.md) の AI 実装フェーズの詳細節を参照（同表にプロンプトファイル名の列は無いため、対応は命名から辿る）。  

プロンプトの読み込み方式（trusted SHA、`<untrusted-*>` タグ）は [.github/agent-automation.md](agent-automation.md) のセキュリティ設計節を参照。  

`PULL_REQUEST_TEMPLATE.md` は `claude-pr-body.md` の `{{TEMPLATE}}` に埋め込まれ、人間の PR と同じ契約を共有する。  
[.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (932-934)  
