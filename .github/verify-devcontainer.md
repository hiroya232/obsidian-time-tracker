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

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml)  

リポジトリ設定で次を構成する。  

- Codex GitHub integration の PR review を有効にする。  
- `main` への direct push を禁止する。  
- PR と必須ステータスチェック `verify-devcontainer / build-and-start`・`ci / checks`（[ci.md](ci.md)）を必須にする。  
- 自動マージを無効にする。  

## 実行内容

| ステップ | 内容 |
| --- | --- |
| `Build and start the DevContainer` | `devcontainers/ci@v0.3` で DevContainer を build して起動する |

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml)  

`runCmd` を省略するとコンテナが起動しないため、何もしない `true` を指定して起動だけを検証する。  
起動時に `postStartCommand` が `init-firewall.sh` を実行し、example.com の遮断と api.github.com への到達を自己検査する。  
`post-start.sh` は `set -e` のため、自己検査に失敗すると起動が失敗して CI も失敗する。  

DevContainer に渡す env は次のとおり。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `SKIP_APM_INSTALL` | `1` | postCreate の `apm install` をスキップ。`github.token` は当該リポジトリに限定され private な APM 依存を取得できず、CI の検証に APM 展開物は不要なため |
| `GITHUB_APM_PAT` | `${{ github.token }}` | `init-firewall.sh` の GitHub Meta API 認証。read-only かつ当該リポジトリ限定 |
| `GIT_TERMINAL_PROMPT` | `0` | 認証失敗時のハング防止 |

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml)  

ステップ直下の `env:` は、ホスト側の docker / bake 全体に効く env を渡す。  
コンテナ内の `runCmd` には渡らず、コンテナ内向けは `with.env` で渡す。  

| 変数 | 値 | 用途 |
| --- | --- | --- |
| `BUILDX_BAKE_ENTITLEMENTS_FS` | `0` | bake のファイル読み取り権限（`--allow fs.read`）の検査を無効にする。上流の不具合に対する削除予定の回避策で、原因・上流参照・削除条件は `verify-devcontainer.yml` のコメントに記す |

[.github/workflows/verify-devcontainer.yml](workflows/verify-devcontainer.yml)  

## テスト方針

テンプレートは、全プロジェクトが共有する開発環境の前提だけをテストする。  
利用側のコードと lint・test・build は、利用側の責務として、テンプレート自身ではテストしない。  
利用側の `mise.toml` に定義したタスクは、`ci` ワークフロー（[ci.md](ci.md)）が実行する。  

| 区分 | 対象 | 手段 |
| --- | --- | --- |
| テストする | DevContainer の build と起動 | 上記のワークフロー |
| テストする | ファイアウォールの自己検査（example.com の遮断と api.github.com への到達） | 起動時に `init-firewall.sh` が実行し、失敗すると起動と CI が失敗する |
| テストしない | テンプレートのスクリプトの単体テスト | 変更頻度が低く、壊れると起動の失敗として現れる |
| テストしない | APM・RTK・mise など外部ツールの動作 | 版と配布物の内容の固定で担保する（[外部コードの固定](../.aidd-template/README.md#外部コードの固定)） |

実行場面ごとの扱いは次のとおり。  

- `verify-devcontainer` は、PR と main への push で DevContainer の起動を検証する。  
- 手元では、コンテナの起動のたびにファイアウォールの自己検査が走る。  
- ホストからの push 時は、テンプレートは何も実行しない。  

ブロックする検査（ビルド、ファイアウォールの自己検査）は、失敗すると理由を出して非0で終了する。  
次の処理は、ライフサイクルを止めないために失敗しても成功終了し、CI では成否を検証しない。  

- `post-create.sh` の全処理。  
  失敗は `post-create-failed.log` に記録され、`post-start.sh` が起動時に再掲する。  
- `post-start.sh` の `rtk init` と `apm outdated`。  
