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

[.github/workflows/ci.yml](workflows/ci.yml) (3-6, 8-9, 11-13, 15-17, 48)  

リポジトリ設定で次を構成する。  

- Codex GitHub integration の PR review を有効にする。  
- `main` への direct push を禁止する。  
- PR と必須ステータスチェック `ci / checks` を必須にする。  
- 自動マージを無効にする。  

## 実行内容

| ステップ | 内容 |
| --- | --- |
| `Run checks in the existing DevContainer` | `devcontainers/ci@v0.3` で `run-agent-checks.sh` を実行 |

[.github/workflows/ci.yml](workflows/ci.yml) (21-22, 41-42)  

ローカル開発環境と同じイメージで検査するため DevContainer を使う。  

DevContainer に渡す env は次のとおり。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `SKIP_APM_INSTALL` | `1` | postCreate の `apm install` をスキップ。`github.token` は当該リポジトリに限定され private な APM 依存を取得できず、checks に APM 展開物は不要なため |
| `GITHUB_APM_PAT` | `${{ github.token }}` | `init-firewall.sh` の GitHub Meta API 認証。read-only かつ当該リポジトリ限定 |
| `GIT_TERMINAL_PROMPT` | `0` | 認証失敗時のハング防止 |

[.github/workflows/ci.yml](workflows/ci.yml) (46-49)  

ステップ直下の `env:` は、ホスト側の docker / bake 全体に効く env を渡す。  
コンテナ内の `runCmd` には渡らず、コンテナ内向けは `with.env` で渡す。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `BUILDX_BAKE_ENTITLEMENTS_FS` | `0` | bake のファイル読み取り権限（`--allow fs.read`）の検査を無効にする。上流の不具合に対する削除予定の回避策で、原因・上流参照・削除条件は `ci.yml` のコメントに記す |

[.github/workflows/ci.yml](workflows/ci.yml) (39-40)  

`run-agent-checks.sh` はルートの `package.json` とロックファイルの組み合わせで、使う package manager を決める。  

| `package.json` | `package-lock.json` | `pnpm-lock.yaml` | 動作 |
| --- | --- | --- | --- |
| あり | あり | なし | `npm ci` の後、`npm run lint` / `test` / `build` |
| あり | なし | あり | `pnpm install --frozen-lockfile` の後、`pnpm run lint` / `test` / `build` |
| あり | あり | あり | どちらを使うか決められないため、理由を出力して非0で終了 |
| あり | なし | なし | 依存をインストールせず `npm run lint` / `test` / `build` |
| なし | － | － | いずれも行わない（aidd-template 自体がこのケース） |

`lint` / `test` / `build` は、ルートの `package.json` に該当する script がなければ SKIP する。  

pnpm はスクリプトが導入しない。  
利用側が `mise.toml` で導入したものを使い、`pnpm` が見つからない場合は原因を出力して非0で終了する。  
`package.json` の `packageManager` は Corepack 経由で版を選ぶだけであり、pnpm 実行ファイルを作らない。  
インストールが失敗した場合、`set -euo pipefail` によりスクリプト全体が非0で終了し、直前の `==> npm ci` または `==> pnpm install --frozen-lockfile` のログ行でインストール段階の失敗と判別できる。  
その後、`scripts/run-fast-checks.sh` を存在すれば実行する。  
最後に `check-claude-workflow.sh` で `.github/workflows/claude.yml` のセキュリティ前提を静的に検査する。  
`claude.yml` が無い場合は SKIP し、前提のいずれかが崩れている場合は非0で終了する。  
aidd-template 自体には `package.json` も `run-fast-checks.sh` も無いため、lint・test・build・fast checks は SKIP となり、claude workflow checks のみ実行される。  
[.github/scripts/run-agent-checks.sh](scripts/run-agent-checks.sh) (6-60)  
[.github/scripts/test-run-agent-checks.sh](scripts/test-run-agent-checks.sh)（package manager 判定のテスト。`bash .github/scripts/test-run-agent-checks.sh` で実行する）  
[.github/scripts/check-claude-workflow.sh](scripts/check-claude-workflow.sh)  
