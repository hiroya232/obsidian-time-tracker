# DevContainer の検証

## 概要

DevContainer が build でき、起動時のファイアウォール初期化まで通ることを CI で検証する。  
利用側の lint・test・build は実行しない。  
起動条件と job 設定は次のとおり。  

| 項目 | 値 |
| --- | --- |
| トリガー | `push`（`main`）、`pull_request`（全ブランチ） |
| `permissions` | `contents: read` |
| `concurrency` | `${{ github.workflow }}-${{ github.ref }}`、`cancel-in-progress: true` |
| ジョブ | `build-and-start`（`ubuntu-24.04`） |
| secrets | 不要。`github.token` のみ |

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml) (3-6, 8-9, 11-13, 15-17, 47-48)  

リポジトリ設定で次を構成する。  

- Codex GitHub integration の PR review を有効にする。  
- `main` への direct push を禁止する。  
- PR と必須ステータスチェック `verify-devcontainer / build-and-start` を必須にする。  
- 自動マージを無効にする。  

## 実行内容

| ステップ | 内容 |
| --- | --- |
| `Build and start the DevContainer` | `devcontainers/ci@v0.3` で DevContainer を build して起動し、`check-claude-workflow.sh` を実行 |

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml) (21-22, 41-42)  

起動時に `postStartCommand` が `init-firewall.sh` を実行し、example.com の遮断と api.github.com への到達を自己検査する。  
`post-start.sh` は `set -e` のため、自己検査に失敗すると起動が失敗して CI も失敗する。  
`check-claude-workflow.sh` は `.github/workflows/claude.yml` のセキュリティ前提を静的に検査する。  
`claude.yml` が無い場合は SKIP し、前提のいずれかが崩れている場合は非0で終了する。  
[.github/scripts/check-claude-workflow.sh](scripts/check-claude-workflow.sh)  

DevContainer に渡す env は次のとおり。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `SKIP_APM_INSTALL` | `1` | postCreate の `apm install` をスキップ。`github.token` は当該リポジトリに限定され private な APM 依存を取得できず、CI の検証に APM 展開物は不要なため |
| `GITHUB_APM_PAT` | `${{ github.token }}` | `init-firewall.sh` の GitHub Meta API 認証。read-only かつ当該リポジトリ限定 |
| `GIT_TERMINAL_PROMPT` | `0` | 認証失敗時のハング防止 |

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml) (46-49)  

ステップ直下の `env:` は、ホスト側の docker / bake 全体に効く env を渡す。  
コンテナ内の `runCmd` には渡らず、コンテナ内向けは `with.env` で渡す。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `BUILDX_BAKE_ENTITLEMENTS_FS` | `0` | bake のファイル読み取り権限（`--allow fs.read`）の検査を無効にする。上流の不具合に対する削除予定の回避策で、原因・上流参照・削除条件は `verify-devcontainer.yml` のコメントに記す |

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml) (39-40)  
