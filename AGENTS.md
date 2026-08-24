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

**MVP実装・再計算処理の修正・日別集計（`daily_minutes`）の追加まで完了。本番 vault（`~/obsidian`）に導入済みで、第3段階（`daily_minutes`・0.25時間刻み）を含めて稼働中。**

- 技術スタックは [docs/tech-stack.md](docs/tech-stack.md) で確定済み（TypeScript / esbuild / Vitest / ESLint + eslint-plugin-obsidianmd / Prettier / npm）どおりに `package.json` を作成済み
- `src/` にログのパース/シリアライズ・経過時間計算・集計（ノート別・ノート×日付別、純粋関数、Vitestでテスト済み）と、Obsidian API依存部分（コマンド6種・ステータスバー・リボン・ログ監視デバウンス・設定タブ）を実装済み。Bases 向けサンプルを [docs/samples/work-time.base](docs/samples/work-time.base) に用意済み
- 検証 vault（`vaults/dev/`）は構築済みで、`.obsidian/plugins/time-tracker` → `dist/` のシンボリックリンクも配置済み。2026-08-14〜15 の実測ログ（`vaults/dev/time-log.md`）と受け入れ確認用のダミーノート（`vaults/dev/_Tasks/`）は第1〜2段階時点のまま残っており、以降更新していない
- 本番 vault は `vaults/prd/` としてリポジトリからも辿れる（`~/obsidian` への絶対パスシンボリックリンク）。`~/obsidian/time-log.md` と `_Tasks/` 配下の `daily_minutes` / `actual_workload`（0.25時間刻み）が実データで確認できる状態
- 2026-08-17 時点で `npm run build` / `npm test` は通過済み、`npm run lint` は Obsidian 1.13 以降の設定検索 API に関する既存警告1件のみ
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
| `vaults/dev` の作成・成果物リンクの切り替え | Dev Container 内 |
| Obsidian で `vaults/dev` を開く・プラグインを再読み込みする・手動確認する | macOS ホスト |

---

## 動作確認

### 検証 vault と本番 vault を段階的に使う

frontmatter を書き換えるプラグインのため、動作確認は**必ず検証 vault から始め、最終確認・反映だけを本番 vault で行う**。

| vault | 実体 | プラグインのリンク先 | 用途 |
| --- | --- | --- | --- |
| `vaults/dev/` | リポジトリ内の実ディレクトリ（Git管理外） | 既定 `../../../../dist` ／ 検証時は `../../../../.wt/<name>/dist` | 受け入れ基準の一次確認 |
| `vaults/prd/` | `~/obsidian` への絶対パスシンボリックリンク（Git管理外） | `$HOME/dev/obsidian-time-tracker/dist`（vault側に設置済み） | 最終的な動作確認と反映 |

段階運用の手順:

1. `vaults/dev` で対象の受け入れ基準を確認する（下記手順）
2. 本番へ反映する前に、影響範囲（`_Tasks/` と `time-log.md`）をバックアップする（後述「本番 vault へ反映するとき」）
3. main のワークツリーで `npm run build` する
4. `vaults/prd` を macOS ホストの Obsidian で開き、最終確認する

⚠️ **main の `dist/` は本番用成果物。** `npm run build` した瞬間に本番 vault のプラグインが差し替わる。`npm run dev`（watch）を main で回したまま `vaults/prd` の Obsidian を開かない（ビルド途中のコードが 981 ノートに対して動く）。watch を使うときは worktree ＋ `vaults/dev` の組み合わせにする。

⚠️ **`vaults/prd` は Dev Container 内では必ず壊れる。** `.devcontainer/compose.yaml` の `..:/workspace:cached` の外（`~/obsidian`）を指すため、コンテナのマウント範囲に含まれない。本番 vault に触れる操作はすべて macOS ホストで行う。worktree（`.wt/<name>/`）にも `vaults/prd` は存在しない（Git管理外のため複製されない）ので、本番作業は main のワークツリーで行う。

⚠️ **`dist/data.json`（プラグイン設定）は `vaults/dev` と `vaults/prd` で共有される**（[docs/tech-stack.md](docs/tech-stack.md) 6.4）。片方で設定を変えるともう片方にも効く。現在の `logFilePath: time-log.md` / `targetFolder: _Tasks/` はどちらの vault でも成立している。

