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
- `~/obsidian`（本番vault）に触れる操作 — コンテナにマウントされておらず到達できない

---

## 動作確認

frontmatter を書き換えるプラグインのため、**必ず `vault/` で確認 → バックアップ → 本番反映 → 本番 vault（`~/obsidian`）で最終確認、の順で進める**。`vault/` はチェックアウト（main・各 worktree）ごとに独立した実ディレクトリで、`npm run build` / `npm run dev`（watch）のたびに `esbuild.config.mjs` が自動で反映する（[docs/tech-stack.md](docs/tech-stack.md) 6.2）。symlink の張り替えは行わない。

| vault | 実体 | 用途 |
| --- | --- | --- |
| `vault/` | チェックアウト直下の実ディレクトリ（Git管理外）。main と各 worktree（`.wt/<name>/vault/`）でそれぞれ独立している | 受け入れ基準の確認 |
| `~/obsidian` | iCloud 実体 `~/Library/Mobile Documents/iCloud~md~obsidian/Documents/default`（Obsidian 公式の iCloud コンテナ）へのシンボリックリンク。`pwd -P` で実体パスに解決できる | 最終確認・本番反映先 |

本番 vault へは `daily_minutes`・0.25時間刻みを含めて導入済みで稼働中。
本番 vault の同期は iCloud Drive（Obsidian Sync から移行済み）。iCloud 固有の制約と運用上の注意は [docs/requirements.md](docs/requirements.md) 5 と [docs/spec.md](docs/spec.md) 2.2 の ⚠️ を参照。
⚠️ main の `vault/` のダミーノート（`_Tasks/`）・実測ログ（`time-log.md`）は MVP 時点のまま更新していない。

- ⚠️ **`~/obsidian` はコンテナ内・worktree内では解決できない。** コンテナのマウント範囲外のため、本番に触れる操作は macOSホストで行う
- ⚠️ **`time-log.md` は唯一の正本。** 削除・初期化しない

初回セットアップ: `vault/` を作り、`.obsidian/plugins/time-tracker/` を実ディレクトリとして作成する。Hot-Reload を使う場合は `vault/.obsidian/plugins/time-tracker/.hotreload` を空ファイルで作成する（[docs/tech-stack.md](docs/tech-stack.md) 6.2）。以後は `npm run build`（または `npm run dev`）を実行するだけで反映される。

### worktree ごとの検証 vault を用意する

worktree を新しく作ったら、main の `vault/` を丸ごと複製して worktree 専用の `vault/` を作る（`.obsidian` 設定・Hot-Reload マーカー・ダミーノートごと引き継げる）。

```bash
set -eu
WORKTREE_NAME="<worktree名>"
cp -a vault ".wt/$WORKTREE_NAME/vault"
```

以後はその worktree 内で `npm run build`（または `npm run dev`）を実行するだけで、その worktree 自身の `vault/.obsidian/plugins/time-tracker/` にだけ反映される。他の worktree・main の `vault/` には触れない。

```bash
set -eu
WORKTREE_NAME="<worktree名>"
(cd ".wt/$WORKTREE_NAME" && npm run build)
test -f ".wt/$WORKTREE_NAME/vault/.obsidian/plugins/time-tracker/main.js"   # 未ビルド・反映漏れを検知
```

複数の worktree を並行して検証する場合は、Obsidian 側でそれぞれの `vault/` を別々の vault として開く。

### 本番 vault へ反映するとき

書き込み先は `time-log.md` と、実績を持つノートの frontmatter（`src/main.ts` の `processFrontMatter`）。**`targetFolder` 配下に限らない** — `recalculateAll` はログから消えたノートの実績を0へ巻き戻すため vault 全体を走査する。反映前に、リポジトリルートでバックアップを取る。

⚠️ iCloud が退避したファイル（実体のない `.icloud` プレースホルダ）は、`grep`・`tar` が読む時点でオンデマンドダウンロードが走る（低速で、オフラインでは失敗する）。バックアップは同期が落ち着いた状態で実行し、必要なら事前に `brctl download ~/obsidian`（効かない場合は Finder でフォルダを選択し「今すぐダウンロード」）で実体を揃える。ほぼ同時編集の直後は `time-log 2.md` などのコンフリクトコピーが無いことも確認してから反映する。

```bash
set -eu
cd ~/dev/obsidian-time-tracker
mkdir -p .backups
STAMP="$(date +%Y-%m-%d_%H%M)"
VAULT_REAL="$(cd ~/obsidian && pwd -P)"  # macOSのBSD grepは明示指定のsymlinkも辿らないため実体パスに解決する
FILELIST=".backups/${STAMP}-files.txt"
grep -rlE '^actual_workload:|^daily_minutes:' --include='*.md' "$VAULT_REAL" \
  | sed "s|^$VAULT_REAL/||" > "$FILELIST"
echo "time-log.md" >> "$FILELIST"
tar czf ".backups/${STAMP}.tgz" -C ~/obsidian -T "$FILELIST"
tar tzf ".backups/${STAMP}.tgz" | wc -l   # 件数が想定どおりか確認してから進む
rm "$FILELIST"
```

復元: `tar xzf .backups/<stamp>.tgz -C ~/obsidian`。`.backups/` は Git 管理外。

反映（main で `npm run build` した後にこれを実行して完了）:

