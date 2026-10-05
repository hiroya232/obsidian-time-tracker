# CI チェック

## 概要

起動条件と job 設定は次のとおり。  

| 項目 | 値 |
| --- | --- |
| トリガー | `push`（`main`）、`pull_request`（全ブランチ） |
| `permissions` | `contents: read` |
| `concurrency` | `${{ github.workflow }}-${{ github.ref }}`、`cancel-in-progress: true` |
| ジョブ | `checks`（`ubuntu-24.04`） |
| secrets | 不要。`github.token` のみ |

[.github/workflows/ci.yml](workflows/ci.yml) (3-6, 8-9, 11-13, 15-17, 31)  

リポジトリ設定で次を構成する。  

- Codex GitHub integration の PR review を有効にする。  
- `main` への direct push を禁止する。  
- PR と必須ステータスチェック `ci / checks` を必須にする。  
- 自動マージを無効にする。  

## 実行内容

| ステップ | 内容 |
| --- | --- |
| `Run checks in the existing DevContainer` | `devcontainers/ci@v0.3` で `run-agent-checks.sh` を実行 |

[.github/workflows/ci.yml](workflows/ci.yml) (21-24)  

ローカル開発環境と同じイメージで検査するため DevContainer を使う。  

DevContainer に渡す env は次のとおり。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `SKIP_APM_INSTALL` | `1` | postCreate の `apm install` をスキップ。`github.token` は当該リポジトリに限定され private な APM 依存を取得できず、checks に APM 展開物は不要なため |
| `GITHUB_APM_PAT` | `${{ github.token }}` | `init-firewall.sh` の GitHub Meta API 認証。read-only かつ当該リポジトリ限定 |
| `GIT_TERMINAL_PROMPT` | `0` | 認証失敗時のハング防止 |

[.github/workflows/ci.yml](workflows/ci.yml) (28-31)  

`run-agent-checks.sh` はルート `package-lock.json` がある場合のみ、`npm run lint` / `test` / `build` の前に `npm ci` で依存をインストールする。  
`package.json` はあるが `package-lock.json` が無い場合、依存インストールを行わないまま `npm run lint` / `test` / `build` を実行する。  
`package.json` 自体が無い場合はいずれも行わない（aidd-template 自体がこのケース）。  
`npm ci` が失敗した場合、`set -euo pipefail` によりスクリプト全体が非0で終了し、直前の `==> npm ci` ログ行でインストール段階の失敗と判別できる。  
その後、`scripts/run-fast-checks.sh` を存在すれば実行する。  
最後に `check-claude-workflow.sh` で `.github/workflows/claude.yml` のセキュリティ前提を静的に検査する。  
`claude.yml` が無い場合は SKIP し、前提のいずれかが崩れている場合は非0で終了する。  
aidd-template 自体には `package.json` も `run-fast-checks.sh` も無いため、lint・test・build・fast checks は SKIP となり、claude workflow checks のみ実行される。  
[.github/scripts/run-agent-checks.sh](scripts/run-agent-checks.sh) (6-43)  
[.github/scripts/check-claude-workflow.sh](scripts/check-claude-workflow.sh)  
