# obsidian-time-tracker 開発ガイド

ノート単位で作業時間を計測する Obsidian プラグイン。`~/dev/CLAUDE.md` の共通ルールに加え、本ファイルの内容に従う。

---

## ドキュメント

作業を始める前に必ず目を通す。

| ファイル | 内容 |
| --- | --- |
| [docs/requirements.md](docs/requirements.md) | 要件（何を満たすべきか） |
| [docs/spec.md](docs/spec.md) | 仕様（どう実現するか） |
| [docs/tech-stack.md](docs/tech-stack.md) | 技術選定（どの技術で実装するか） |
| [SECURITY.md](SECURITY.md) | ファイアウォール構成・コンテナのセキュリティ方針 |

仕様に反する実装をしそうになったら、実装を進める前に必ず確認を取る。仕様側を直すべきならドキュメントを先に更新する。

---

## 実装上の不変条件

- **明細ログ（`time-log.md`）が唯一の正本。** frontmatterは派生値として常に再計算できる状態を保つ（[docs/spec.md](docs/spec.md) 1.1・2.2）
- 再計算はノート単位で失敗を分離し、パーサは壊れた行を読み飛ばす（削除・整形しない）（[docs/spec.md](docs/spec.md) 1.1・2.2）
- ファイル監視のデバウンスを外さない。Obsidianの約2秒おきオートセーブが編集途中の行を読ませるため（[docs/spec.md](docs/spec.md) 2.2）
- `onunload()` で確実に後始末する（`registerEvent` / `registerInterval` / `registerDomEvent` を使えば自動解放される）。Hot-Reloadのdisable→enableで多重登録が起きる（[docs/tech-stack.md](docs/tech-stack.md) 6.3）
- モバイル条件（`isDesktopOnly: false` / `minAppVersion`）を壊さない。iPhoneからの開始・停止操作は要件（[docs/tech-stack.md](docs/tech-stack.md) 4.2）
- 選定済みスタックから外れる構成を勝手に導入しない。依存バージョンは [docs/tech-stack.md](docs/tech-stack.md) 5.3 の表どおりに指定し、`npm install -D <pkg>` で最新版を入れない（5.4）。変更が必要なら同ドキュメントを先に更新する
- ローカル専用運用。バージョニング・リリース作業はしない（[docs/tech-stack.md](docs/tech-stack.md) 4）
- 自動テストは Obsidian API に依存しない純粋関数のみが対象（Vitest）。ESLintの `eslint-plugin-obsidianmd` は外さない（[docs/tech-stack.md](docs/tech-stack.md) 3.1・3.2）

---

## コンテナとホストの役割分担

作業は基本的にコンテナ内で完結する（`git push` を含む）。例外は次の2点のみ:

- Obsidian での動作確認 — Obsidian.app は macOS ネイティブアプリで、コンテナ内では起動できない
- `vaults/prd`（`~/obsidian`）に触れる操作 — コンテナにマウントされておらず到達できない

---

## 動作確認

frontmatter を書き換えるプラグインのため、**必ず `vaults/dev` で確認 → バックアップ → main で `npm run build`（＝本番反映） → `vaults/prd` で最終確認、の順で進める**。

| vault | 実体 | 用途 |
| --- | --- | --- |
| `vaults/dev/` | リポジトリ内の実ディレクトリ（Git管理外） | 受け入れ基準の一次確認 |
| `vaults/prd/` | `~/obsidian` への絶対パスシンボリックリンク（Git管理外） | 最終確認・反映 |

本番 vault へは `daily_minutes`・0.25時間刻みを含めて導入済みで稼働中。
⚠️ `vaults/dev/` のダミーノート（`_Tasks/`）・実測ログ（`time-log.md`）は MVP 時点のまま更新していない。

- ⚠️ **main の `dist/` は本番用成果物。** `npm run build` で即座に本番のプラグインが差し替わる。`npm run dev`（watch）は worktree ＋ `vaults/dev` の組み合わせでのみ使う
- ⚠️ **`vaults/prd` はコンテナ内・worktree内では解決できない。** `~/obsidian` はコンテナのマウント範囲外。本番に触れる操作は main のワークツリー・macOSホストで行う
- ⚠️ **`dist/data.json`（プラグイン設定）は dev/prd で共有される**（[docs/tech-stack.md](docs/tech-stack.md) 6.4）。片方の設定変更はもう片方にも効く
- ⚠️ **`time-log.md` は唯一の正本。** リンク切替の対象ではなく、削除・初期化しない

初回セットアップ: `vaults/dev/` を作り、`.obsidian/plugins/time-tracker` を `dist/` への**ディレクトリ**シンボリックリンクにする（[docs/tech-stack.md](docs/tech-stack.md) 6.2）。

### worktree の成果物を検証 vault へ反映する

`vaults/dev/.obsidian/plugins/time-tracker` は `dist/` へのディレクトリシンボリックリンク。worktree 間の切替はリンク先の張替えだけでよい。

⚠️ **`ln -sfn` の前に必ず `test -L time-tracker` を通す。** 実ディレクトリの場合は中に入れ子でリンクを作り、切替が黙って失敗する。ビルド漏れ・リンク切れも検知できるよう、リポジトリルートで次を実行する。

```bash
set -eu
WORKTREE_NAME="<worktree名>"
(cd ".wt/$WORKTREE_NAME" && npm run build)
cd vaults/dev/.obsidian/plugins
test -L time-tracker
ln -sfn "../../../../.wt/$WORKTREE_NAME/dist" time-tracker
test -f time-tracker/main.js                     # リンク切れ・未ビルドを検知
```

main の成果物に戻す場合は、ビルド行を省き `ln -sfn ../../../../dist time-tracker` を実行する（前後の `test -L` → `ln -sfn` → `test -f` の3行は共通）。

`dist/data.json` は `dist/` に同居するため、切替と同時に設定も切り替わる。カスタマイズしている場合は worktree ごとに揃える。Hot-Reloadは未導入のため、切替後は time-tracker を無効化→有効化するか Obsidian を再起動する。

### 本番 vault へ反映するとき

書き込み先は `time-log.md` と、実績を持つノートの frontmatter（`src/main.ts` の `processFrontMatter`）。**`targetFolder` 配下に限らない** — `recalculateAll` はログから消えたノートの実績を0へ巻き戻すため vault 全体を走査する。反映前に、リポジトリルートでバックアップを取る。

```bash
set -eu
cd ~/dev/obsidian-time-tracker
test -L vaults/prd
mkdir -p .backups
STAMP="$(date +%Y-%m-%d_%H%M)"
VAULT_REAL="$(cd vaults/prd && pwd -P)"  # macOSのBSD grepは明示指定のsymlinkも辿らないため実体パスに解決する
FILELIST=".backups/${STAMP}-files.txt"
grep -rlE '^actual_workload:|^daily_minutes:' --include='*.md' "$VAULT_REAL" \
  | sed "s|^$VAULT_REAL/||" > "$FILELIST"
echo "time-log.md" >> "$FILELIST"
tar czf ".backups/${STAMP}.tgz" -C vaults/prd -T "$FILELIST"
tar tzf ".backups/${STAMP}.tgz" | wc -l   # 件数が想定どおりか確認してから進む
rm "$FILELIST"
```

復元: `tar xzf .backups/<stamp>.tgz -C vaults/prd`。`.backups/` は Git 管理外。
