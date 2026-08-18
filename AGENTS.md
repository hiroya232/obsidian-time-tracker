# obsidian-time-tracker 開発ガイド

ノート単位で作業時間を計測する Obsidian プラグイン。`~/dev/CLAUDE.md` の共通ルールに加え、本ファイルの内容に従う。

---

## ドキュメント

作業を始める前に必ず目を通す。

| ファイル | 内容 |
| --- | --- |
| [docs/requirements.md](docs/requirements.md) | 要件（何を満たすべきか） |
| [docs/spec.md](docs/spec.md) | 仕様（どう実現するか） |
| [docs/phases.md](docs/phases.md) | 実装フェーズ（どの順番で作るか） |
| [docs/tech-stack.md](docs/tech-stack.md) | 技術選定（どの技術で実装するか） |
| [SECURITY.md](SECURITY.md) | ファイアウォール構成・コンテナのセキュリティ方針 |

仕様に反する実装をしそうになったら、実装を進める前に必ず確認を取る。仕様側を直すべきならドキュメントを先に更新する。

---

## 現在のフェーズ

**MVP実装・再計算処理の修正・日別集計（`daily_minutes`）の追加まで完了。検証 vault での受け入れ確認は第1〜2段階まで実施済みで、第3段階以降は未実施。**

- 技術スタックは [docs/tech-stack.md](docs/tech-stack.md) で確定済み（TypeScript / esbuild / Vitest / ESLint + eslint-plugin-obsidianmd / Prettier / npm）どおりに `package.json` を作成済み
- `src/` にログのパース/シリアライズ・経過時間計算・集計（ノート別・ノート×日付別、純粋関数、Vitestでテスト済み）と、Obsidian API依存部分（コマンド6種・ステータスバー・リボン・ログ監視デバウンス・設定タブ）を実装済み。Bases 向けサンプルを [docs/samples/work-time.base](docs/samples/work-time.base) に用意済み
- 検証 vault（`verify-vault/`）は構築済みで、`.obsidian/plugins/time-tracker` → `dist/` のシンボリックリンクも配置済み。2026-08-14〜15 の実測ログ（`verify-vault/time-log.md`）と受け入れ確認用のダミーノート（`verify-vault/_Tasks/`）が残っており、第1〜2段階の受け入れ基準はここで確認済み
- ⚠️ **第3段階（`daily_minutes` の追加・`actual_workload` の0.25時間刻み化）は検証 vault で未確認。** ダミーノートに `daily_minutes` が無く `actual_workload` も0.25の倍数になっていない、`verify-vault/.obsidian/plugins/time-tracker/data.json` に `daily_minutes` 関連の設定キーが無い、というのが根拠（いずれも第3段階の実装より前の状態のまま）
- 2026-08-17 時点で `npm run build` / `npm test` は通過済み、`npm run lint` は Obsidian 1.13 以降の設定検索 API に関する既存警告1件のみ。次のステップは第3段階の受け入れ基準（[docs/spec.md](docs/spec.md) 4章、35〜40）の手動確認
- 選定済みのスタックから外れる構成を勝手に導入しない。変更が必要なら [docs/tech-stack.md](docs/tech-stack.md) を先に更新する
- ⚠️ **バージョンは [docs/tech-stack.md](docs/tech-stack.md) 5.3 の表どおりに指定する。`npm install -D <pkg>` で最新版を入れない。** TypeScript と ESLint は peerDependencies の都合で最新メジャーを採用できない（同 5.4）

---

## 開発環境

Dev Container 内で作業する。

```bash
devcontainer up --workspace-folder .
# VS Code の場合: コマンドパレット → "Dev Containers: Reopen in Container"
```

- `.devcontainer/compose.yaml` の `..:/workspace:cached` により、リポジトリはホストとコンテナで双方向に同期される
- egress ファイアウォールが有効。npm レジストリは許可済み（`.devcontainer/init-firewall.sh`）
- `git push` はホスト側で実行する（コンテナに認証情報をマウントしない方針）

### コンテナとホストの役割分担

⚠️ **動作確認はコンテナ内で完結しない。** Obsidian は macOS のホストアプリであり、vault はコンテナにマウントされていない。

| 作業 | 実行場所 |
| --- | --- |
| 依存インストール・ビルド・自動テスト | コンテナ内 |
| `verify-vault` の作成・成果物リンクの切り替え | Dev Container 内 |
| Obsidian で `verify-vault` を開く・プラグインを再読み込みする・手動確認する | macOS ホスト |

---

## 動作確認

### 検証 vault を使う

⚠️ **本番 vault（`~/obsidian`）を動作確認に使わない。** frontmatter を書き換えるプラグインのため、バグで既存ノートを破壊するリスクがある。MVP が安定するまでは検証用の別 vault で確認する。

1. リポジトリ内に検証用 vault（`verify-vault/`）を新規に作る（Git 管理外）
2. 検証 vault の `.obsidian/plugins/time-tracker` を、`dist/` への**ディレクトリ**シンボリックリンクにする
   - コンテナ内でビルドした成果物は bind mount 経由でホストにも現れるため、リンク先はコンテナとホストの両方で解決できる相対パスにする
   - ⚠️ `main.js` 単体のようなファイル単位のリンクにしない。Hot-Reload が変更を検知できない（[docs/tech-stack.md](docs/tech-stack.md) 6.2）