#### 検証 vault を使う

1. リポジトリ内に検証用 vault（`vaults/dev/`）を新規に作る（Git 管理外）
2. 検証 vault の `.obsidian/plugins/time-tracker` を、`dist/` への**ディレクトリ**シンボリックリンクにする
   - コンテナ内でビルドした成果物は bind mount 経由でホストにも現れるため、リンク先はコンテナとホストの両方で解決できる相対パスにする
   - ⚠️ `main.js` 単体のようなファイル単位のリンクにしない。Hot-Reload が変更を検知できない（[docs/tech-stack.md](docs/tech-stack.md) 6.2）
3. （任意）検証 vault に [Hot-Reload](https://github.com/pjeby/hot-reload) を入れる。リンク先の `dist/` には `.git` が無いため、`dist/.hotreload` を空ファイルで作成して対象判定を通す（[docs/tech-stack.md](docs/tech-stack.md) 6.2）。導入すればビルドのたびにプラグインが再読み込みされる
   - ⚠️ **現状の `vaults/dev/` には未導入**（`.obsidian/plugins/` に hot-reload が無く、`dist/.hotreload` も存在しない）。導入するまでは、ビルドのたびに time-tracker を無効化→有効化するか、Obsidian を再起動して読み込み直す
4. [docs/spec.md](docs/spec.md) の「受け入れ基準」を上から順に確認する

ブラウザ操作が必要な場面では [agent-browser](https://agent-browser.dev/) を使う（`~/dev/CLAUDE.md` 準拠）。

### worktree の成果物を検証 vault へ反映する

`vaults/dev/.obsidian/plugins/time-tracker` は `dist/` へのディレクトリシンボリックリンクである（[docs/tech-stack.md](docs/tech-stack.md) 6.2）。worktree 間の切替はリンク先を張り替えるだけでよい。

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

cd ../../vaults/dev/.obsidian/plugins
test -L time-tracker
ln -sfn "../../../../.wt/$WORKTREE_NAME/dist" time-tracker
readlink time-tracker
test -f time-tracker/main.js
```

`../../../../.wt/<worktree名>/dist` は、`vaults/dev/.obsidian/plugins` から見た相対リンク先である。`readlink` でリンクが対象 worktree の `dist/` を指し、`test -f` で実体を解決できることを確認してから、macOS ホストの Obsidian で `vaults/dev` を開く。Hot-Reload は未導入のため（上の手順3）、time-tracker を無効化→有効化するか、Obsidian を再起動してから受け入れ基準を確認する。

main の成果物へ戻す場合は、同じディレクトリで次を実行する。

```bash
set -eu
test -L time-tracker
ln -sfn ../../../../dist time-tracker
readlink time-tracker
test -f time-tracker/main.js
```

⚠️ `time-log.md` は作業記録の唯一の正本であり、リンク切り替えの対象ではない。削除・初期化しない。

### 本番 vault へ反映するとき

本番 vault（`~/obsidian`）は `~/obsidian/AGENTS.md` の「コミュニティプラグイン不使用」に対する例外として自作プラグインの導入を追記済みで、`.obsidian/plugins/time-tracker` は `$HOME/dev/obsidian-time-tracker/dist`（main の成果物）への絶対パスシンボリックリンクとして既に設置されている。反映作業は `vaults/prd/` 経由で確認し、新たにリンクを張り直す必要はない。

プラグインの書き込み先は `time-log.md`（`src/main.ts` の `vault.create` / `vault.modify`）と、実績を持つノートの frontmatter（`src/main.ts` の `processFrontMatter`）。

⚠️ **後者は `targetFolder` 配下に限らない。** `startTrackingActiveFile` こそ `targetFolder` でノートを絞るが、停止・完了・undo・再計算はそこを経由しない。とくに `recalculateAll`（`src/main.ts`）はログから消えたノートの実績を0へ巻き戻すために**vault全体**を走査する設計（`targetFolder` 外に紛れたノートも巻き戻せるようにするための意図的な挙動）。バックアップは `_Tasks/` 固定ではなく、`actual_workload` / `daily_minutes` プロパティを実際に持つノートから動的に集めることで、この設計と矛盾なく全体をカバーする。本番へ反映する前に、リポジトリルートで次を実行する。

```bash
set -eu
cd ~/dev/obsidian-time-tracker
test -L vaults/prd
mkdir -p .backups
STAMP="$(date +%Y-%m-%d_%H%M)"
FILELIST=".backups/${STAMP}-files.txt"
# ⚠️ vaults/prd はsymlinkのため grep -r で直接渡すと辿らない（macOS標準のBSD grepは
# 明示的に渡したsymlinkディレクトリの中へも再帰しない）。実体パスに解決してから検索する。
VAULT_REAL="$(cd vaults/prd && pwd -P)"
grep -rlE '^actual_workload:|^daily_minutes:' --include='*.md' "$VAULT_REAL" \
  | sed "s|^$VAULT_REAL/||" > "$FILELIST"
echo "time-log.md" >> "$FILELIST"
tar czf ".backups/${STAMP}.tgz" -C vaults/prd -T "$FILELIST"
tar tzf ".backups/${STAMP}.tgz" | wc -l
rm "$FILELIST"
```

復元する場合は `tar xzf .backups/<stamp>.tgz -C vaults/prd` を実行する。`.backups/` は Git 管理外（ローカル専用）。

---

## テスト方針

`~/dev/CLAUDE.md` の「関数ごとに必ずテストを書く」に従う。

- Obsidian API に依存しない**純粋関数を切り出し**、そこを自動テストの対象にする
  - ログのパース／シリアライズ、経過時間の計算、時間単位への丸め、ノート別の累計集計
- Obsidian API 依存部分（ステータスバー、コマンド登録、frontmatter 書き込み）は検証 vault での手動確認でカバーする
- テストランナーは **Vitest**（[docs/tech-stack.md](docs/tech-stack.md)）
- **ESLint は `eslint-plugin-obsidianmd` を有効にする。** モバイル互換の破壊（`no-nodejs-modules`）など、自動テストでは検出できない事故を機械的に弾くための保険であり、外さない

---

## codd-dev による整合性チェック

実装が進むにつれて `docs/requirements.md` / `docs/spec.md` とコードが徐々に乖離していく問題に対応するため、[codd-dev](https://github.com/yohey-w/codd-dev)（PyPI, `codd-dev==3.37.0` に固定）を**後付けの整合性チェック層**として導入している。**既存のspec-first開発フロー自体を置き換えるものではない。**

### 使ってよい範囲

| 使ってよい | 使ってはいけない |
| --- | --- |
| `codd scan` / `codd impact` / `codd validate` | `codd generate` / `codd restore` / `codd plan` / `codd implement` / `codd greenfield`（AIによる設計書・コード自動生成） |
| `codd propagate`（`--update` を付けない場合のみ。設計書が影響を受けることの通知に留める） | `codd propagate --update`（設計書をAIが書き換える） |
| | Pro（有料）機能：`codd review` / `codd verify` / `codd audit` |

`codd/codd.yaml` の `ai_command` は意図的に `"false"`（常に失敗するコマンド）に固定してある。上記の禁止コマンドを誤って実行しても、実際に AI（Claude）が起動して書き換えが走ることはない。

### 使い方

Dev Container 内で `codd` コマンドが使える（`uv tool install codd-dev==3.37.0` で導入済み、[docs/tech-stack.md](docs/tech-stack.md) 参照）。

```bash
codd scan                    # 依存グラフを再構築（codd/scan/、Git管理外・再生成可能）
codd validate                 # frontmatterの整合性チェック（ERRORがあれば非ゼロ終了）
codd impact --diff HEAD       # 直近の変更が及ぼす影響をグラフ経由で分析
codd propagate --diff HEAD    # コード変更が影響する設計書を検知（--update無し = 提案のみ、書き込みなし）
```

`codd propagate` は変更ファイルを `codd.yaml` の `scan.source_dirs` からモジュール名（ディレクトリ名）に変換し、各設計書 frontmatter の `modules` と突き合わせる仕組みのため、**モジュール名はパスではなく名前の完全一致**で判定される。このリポジトリの `src/` はサブディレクトリを持たないフラット構成のため、`source_dirs` に `"."` を加え、`docs/spec.md` の `modules` は `["src"]`（`src/` 全体を1モジュールとして扱う粗い粒度）にしてある。設計書が `spec.md` 1冊しかない現状ではこれで十分に機能する（`src/` をサブディレクトリに分けて運用する段階になったら、`modules` も合わせて見直す）。

### frontmatter

`docs/requirements.md` / `docs/spec.md` / `docs/phases.md` / `docs/tech-stack.md` の先頭に `codd:` frontmatter を付与している。`node_id` の接頭辞が codd 側のノード種別推定に使われる（`req:`=requirement、`design:`=design、`doc:`=一般文書）。`depends_on` / `depended_by` は必ず空配列を明示する（キー省略・null にしない。上流の既知バグ [issue #33](https://github.com/yohey-w/codd-dev/issues/33) の回避策だったが、3.37.0 で修正済み。現在は単に validate の警告を避けるため）。

### フックの導入（任意）

編集時・コミット時に自動で検知が走るようにするフック一式を `scripts/codd/` に用意している。フックの設定ファイル（`.git/hooks/*`、`.claude/settings.json`）はいずれも Git 管理外のため、**各自の環境で以下を実行して配置する**（コンテナを作り直すたびに再実行が必要）。

```bash
bash scripts/codd/install-hooks.sh
```

- `.git/hooks/pre-commit`：frontmatterの無いdocs/配下の.mdをステージするとブロック（ブロッキング）＋影響通知（非ブロッキング）
- `.git/hooks/post-commit`：直前のコミットの影響を通知（非ブロッキング）
- `.claude/settings.json` の `PostToolUse`（`Edit|Write`）：編集直後に影響を通知（非ブロッキング）

いずれも `--dry-run` 付きで `codd propagate-from` を呼ぶ**検知専用**の自作スクリプトであり、codd-dev 同梱のフックレシピ（`codd/hooks/recipes/`）はそのまま使っていない。同梱レシピは `--dry-run` を付けずに `propagate-from` を呼ぶため、内部で propagate（設計書をAIが書き換え）→ verify → fix（コードをAIが書き換え）→ drift まで自動で走ってしまい、上の「使ってよい範囲」と矛盾する。加えて PostToolUse 用レシピは環境変数 `TOOL_INPUT` を読む実装だが、現行 Claude Code のフック入力は stdin の JSON であり、そのままでは常に空振りする。

---

## 注意点

- **明細ログ（`time-log.md`）が唯一の正本。** frontmatter の `actual_workload` は派生値であり、ログから再計算できる状態を常に保つ。二重管理・手計算を発生させる実装にしない
- **再計算はノート単位で失敗を分離する。** 1ノートのfrontmatterが壊れていても、他ノートの`actual_workload`更新を止めず、失敗件数を手動再計算の通知へ出す
- **ファイル監視には必ずデバウンスを入れる。** Obsidian は約2秒ごとにオートセーブするため、編集途中の壊れた行を読んで累計を誤って上書きする
- **ログのパーサは壊れた行を読み飛ばす。** 手修正での事故を許容する設計
- **`onunload()` で確実に後始末する。** Hot-Reload が disable → enable を繰り返すため、タイマー・ファイル監視・ステータスバー要素を片付けないと多重登録される。`registerX()` 系メソッドを使えば自動で解放される（[docs/tech-stack.md](docs/tech-stack.md) 6.3）
- **モバイルでロードされる条件を壊さない。** `manifest.json` の `isDesktopOnly` は `false`、`minAppVersion` は iPhone 側の Obsidian の版を上回らない値にする（[docs/tech-stack.md](docs/tech-stack.md) 4.2）。iPhone からの開始・停止操作は要件であり、どちらを外してもモバイルで無言でロードされなくなる
- **ローカル専用運用。** `versions.json` / `version-bump.mjs` / `npm version` によるリリース作業は行わない（[docs/tech-stack.md](docs/tech-stack.md) 4）
