# CI チェック

## 概要

起動条件と job 設定は次のとおり。  

| 項目 | 値 |
| --- | --- |
| トリガー | `push`（`main`）、`pull_request`（全ブランチ） |
| `permissions` | `contents: read` |
| `concurrency` | `${{ github.workflow }}-${{ github.ref }}`、`cancel-in-progress: true` |
| ジョブ | `checks`（`ubuntu-latest`） |
| secrets | 不要。`github.token` のみ |

[.github/workflows/ci.yml](workflows/ci.yml) (3-6, 8-9, 11-13, 15-17, 32)  

必須ステータスチェック `ci / checks` としてブランチ保護に設定する。  
設定手順は [.github/agent-automation.md](agent-automation.md) の GitHub 設定節を参照。  

## 実行内容

| ステップ | 内容 |
| --- | --- |
| `Allow unprivileged user namespaces` | `kernel.apparmor_restrict_unprivileged_userns=0`。Codex sandbox が使う bwrap に必要 |
| `Run checks in the existing DevContainer` | `devcontainers/ci@v0.3` で `run-agent-checks.sh && run-agent-implement-smoke-as-trusted.sh` を直列実行 |

[.github/workflows/ci.yml](workflows/ci.yml) (20-27)  

`agent-implement.yml` と同じイメージで検査するため DevContainer を使う。  

DevContainer に渡す env は次のとおり。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `APM_GIT_PROTOCOL` | `https` | APM の private 依存解決 |
| `GITHUB_APM_PAT` | `${{ github.token }}` | 同上。read-only かつ当該リポジトリ限定 |
| `GIT_TERMINAL_PROMPT` | `0` | 認証失敗時のハング防止 |
| `AGENT_SMOKE_REQUIRE_SANDBOX` | `1` | Codex sandbox probe の SKIP を禁止 |

[.github/workflows/ci.yml](workflows/ci.yml) (28-34)  

`run-agent-checks.sh` はルート `package.json` に該当スクリプトがある場合のみ `npm run lint` / `test` / `build` を実行する。  
次に `scripts/run-fast-checks.sh`（存在すれば）、次に `scripts/run-agent-implement-smoke.sh`（存在すれば）を実行する。  
aidd-template 自体には `package.json` も `run-fast-checks.sh` も無いため smoke test だけが走る。  
[.github/scripts/run-agent-checks.sh](scripts/run-agent-checks.sh) (6-41)  

`run-agent-implement-smoke-as-trusted.sh` は `agent-implement.yml` とその実行スクリプトを検証する。  
trusted driver の仕組みは [.github/agent-automation.md](agent-automation.md) のテスト構成節を参照。  