3. （任意）検証 vault に [Hot-Reload](https://github.com/pjeby/hot-reload) を入れる。リンク先の `dist/` には `.git` が無いため、`dist/.hotreload` を空ファイルで作成して対象判定を通す（[docs/tech-stack.md](docs/tech-stack.md) 6.2）。導入すればビルドのたびにプラグインが再読み込みされる
   - ⚠️ **現状の `verify-vault/` には未導入**（`.obsidian/plugins/` に hot-reload が無く、`dist/.hotreload` も存在しない）。導入するまでは、ビルドのたびに time-tracker を無効化→有効化するか、Obsidian を再起動して読み込み直す
4. [docs/spec.md](docs/spec.md) の「受け入れ基準」を上から順に確認する

ブラウザ操作が必要な場面では [agent-browser](https://agent-browser.dev/) を使う（`~/dev/CLAUDE.md` 準拠）。

### worktree の成果物を検証 vault へ反映する

`verify-vault/.obsidian/plugins/time-tracker` は `dist/` へのディレクトリシンボリックリンクである（[docs/tech-stack.md](docs/tech-stack.md) 6.2）。worktree 間の切替はリンク先を張り替えるだけでよい。

⚠️ **`data.json`（プラグイン設定）は `dist/` に同居するため、worktree を切り替えるとリンク先の `dist/data.json` に切り替わり、設定も一緒に変わる。** `logFilePath` や `targetFolder` を検証用にカスタマイズしている場合、worktree 切替後は各 `dist/data.json` を手動でそろえるか、切替のたびに設定タブで入力し直す。

⚠️ **`time-tracker` が既にシンボリックリンクであることを確認してから実行する。** `ln -sfn` は既存のシンボリックリンクなら置き換えられるが、実ディレクトリの場合はその中に入れ子でリンクを作ってしまい、切替が黙って失敗する。`test -L time-tracker` が失敗する場合は、上の「検証 vault を使う」手順2のとおりディレクトリシンボリックリンクへ作り直してから進める。

対象 worktree の名前を `WORKTREE_NAME` に入れ、リポジトリルートで次を実行する。

```bash
set -eu
WORKTREE_NAME="<worktree名>"

cd ".wt/$WORKTREE_NAME"
npm run build
for artifact in main.js manifest.json styles.css; do
  test -f "dist/$artifact"
done

cd ../../verify-vault/.obsidian/plugins
test -L time-tracker
ln -sfn "../../../.wt/$WORKTREE_NAME/dist" time-tracker
readlink time-tracker
test -f time-tracker/main.js
```

`../../../.wt/<worktree名>/dist` は、`verify-vault/.obsidian/plugins` から見た相対リンク先である。`readlink` でリンクが対象 worktree の `dist/` を指し、`test -f` で実体を解決できることを確認してから、macOS ホストの Obsidian で `verify-vault` を開く。Hot-Reload は未導入のため（上の手順3）、time-tracker を無効化→有効化するか、Obsidian を再起動してから受け入れ基準を確認する。

main の成果物へ戻す場合は、同じディレクトリで次を実行する。

```bash
set -eu
test -L time-tracker
ln -sfn ../../../dist time-tracker
readlink time-tracker
test -f time-tracker/main.js
```

⚠️ `time-log.md` は作業記録の唯一の正本であり、リンク切り替えの対象ではない。削除・初期化しない。

### 本番 vault へ導入するとき

`~/obsidian/CLAUDE.md` の「コミュニティプラグイン不使用」に対する例外として、自作プラグインの導入を同ファイルへ追記する。

---

## テスト方針

`~/dev/CLAUDE.md` の「関数ごとに必ずテストを書く」に従う。

- Obsidian API に依存しない**純粋関数を切り出し**、そこを自動テストの対象にする
  - ログのパース／シリアライズ、経過時間の計算、時間単位への丸め、ノート別の累計集計
- Obsidian API 依存部分（ステータスバー、コマンド登録、frontmatter 書き込み）は検証 vault での手動確認でカバーする
- テストランナーは **Vitest**（[docs/tech-stack.md](docs/tech-stack.md)）
- **ESLint は `eslint-plugin-obsidianmd` を有効にする。** モバイル互換の破壊（`no-nodejs-modules`）など、自動テストでは検出できない事故を機械的に弾くための保険であり、外さない

---

## 注意点

- **明細ログ（`time-log.md`）が唯一の正本。** frontmatter の `actual_workload` は派生値であり、ログから再計算できる状態を常に保つ。二重管理・手計算を発生させる実装にしない
- **再計算はノート単位で失敗を分離する。** 1ノートのfrontmatterが壊れていても、他ノートの`actual_workload`更新を止めず、失敗件数を手動再計算の通知へ出す
- **ファイル監視には必ずデバウンスを入れる。** Obsidian は約2秒ごとにオートセーブするため、編集途中の壊れた行を読んで累計を誤って上書きする
- **ログのパーサは壊れた行を読み飛ばす。** 手修正での事故を許容する設計
- **`onunload()` で確実に後始末する。** Hot-Reload が disable → enable を繰り返すため、タイマー・ファイル監視・ステータスバー要素を片付けないと多重登録される。`registerX()` 系メソッドを使えば自動で解放される（[docs/tech-stack.md](docs/tech-stack.md) 6.3）
- **モバイルでロードされる条件を壊さない。** `manifest.json` の `isDesktopOnly` は `false`、`minAppVersion` は iPhone 側の Obsidian の版を上回らない値にする（[docs/tech-stack.md](docs/tech-stack.md) 4.2）。iPhone からの停止操作は要件であり、どちらを外してもモバイルで無言でロードされなくなる
- **ローカル専用運用。** `versions.json` / `version-bump.mjs` / `npm version` によるリリース作業は行わない（[docs/tech-stack.md](docs/tech-stack.md) 4）
