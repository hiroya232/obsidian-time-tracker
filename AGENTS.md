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

**雛形作成・MVP実装（[docs/phases.md](docs/phases.md) 第1段階＋第2段階相当）まで完了。検証 vault での動作確認は未実施。**

- 技術スタックは [docs/tech-stack.md](docs/tech-stack.md) で確定済み（TypeScript / esbuild / Vitest / ESLint + eslint-plugin-obsidianmd / Prettier / npm）どおりに `package.json` を作成済み
- `src/` にログのパース/シリアライズ・経過時間計算・集計（純粋関数、Vitestでテスト済み）と、Obsidian API依存部分（コマンド5種・ステータスバー・リボン・ログ監視デバウンス・設定タブ）を実装済み
- `npm run build` / `npm test` / `npm run lint` はすべて通過済み。次のステップは検証 vault へのシンボリックリンク配置と受け入れ基準（[docs/spec.md](docs/spec.md) 4章）の手動確認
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
2. 検証 vault の `.obsidian/plugins/time-tracker` を、リポジトリルートへの**ディレクトリ**シンボリックリンクにする
   - コンテナ内でビルドした成果物は bind mount 経由でホストにも現れるため、リンク先はコンテナとホストの両方で解決できる相対パスにする
   - ⚠️ `main.js` 単体のようなファイル単位のリンクにしない。Hot-Reload が変更を検知できない（[docs/tech-stack.md](docs/tech-stack.md) 6.2）
3. 検証 vault に [Hot-Reload](https://github.com/pjeby/hot-reload) を入れる。リンク先に `.git` があるため自動で対象になり、ビルドのたびにプラグインが再読み込みされる
4. [docs/spec.md](docs/spec.md) の「受け入れ基準」を上から順に確認する

ブラウザ操作が必要な場面では [agent-browser](https://agent-browser.dev/) を使う（`~/dev/CLAUDE.md` 準拠）。

### worktree の成果物を検証 vault へ反映する

Hot-Reload のディレクトリリンク構成と、worktree を切り替えるための3ファイルリンク構成は併用しない。後者は**手動再読み込み用**であり、対象 worktree の成果物を比較・検証するときだけ使う。以下は、`verify-vault/.obsidian/plugins/time-tracker` が実ディレクトリで、`main.js`・`manifest.json`・`styles.css` が既存のシンボリックリンクであることを前提とする。

対象 worktree の名前を `WORKTREE_NAME` に入れ、リポジトリルートで次を実行する。

```bash
set -eu
WORKTREE_NAME="<worktree名>"

cd ".wt/$WORKTREE_NAME"
npm run build
for artifact in main.js manifest.json styles.css; do
  test -f "$artifact"
done

cd ../../verify-vault/.obsidian/plugins/time-tracker
for artifact in main.js manifest.json styles.css; do
  test -L "$artifact"
  readlink "$artifact"
done

for artifact in main.js manifest.json styles.css; do
  unlink "$artifact"
  ln -s "../../../../.wt/$WORKTREE_NAME/$artifact" "$artifact"
done

for artifact in main.js manifest.json styles.css; do
  readlink "$artifact"
  test -f "$artifact"
done
```

`../../../../.wt/<worktree名>/<成果物>` は、`verify-vault/.obsidian/plugins/time-tracker` から見た相対リンク先である。`readlink` で3リンクが対象 worktree を指し、`test -f` で実体を解決できることを確認してから、macOS ホストの Obsidian で `verify-vault` を開く。Hot-Reload はファイルリンクを監視しないため、time-tracker を無効化→有効化するか、Obsidian を再起動してから受け入れ基準を確認する。

main の成果物へ戻す場合は、同じディレクトリで次を実行する。

```bash
set -eu
for artifact in main.js manifest.json styles.css; do
  test -f "../../../../$artifact"
done

for artifact in main.js manifest.json styles.css; do
  unlink "$artifact"
  ln -s "../../../../$artifact" "$artifact"
done

for artifact in main.js manifest.json styles.css; do
  readlink "$artifact"
  test -f "$artifact"
done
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

- **明細ログ（`time-log.md`）が唯一の正本。** frontmatter の `実績` は派生値であり、ログから再計算できる状態を常に保つ。二重管理・手計算を発生させる実装にしない
- **ファイル監視には必ずデバウンスを入れる。** Obsidian は約2秒ごとにオートセーブするため、編集途中の壊れた行を読んで累計を誤って上書きする
- **ログのパーサは壊れた行を読み飛ばす。** 手修正での事故を許容する設計
- **`onunload()` で確実に後始末する。** Hot-Reload が disable → enable を繰り返すため、タイマー・ファイル監視・ステータスバー要素を片付けないと多重登録される。`registerX()` 系メソッドを使えば自動で解放される（[docs/tech-stack.md](docs/tech-stack.md) 6.3）
- **モバイルでロードされる条件を壊さない。** `manifest.json` の `isDesktopOnly` は `false`、`minAppVersion` は iPhone 側の Obsidian の版を上回らない値にする（[docs/tech-stack.md](docs/tech-stack.md) 4.2）。iPhone からの停止操作は要件であり、どちらを外してもモバイルで無言でロードされなくなる
- **ローカル専用運用。** `versions.json` / `version-bump.mjs` / `npm version` によるリリース作業は行わない（[docs/tech-stack.md](docs/tech-stack.md) 4）
