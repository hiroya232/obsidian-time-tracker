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

[.github/workflows/ci.yml](workflows/ci.yml) (3-6, 8-9, 11-13, 15-17, 33)  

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
| `SKIP_APM_INSTALL` | `1` | postCreate の `apm install` をスキップ。`github.token` は当該リポジトリに限定され private な APM 依存を取得できず、checks に APM 展開物は不要なため |
| `GITHUB_APM_PAT` | `${{ github.token }}` | `init-firewall.sh` の GitHub Meta API 認証。read-only かつ当該リポジトリ限定 |
| `GIT_TERMINAL_PROMPT` | `0` | 認証失敗時のハング防止 |
| `AGENT_SMOKE_REQUIRE_SANDBOX` | `1` | Codex sandbox probe の SKIP を禁止 |

[.github/workflows/ci.yml](workflows/ci.yml) (28-35)  

`run-agent-checks.sh` はルート `package-lock.json` がある場合のみ、`npm run lint` / `test` / `build` の前に `npm ci` で依存をインストールする。  
`package.json` はあるが `package-lock.json` が無い場合、依存インストールを行わないまま `npm run lint` / `test` / `build` を実行する。  
`package.json` 自体が無い場合はいずれも行わない（aidd-template 自体がこのケース）。  
`npm ci` が失敗した場合、`set -euo pipefail` によりスクリプト全体が非0で終了し、直前の `==> npm ci` ログ行でインストール段階の失敗と判別できる。  
その後、agent 実行では trusted SHA から取得して SHA-256 を照合したルールで Semgrep 静的解析を実行する。  
Semgrep、ルール、または base revision を利用できない場合は、SAST を `skip` として記録し checks を失敗させない。  
CI は `AGENT_SAST_BASE_SHA` を渡さないため、この静的解析は `skip` となり、変更範囲の解析は agent 実行時に行う。  
ルールは `.devcontainer/semgrep/agent-rules.yml` に置く。  
ルールを変更するときは `sha256sum .devcontainer/semgrep/agent-rules.yml` の値で `run-agent-checks.sh` の `semgrep_rules_sha256` を同じ変更で更新する。  
次に `scripts/run-fast-checks.sh`（存在すれば）、次に `scripts/run-agent-implement-smoke.sh`（存在すれば）を実行する。  
aidd-template 自体には `package.json` も `run-fast-checks.sh` も無いため smoke test だけが走る。  
[.github/scripts/run-agent-checks.sh](scripts/run-agent-checks.sh) (7-34)  

`run-agent-implement-smoke-as-trusted.sh` は `agent-implement.yml` とその実行スクリプトを検証する。  
trusted driver の仕組みは [.github/agent-automation.md](agent-automation.md) のテスト構成節を参照。  
