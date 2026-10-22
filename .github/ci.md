# 利用側の検査

## 概要

利用側の `mise.toml` に定義した `lint`・`test`・`build` タスクを CI で実行する。  
テンプレートが持つのはこのワークフローだけで、検査の内容は利用側の `mise.toml` が決める。  
ワークフローは `.aidd-template/sync.sh` の同期で全利用側に配布されるため、利用側のワークフローは不要で、`ci.yml` も編集しない。  

| 項目 | 値 |
| --- | --- |
| トリガー | `push`（`main`）、`pull_request`（全ブランチ） |
| `permissions` | `contents: read` |
| `concurrency` | `${{ github.workflow }}-${{ github.ref }}`、`cancel-in-progress: true` |
| ジョブ | `checks`（`ubuntu-24.04`） |
| secrets | 不要。`github.token` のみ |

[.github/workflows/ci.yml](workflows/ci.yml)  

## 実行内容

| ステップ | 内容 |
| --- | --- |
| `actions/checkout` | リポジトリを取得する |
| `jdx/mise-action` | mise と `mise.toml` のツールを導入する。`mise.lock` があれば `--locked` で導入する |
| `Run check tasks` | `lint`・`test`・`build` の順に、定義されているタスクだけを `mise run` で実行する |

タスク名は `lint`・`test`・`build` に固定する。  
未定義のタスクは notice を出してスキップし、ワークフローは失敗しない。  
タスクが失敗するとそこで止まり、ワークフローも失敗する。  

外部アクションはコミット SHA で、mise 本体の版は DevContainer の `Dockerfile` と同じ版で固定する。  

## 利用側の定義

`mise.toml` にツールの版とタスクを書く。  
ツールを足したら `mise.lock` も更新してコミットする。  
`mise.lock` に無いツールがあると、`ci` も DevContainer の `mise install --locked` も失敗する。  
Python は `uv run --locked` で `uv.lock` の更新漏れも検出する。  
uv が mise の Python を使うよう、`[env]` に `UV_PYTHON_PREFERENCE = "only-system"` を置く。  
詳細は [mise によるツール導入](../.aidd-template/README.md#mise-によるツール導入) を参照。  
Python の例は次のとおり。  

```toml
[tools]
python = "3.13"
uv = "latest"

[env]
UV_PYTHON_PREFERENCE = "only-system"

[tasks.lint]
run = "uv run --locked ruff check . && uv run --locked ruff format --check ."

[tasks.test]
run = "uv run --locked pytest"
```

TypeScript の例は次のとおり。  
pnpm の版は `package.json` の `packageManager` と一致させる。  
CI のランナーには `node_modules` が無いため、依存の導入を `install` タスクにして各タスクから呼ぶ。  

```toml
[tools]
node = "22"
pnpm = "10"

[tasks.install]
run = "pnpm install --frozen-lockfile"

[tasks.lint]
depends = ["install"]
run = "pnpm exec biome ci ."

[tasks.test]
depends = ["install"]
run = "pnpm run test"

[tasks.build]
depends = ["install"]
run = "pnpm run build"
```

## 既存の CI からの移行

lint・test・build を独自の CI で実行している利用側は、次の順に移行する。  

1. 独自の CI が実行しているコマンドを、`mise.toml` の `lint`・`test`・`build` タスクに移す。  
2. 独自の CI ワークフローを削除する。  
   削除は、同期を取り込む PR と同じ PR で行う。  
   `ci / checks` のジョブ名が二重にならないようにするためである。  
   secrets・サービスコンテナ・ジョブ固有の環境変数が必要な検査は、`ci.yml` では実行できない。  
   その検査は、独自のワークフローとして残し、そのチェックも必須ステータスチェックに加える。  
   `ci.yml` が既にある利用側は、同期でテンプレートの `ci.yml` と競合する。  
   競合は、テンプレートの `ci.yml` を採用して解消する。  
   `ci.yml` に残したい検査がある場合は、先にそのワークフローを別のファイルへ移し、workflow 名と job 名を `ci / checks` と重ならない名前に変えてから採用する。  
3. ブランチ保護の必須ステータスチェックは、`ci / checks` のまま使える。  
   `ci / checks` を必須から外していた利用側は、加え直す。  