```bash
set -eu
rsync -a --delete --exclude .hotreload --exclude data.json ~/dev/obsidian-time-tracker/dist/ ~/obsidian/.obsidian/plugins/time-tracker/
```

- `--exclude data.json` で本番 vault 側の設定を上書きしない
- `--delete` で `dist/` から消えた・リネームされたファイルを本番 vault 側からも消し、成果物を一致させる。`--exclude` したファイルは削除からも保護されるため `data.json` が消えることはない
- `.hotreload` は検証 vault の Hot-Reload 用のためコピーしない（[docs/tech-stack.md](docs/tech-stack.md) 6.2）
- 反映後は Mac の Obsidian で time-tracker を無効化→有効化するか再起動する
- iPhone 側は iCloud の伝播を待ち、設定 → コミュニティプラグイン に time-tracker が表示・有効化できることと、基準40（[docs/spec.md](docs/spec.md) 4）が通ることを確認する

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

`codd propagate` は変更ファイルを `codd.yaml` の `scan.source_dirs` からモジュール名に変換し、各設計書 frontmatter の `modules` と名前の完全一致で突き合わせる。`src/` はフラット構成のため `source_dirs: ["."]`、`docs/spec.md` の `modules: ["src"]` で `src/` 全体を1モジュールとして扱う（詳細は [codd/codd.yaml](codd/codd.yaml) のコメント）。`src/` をサブディレクトリに分けたら `modules` も見直す。

### frontmatter

`docs/requirements.md` / `docs/spec.md` / `docs/tech-stack.md` の先頭に `codd:` frontmatter を付与している。`node_id` の接頭辞が codd 側のノード種別推定に使われる（`req:`=requirement、`design:`=design、`doc:`=一般文書）。

- `depends_on` / `depended_by` は必ず空配列を明示する（キー省略・null にしない。validate の警告を避けるため）
- **実エッジを張るときは文字列ではなくオブジェクト形式で書く。** `codd scan` は文字列要素（`depends_on: ["req:xxx"]`）を静かに読み飛ばし、doc 間のエッジがグラフに乗らない。`depends_on: [{id: "req:xxx"}]`（YAML表記では `- id: "req:xxx"`）と書く

### フックの導入（任意）

編集時・コミット時に自動で検知が走るようにするフック一式を `scripts/codd/` に用意している。フックの設定ファイル（git hooks、`.claude/settings.json`）はいずれも Git 管理外のため、**各自の環境で以下を実行して配置する**（コンテナを作り直すたびに再実行が必要）。

```bash
bash scripts/codd/install-hooks.sh
```

git hooks の配置先は worktree・`core.hooksPath` にも対応するため `git rev-parse --git-path hooks` で解決している。`.claude/settings.json` はディレクトリごとに独立なので、**worktree ごとに個別実行が必要**。

- `.git/hooks/pre-commit`：3段構成。① `codd scan`（非ブロッキング）で依存グラフを最新化 → ② frontmatterの無いdocs/配下の.mdをステージするとブロック（ブロッキング、`codd hooks run-pre-commit` に委譲）→ ③ `codd propagate --diff --cached`（`--update`無し）による影響通知（非ブロッキング）
- `.git/hooks/post-commit`：`codd scan`（非ブロッキング）の後、直前のコミットに対する `codd propagate --diff HEAD~1`（`--update`無し）による影響通知（非ブロッキング）
- `.claude/settings.json` の `PostToolUse`（`Edit|Write`）：編集直後の `codd propagate --diff HEAD`（`--update`無し）による影響通知（非ブロッキング）。scanは行わない（後述）

いずれも codd-dev 同梱のフックレシピ（`codd/hooks/recipes/`）は使わず自作している。`propagate-from` は `modules` frontmatter によるコード→設計書写像を見ないため使わず `codd propagate --diff` を使う。同梱レシピはさらに `propagate-from` を `--dry-run` 無しで呼ぶため AI 書き換えまで自動実行してしまい「使ってよい範囲」と矛盾する上、PostToolUse 用レシピは現行仕様と異なる `TOOL_INPUT` 環境変数を前提にしている。

#### なぜ pre-commit/post-commit だけ scan するか

`codd propagate` の検知経路は2つあり、`codd scan`（`codd/scan/` への永続化）への依存が異なる。

| 経路 | 例 | scan必須か |
| --- | --- | --- |
| コード→ドキュメント（`modules` frontmatterとの文字列一致） | `src/*.ts` の変更 → `docs/spec.md` | 不要（git diff + frontmatter読み取りのみ） |
| ドキュメント→ドキュメント（`depends_on`/`depended_by` のグラフエッジ） | `docs/requirements.md` の変更 → `docs/spec.md` | **必要**（`codd/scan/nodes.jsonl` を読む） |

`codd impact` もグラフを直接開くため scan 必須（無い/古いと "Resolved to 0 graph nodes" になる）。

scan は軽い処理（このリポジトリの規模で1〜2秒）なので、低頻度な `pre-commit`/`post-commit` には毎回挟んでいる。高頻度な `claude-post-tool-use.sh` では遅延を避けて省略している（doc→doc の穴は次のコミット時に pre-commit が埋める）。`codd impact` を単独で使うときは事前に手動で `codd scan` を実行すること。
