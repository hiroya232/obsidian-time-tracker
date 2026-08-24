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

`codd propagate` は変更ファイルを `codd.yaml` の `scan.source_dirs` からモジュール名（ディレクトリ名）に変換し、各設計書 frontmatter の `modules` と突き合わせる仕組みのため、**モジュール名はパスではなく名前の完全一致**で判定される。このリポジトリの `src/` はサブディレクトリを持たないフラット構成のため、`source_dirs` は `"."` 一本にし（`"src/"` を併記すると `src/` 配下が二重に歩かれ import エッジが重複するため書かない）、`docs/spec.md` の `modules` は `["src"]`（`src/` 全体を1モジュールとして扱う粗い粒度）にしてある。設計書が `spec.md` 1冊しかない現状ではこれで十分に機能する（`src/` をサブディレクトリに分けて運用する段階になったら、`modules` も合わせて見直す）。

### frontmatter

`docs/requirements.md` / `docs/spec.md` / `docs/tech-stack.md` の先頭に `codd:` frontmatter を付与している。`node_id` の接頭辞が codd 側のノード種別推定に使われる（`req:`=requirement、`design:`=design、`doc:`=一般文書）。

- `depends_on` / `depended_by` は必ず空配列を明示する（キー省略・null にしない。上流の既知バグ [issue #33](https://github.com/yohey-w/codd-dev/issues/33) の回避策だったが、3.37.0 で修正済み。現在は単に validate の警告を避けるため）
- **実エッジを張るときは文字列ではなくオブジェクト形式で書く。** `codd validate` は `depends_on: ["req:xxx"]` のような文字列要素も通してしまうが、`codd scan` はマッピング以外の要素（`id` を持つオブジェクト）を無視して静かに読み飛ばすため、文字列のままだと doc 間のエッジが一切グラフに乗らない。`depends_on: [{id: "req:xxx"}]`（YAML表記では `- id: "req:xxx"`）と書く

### フックの導入（任意）

編集時・コミット時に自動で検知が走るようにするフック一式を `scripts/codd/` に用意している。フックの設定ファイル（git hooks、`.claude/settings.json`）はいずれも Git 管理外のため、**各自の環境で以下を実行して配置する**（コンテナを作り直すたびに再実行が必要）。

```bash
bash scripts/codd/install-hooks.sh
```

git hooks の配置先は `.git/hooks` を決め打ちせず `git rev-parse --git-path hooks` で解決している。worktree（`.wt/<name>`）では `.git` がディレクトリではなく `gitdir: ...` を指すファイルになるため決め打ちだと壊れる。`.claude/settings.json` はディレクトリごとに独立なので、**worktree ごとに個別実行が必要**。

- `.git/hooks/pre-commit`：3段構成。① `codd scan`（非ブロッキング）で依存グラフを最新化 → ② frontmatterの無いdocs/配下の.mdをステージするとブロック（ブロッキング、`codd hooks run-pre-commit` に委譲）→ ③ `codd propagate --diff --cached`（`--update`無し）による影響通知（非ブロッキング）
- `.git/hooks/post-commit`：`codd scan`（非ブロッキング）で依存グラフを最新化した後、直前のコミットに対する `codd propagate --diff HEAD~1`（`--update`無し）による影響通知（非ブロッキング）
- `.claude/settings.json` の `PostToolUse`（`Edit|Write`）：編集直後の `codd propagate --diff HEAD`（`--update`無し）による影響通知（非ブロッキング）。scanは行わない（後述）

いずれも codd-dev 同梱のフックレシピ（`codd/hooks/recipes/`）はそのまま使っていない、自作スクリプトである。`codd propagate-from` ではなく `codd propagate --diff` を使っているのは、前者が DAG構築（`impacted_nodes` 算出）のみで `modules` frontmatter によるコード→設計書写像を一切見ないため、本来検知したいはずの「`src/` 変更 → `docs/spec.md`」を拾えないため。同梱レシピはこれに加えて `--dry-run` を付けずに `propagate-from` を呼ぶため、内部で propagate（設計書をAIが書き換え）→ verify → fix（コードをAIが書き換え）→ drift まで自動で走ってしまい、上の「使ってよい範囲」と矛盾する。加えて PostToolUse 用レシピは環境変数 `TOOL_INPUT` を読む実装だが、現行 Claude Code のフック入力は stdin の JSON であり、そのままでは常に空振りする。

#### なぜ pre-commit/post-commit だけ scan するか

`codd propagate` の検知経路は2つあり、`codd scan`（`codd/scan/` への永続化）への依存が異なる。

| 経路 | 例 | scan必須か |
| --- | --- | --- |
| コード→ドキュメント（`modules` frontmatterとの文字列一致） | `src/*.ts` の変更 → `docs/spec.md` | 不要（git diff + frontmatter読み取りのみ） |
| ドキュメント→ドキュメント（`depends_on`/`depended_by` のグラフエッジ） | `docs/requirements.md` の変更 → `docs/spec.md` | **必要**（`codd/scan/nodes.jsonl` を読む） |

`codd impact` もグラフを直接開く実装のため scan 必須（scan が無い/古いと "Resolved to 0 graph nodes" になり実質何も返さない）。

scan 自体は軽い処理（このリポジトリの規模で1〜2秒）なので、低頻度で発火する `pre-commit`/`post-commit` には毎回 `codd scan` を挟んでいる。一方 `claude-post-tool-use.sh` は編集のたびに発火する高頻度フックのため、体感の遅延を避けて scan を入れていない（src変更の検知は元々scan不要なので実害は小さく、doc→doc の穴は次のコミット時に pre-commit が埋める）。`codd impact` を単独で使うときは、事前に手動で `codd scan` を実行すること。
