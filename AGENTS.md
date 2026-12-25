<!-- apm:start -->

<!-- apm:end -->

## 作業を始める前に: 古い clone に注意

このリポジトリは作り直しており、現在の `main` は以前の履歴とつながっていない。  
クラウドセッションなどの clone では、ローカルの `main` が以前の履歴のままのことがある（2026-12-25 に確認）。  
そこから push すると、以前の履歴が GitHub に戻る。

- 作業前に `git fetch origin main` を実行し、作業ブランチは `origin/main` から切る。ローカルの `main` は起点にしない。
- 次のコマンドが成功（終了コード 0）したら、以前の履歴の上にいるので push しない。

```bash
git merge-base --is-ancestor 372ab75b211a03a7ac2226f7d28ff6278800cea7 HEAD
```
