# LLM テスト

## 概要

利用側の `mise.toml` に定義した `test:llm` タスク（本物の LLM API を呼ぶテスト）を、PR ごとに非ブロッキングで実行する。  
ワークフローは `.aidd/sync.sh` の同期で全利用側に配布されるため、`llm-test.yml` と `scripts/llm-test-report.sh` は編集しない。  
`test:llm` が無いリポジトリでは、何もせず成功で終わる。  

| 項目 | 値 |
| --- | --- |
| トリガー | `pull_request`（全ブランチ）、`workflow_dispatch` |
| `permissions` | `contents: read`、`pull-requests: write` |
| `concurrency` | `${{ github.workflow }}-${{ github.ref }}`、`cancel-in-progress: true` |
| ジョブ | `test-llm`（`ubuntu-24.04`） |
| secrets | `LLM_TEST_` で始まるもの（1つ以上） |

[.github/workflows/llm-test.yml](workflows/llm-test.yml)  

## 実行する条件

| 場面 | 動作 |
| --- | --- |
| `test:llm` が未定義 | notice を出してスキップ |
| fork からの PR | notice を出してスキップ（シークレットが渡らず、トークンも読み取り専用のため） |
| PR で `sources` の glob に当たるファイルが変わった | 実行 |
| PR で `llm-test.yml`・`llm-test-report.sh` が変わった（aidd の更新の取り込み） | 実行 |
| 上記以外の PR | notice を出してスキップ |
| `workflow_dispatch` | 照合せずに実行 |

`sources` は、リポジトリのルートからの相対 glob で書く（git の `:(glob)` と同じく、`**/` は0個以上のディレクトリに当たる）。  
`!` で始まる glob は除外として扱う。  
`sources` が無いと、PR では `llm-test.yml`・`llm-test-report.sh` が変わったときだけ実行する。  

## 結果の判定

| 結果 | チェック | 知らせ方 |
| --- | --- | --- |
| 成功 | ✅ 成功 | 既存の失敗コメントがあれば、解消済みに書き換える |
| アサーションの失敗だけ（判定のぶれ） | ✅ 成功 | warning と PR の Sticky Comment |
| それ以外の失敗（シークレットが無い、API に届かない、ビルドの失敗など） | ❌ 失敗 | error |
| 結果ファイルが無い・壊れている・`otherFailures` がある | ❌ 失敗 | error |

結果ファイルの失敗は、タスクの終了コードによらず判定に使う。  

Sticky Comment は `<!-- llm-test-report -->` で始まる1件だけを更新する。  
最初から通った PR には書かず、PR の最新コミットと違う実行ではコメントしない。  
コメントの API が失敗しても、ジョブは失敗させない。  

## 利用側の設定

1. テストが読む環境変数の名前に `LLM_TEST_` を付けて、Actions のシークレットに登録する（例: `TYPESAFE_API_KEY` なら `LLM_TEST_TYPESAFE_API_KEY`）。  
   ワークフローは、接頭辞を外した名前で `test:llm` に渡す。  
   キーはいくつでも登録できる。  
   本番のキーとは別に、テスト用のキーを発行して使う。  
2. `mise.toml` に `test:llm` タスクを書く。  
3. タスクは、環境変数 `LLM_TEST_RESULT` のパスに次の JSON を書く。  
   失敗をアサーションの失敗（判定のぶれ）と、それ以外に分ける。  
   `expected`・`actual` は省略でき、文字列以外の値は文字列にして表示する。  

```json
{
  "assertionFailures": [{ "name": "テスト名", "message": "メッセージ", "expected": "期待値", "actual": "実測値" }],
  "otherFailures": [{ "name": "テスト名", "message": "メッセージ" }]
}
```

ブランチ保護の必須ステータスチェックには加えない。  
`sources` を書くと、ローカルの `mise run test:llm` も `sources` が変わるまでスキップされる（`--force` で実行する）。  

node:test の例は次のとおり。  
`failure-reporter.mjs` は、失敗イベントの `error.failureType === "testCodeFailure"` かつ `cause.code === "ERR_ASSERTION"` をアサーションの失敗とし、上の JSON を書くカスタムレポーターとして利用側が用意する。  

```toml
[tasks."test:llm"]
depends = ["build"]
sources = ["packages/core/src/**", "test/live/**"]
run = """
node --test \
  --test-reporter=spec --test-reporter-destination=stdout \
  --test-reporter=./test/live/failure-reporter.mjs --test-reporter-destination="${LLM_TEST_RESULT:-/dev/null}" \
  test/live/*.live.ts
"""
```
