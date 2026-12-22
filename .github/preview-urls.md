# プレビュー URL の書き込み・削除

## 概要

`scripts/preview-urls.sh` は、利用側のワークフローが作ったプレビュー環境の URL を、PR 本文の「## プレビュー」節に書く・消す。  
環境を作る・消す処理はプロジェクトごとに違うため、利用側のワークフローに書き、本文の書き換えだけをこのスクリプトに任せる。  
スクリプトは `.aidd/sync.sh` の同期で全利用側に配布されるため、編集しない。  

| 項目 | 値 |
| --- | --- |
| 環境変数 | `GH_TOKEN`（step の `env` で渡す）、`GITHUB_REPOSITORY`（Actions の既定） |
| `permissions` | `pull-requests: write` |
| 実行環境 | `gh`・`python3` があるランナー（GitHub ホストランナーには入っている）で、`actions/checkout` の後 |

[.github/scripts/preview-urls.sh](scripts/preview-urls.sh)  

## 使い方

```sh
# 標準入力の Markdown を書く
printf -- '- %s\n' "$url" | .github/scripts/preview-urls.sh <PR 番号>
# 消す
.github/scripts/preview-urls.sh <PR 番号> --clear
```

```yaml
- name: Write preview URLs
  env:
    GH_TOKEN: ${{ github.token }}
  run: printf -- '- %s\n' "$PREVIEW_URL" | .github/scripts/preview-urls.sh ${{ github.event.pull_request.number }}
```

## 書き換えの規則

書き換えるのは `<!-- preview-urls:start` から `<!-- preview-urls:end -->` までの範囲だけで、手で書いた内容は範囲の外に置けば残る。  
manage-pr スキルも、PR 本文を書き直すとき、この範囲を変えない。  

| 場面 | 書くとき | `--clear` のとき |
| --- | --- | --- |
| 範囲がある | 範囲を置き換える | 範囲を消す。節に他の内容が無ければ節ごと消す |
| 範囲が無く「## プレビュー」がある | 見出しの直下に範囲を入れる | 何もしない |
| 節も無い | 2つ目の `## ` 見出しの前（概要の次）に節を足す。見出しが1つ以下なら末尾に足す | 何もしない |

コードブロックの中や行の途中にある見出し・マーカーは数えない。  
本文が変わらなければ PR を更新しない。  
標準入力が空なら、何も書かずに失敗する。  
