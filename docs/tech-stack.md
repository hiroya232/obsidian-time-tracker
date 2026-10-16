---
codd:
  node_id: "doc:tech-stack"
  type: document
  modules: []
  depends_on: []
  depended_by: []
---

# 技術選定

[仕様](spec.md) を**どの技術で実装するか**を記録する。

---

## 1. 選定結果

| 領域 | 採用 | バージョン |
| --- | --- | --- |
| 言語 | TypeScript | `^5.8.3` — **7.x は採用しない**（[5.4](#54-最新版を採用しない依存)） |
| バンドラ | esbuild | `0.28.2`（完全固定） |
| ランタイム | Node.js | `24`（現行 LTS。Docker image で指定） |
| テストランナー | **Vitest** | `^4.1.10` |
| Lint | **ESLint + eslint-plugin-obsidianmd** | `^9.39.5` + `0.4.1` — **ESLint 10 は採用しない**（[5.4](#54-最新版を採用しない依存)） |
| フォーマッタ | **Prettier** | `^3.9.6` |
| パッケージマネージャ | **npm** | Node 24 同梱版 |

全依存パッケージの一覧は [5.3 採用バージョン一覧](#53-採用バージョン一覧)。選定理由は 2〜3 章。

---

## 2. エコシステムで確定した項目

選択の余地が実質なかったもの。

| 項目 | 内容 |
| --- | --- |
| TypeScript | 公式が型定義 `obsidian.d.ts` を配布しており、代替の現実的な選択肢がない |
| esbuild | 公式サンプルプラグインが `esbuild.config.mjs` を採用。0.x 系のため完全固定する（5.3） |
| 出力形式 | `main.js` / `manifest.json` / `styles.css` の3点。Obsidian 側の仕様であり変更不可。ビルド成果物は `dist/` に集約する（6.4） |
| モジュール形式 | `main.js` は **CJS**。`obsidian` / `electron` / Node 組み込みは external にしてバンドルしない |
| Node.js | Obsidian 公式の要求は v18 以上。どの版を使うかは「5. 依存バージョンの固定方針」で判断する |

---

## 3. 判断が必要だった項目

### 3.1 テストランナー: Vitest

自動テストの対象は Obsidian API に依存しないコードに限る。  
純粋関数（ログのパース／シリアライズ、経過時間の計算、時間単位への丸め、ノート別の累計集計）に加え、`app` のユースケースはインメモリのポートで検証する。  
DOM も Obsidian API のモックも不要。  

- 設定をほぼ書かずに TypeScript を直接テストでき、watch とカバレッジを内蔵している。  
- 対抗馬の `node:test` は追加依存ゼロだが、TypeScript 実行が Node の type stripping 前提になり、watch・カバレッジの手当てが別途必要になる。  
- Jest はこの規模では ts-jest 経由の実行コストに見合う利点がない。  

### 3.2 Lint: ESLint + eslint-plugin-obsidianmd

公式サンプルプラグインが採用している Obsidian 固有の ESLint プラグイン。  
本プラグインの事故リスクに直接対応するルールが含まれることを採用理由とする。  

| ルール | 防げる事故 |
| --- | --- |
| `no-nodejs-modules` | Node 組み込みモジュールを `Platform.isDesktop` ガードなしで使うと検出。**iPhone から計測を開始・停止できる要件（[requirements.md](requirements.md) 4.2）を静かに壊す実装を防ぐ** |
| `no-unsupported-api` | `manifest.json` の `minAppVersion` より新しい API の使用を検出 |
| `vault/iterate` | 全ファイル走査を検出。「累計を再計算」コマンド（[spec.md](spec.md) 2.2）で踏みやすい |
| `prefer-window-timers` / `no-global-this` | ステータスバーの経過時間タイマー実装での popout ウィンドウ非対応を防ぐ |
| `settings-tab/*` | 設定タブ（[spec.md](spec.md) 2.7）の実装パターンを矯正 |

`src/` の層の依存方向（`core ← app ← adapters/ui ← main`）は `@typescript-eslint/no-restricted-imports` で強制する。  
`eslint-plugin-obsidianmd` の禁止 import リストも同じ設定に含める。  
層の定義は [architecture.md](architecture.md) を参照。  

Biome は lint と format を単一ツールで高速に処理できるが、**上記の Obsidian 固有ルールを一切持たない**。  
とくにモバイル互換の事故は自動テストでも検出できないため、機械的に弾ける価値が速度差を上回る。  

### 3.3 フォーマッタ: Prettier

`.devcontainer/devcontainer.json` の VS Code 拡張に `esbenp.prettier-vscode` が含まれており、追加の環境構築が不要。  

### 3.4 パッケージマネージャ: npm

- コンテナに同梱済みで追加作業が発生しない。  
- 公式サンプルプラグインも `package-lock.json` を使用している。  
- 単一パッケージ構成のため pnpm のディスク効率・速度の利点が出にくく、`.devcontainer/Dockerfile` への corepack 設定追加に見合わない。  

---

## 4. 配布・バージョン運用

**ローカル専用。コミュニティプラグインとして配布しない**ため、リリース運用は行わない。  

| 項目 | 方針 |
| --- | --- |
| `versions.json` | **作らない。** Obsidian 版とプラグイン版の対応表であり、配布しないなら存在意義がない |
| `version-bump.mjs` / `npm version` | **使わない。** 公式サンプルに同梱されているが、リリース作業用のため不要 |
| GitHub Releases への成果物アップロード | **行わない。** ビルドのたびに検証 vault（`vault/`）へ実体コピーで反映する（6.2） |
| `manifest.json` の `version` | 必須フィールドのため `1.0.0` を入れて固定する。運用上バンプしない |
| `manifest.json` の `minAppVersion` | **実際に使用している Obsidian の版を入れる**（[requirements.md](requirements.md) 5）。ただし 4.2 のとおり iPhone 側の版を上回らせない |

### 4.1 minAppVersion を低く設定しない

直感に反するが、`minAppVersion` は**低いほど不便になる**。  
`no-unsupported-api` は「その版に存在しない API」を警告するため、低く設定すると使いたい API が軒並み警告対象になりノイズだけが増える。  
実際に動かしている版を入れれば、それより新しい API はほぼ存在せず、このルールは事実上無音になる。  

本プラグインにとっての `eslint-plugin-obsidianmd` の価値は `no-unsupported-api` ではなく `no-nodejs-modules`（3.2）にある。  
そちらは `minAppVersion` と無関係に効くため、この方針で失うものはない。  

### 4.2 モバイルでロードされる条件

> [!warning]
> [requirements.md](requirements.md) 4.2 の「iPhone からも計測を開始・停止できる」を満たすには、次の2点を満たす。  
>
> - `manifest.json` の `isDesktopOnly` を **`false`** にする。`true` だとモバイルで読み込まれない。  
> - `minAppVersion` が **iPhone 側の Obsidian の版を上回らない**ようにする。Mac だけを見て設定すると iPhone でロードされない。  

---

## 5. 依存バージョンの固定方針

**インストール時点で LTS／安定版だったものに固定する。浮動指定（`latest` 等）は使わない。**  

ただし固定の強度は層ごとに変える。  
すべてを完全固定にしても再現性は上がらず（後述のとおり `package-lock.json` が担保する）、更新の手間だけが増えるため。  

| 層 | 指定方法 | 理由 |
| --- | --- | --- |
| Docker image | `node:24-trixie-slim`（**メジャーまで固定**） | ビルド成果物に影響しない層。再ビルドでパッチを自動取得できる。`~/dev/CLAUDE.md` の Docker 規約「LTS の最新ピン留めバージョンタグ・`latest` 禁止」も満たす |
| npm パッケージ（1.0 以降） | caret（`^x.y.z`）＋ `package-lock.json` をコミット | 再現性は lockfile 側で担保する。caret はパッチを取り込む入口として残す |
| npm パッケージ（**0.x 系**） | **完全固定（caret なし）** | semver 上、0.x はマイナー更新で破壊的変更が許される。該当は `esbuild` / `eslint-plugin-obsidianmd` / `@eslint/json`（5.3） |
| `obsidian` | 導入時点の版に固定 | 公式サンプルは `"latest"` を使っているが、型定義が黙って変わると `no-unsupported-api`（4.1）の判定も変わるため踏襲しない |

> [!warning]
> **`package-lock.json` を必ずコミットする。**  
> 実質の固定装置はこちらで、`package.json` の指定子はその上に乗る更新ポリシーにすぎない。  
> `npm ci` は caret の有無にかかわらず lockfile どおりに入る。  
> 逆に lockfile が無ければ、どれだけ厳密に書いても再現性はない。  

> [!note]
> `package.json` の `allowScripts` は、npm 11.15 以降の `npm approve-scripts` が管理する **install script の承認記録**であり、本プロジェクトではネイティブバイナリを取得する `esbuild@0.28.2` のみを承認している。  
> 現状 npm は未承認でも警告に留めるが、将来のリリースで未承認の install script がブロックされる可能性があるため、依存を追加・更新して承認が必要になったらこのフィールドも更新する。  

### 5.1 Node.js を 24 系にする

現行 LTS は **v24（Krypton）**、v22（Jod）は旧ライン。  
v26 は Current であり本番非推奨（[Node.js 公式](https://nodejs.org/en/about/previous-releases)）。  

v22 も LTS 内で壊れてはいないが、本プロジェクトの開発期間中に EOL を迎える見込みのため 24 系を使う。  
ビルド成果物は esbuild が生成する CJS であり、Node の版に依存しない。  

> [!note]
> `.devcontainer/Dockerfile:1` は `node:24-trixie-slim` を使う。  
> **反映にはコンテナの再ビルドが必要**（`devcontainer up --workspace-folder . --remove-existing-container`、VS Code なら "Dev Containers: Rebuild Container"）。  

### 5.2 連動する項目

- `@types/node` は **Node 本体のメジャーに合わせる**（Node 24 なら `^24`）。  
  ずれると型と実行環境が食い違う。  
- 更新は `npm update` の自動任せにせず、意図した時点でまとめて実施する。  

### 5.3 採用バージョン一覧

`package.json` の `devDependencies` に入れる指定子。  
バージョンは 2026-08-11 時点で npm registry を確認した値（[registry.npmjs.org](https://registry.npmjs.org/)）。  
**依存はすべて devDependencies**（成果物は esbuild が単一の `main.js` にバンドルするため、`dependencies` は空になる）。  

| パッケージ | 指定 | 用途 |
| --- | --- | --- |
| `obsidian` | `1.13.1` | 型定義 `obsidian.d.ts`。5 の方針どおり導入時点で固定 |
| `typescript` | `^5.8.3` | 5.4 参照 |
| `tslib` | `^2.8.1` | TypeScript のヘルパー関数 |
| `@types/node` | `^24.0.0` | Node 24 に合わせる（5.2） |
| `esbuild` | `0.28.2` | 0.x のため完全固定 |
| `builtin-modules` | `^5.3.0` | `esbuild.config.mjs` の external 一覧生成に使う |
| `vitest` | `^4.1.10` | 3.1 |
| `eslint` | `^9.39.5` | 5.4 参照 |
| `@eslint/js` | `^9.39.5` | `eslint-plugin-obsidianmd` の peer |
| `@eslint/json` | `0.14.0` | 同 peer。5.4 参照 |
| `typescript-eslint` | `^8.67.0` | 同 peer |
| `eslint-plugin-obsidianmd` | `0.4.1` | 0.x のため完全固定。3.2 |
| `prettier` | `^3.9.6` | 3.3 |

導入しないもの:

- `jiti` — ESLint 設定は `eslint.config.mjs`（JS）で書くため不要。  
  `eslint.config.ts` にすると必要になる。  
- `globals` — 自前の flat config でグローバル宣言をしない方針のため不要（`eslint-plugin-obsidianmd` が内部依存として持つ）。  
- `version-bump.mjs` 関連 — 4 のとおりリリース運用を行わない。  

### 5.4 最新版を採用しない依存

**最新版が使えないものが複数ある。**  
いずれも `eslint-plugin-obsidianmd` / `typescript-eslint` の peerDependencies が上限を決めている。  

| パッケージ | npm の `latest` | 採用 | 上限を決めている制約 |
| --- | --- | --- | --- |
| `typescript` | `7.0.2` | `^5.8.3` | `typescript-eslint@8.67.0` の peer が `typescript: ">=4.8.4 <6.1.0"`。**TS 7（Go 実装）は範囲外**。TS 6 は dist-tag が `beta: 6.0.0-beta` で安定版未リリースのため、範囲内の最新安定版は 5.x |
| `eslint` | `10.8.1` | `^9.39.5` | `eslint-plugin-obsidianmd@0.4.1` の peer が `@eslint/js: "^9.30.1"`。ESLint 10 に上げると `@eslint/js@10.x` が必要になり衝突する。`9.39.5` は npm の `maintenance` タグ |
| `@eslint/js` | `10.0.1` | `^9.39.5` | 同上 |
| `@eslint/json` | `2.0.1` | `0.14.0` | 同 plugin の peer が `"0.14.0"` の**完全一致指定** |
| `@types/node` | `26.2.0` | `^24.0.0` | Node 本体のメジャーに合わせる（5.2） |

> [!note]
> 上限は `eslint-plugin-obsidianmd` 側が追随すれば解ける。  
> TypeScript 7 / ESLint 10 に上げたくなったら、まず同 plugin の peer 範囲を確認する。  
> 3.2 のとおりモバイル互換の保険が採用理由であり、**plugin を外して最新版に上げる**という順序では判断しない。  

### 5.5 obsidian の peer 不整合（検証済み・実害なし）

`eslint-plugin-obsidianmd@0.4.1` の `obsidian` 指定は壊れている。  
ただし **`npm install` は通る**ため、5.3 の一覧をそのまま採用してよい。  

**壊れている点:**

| 確認事項 | 実際の値 |
| --- | --- |
| `peerDependencies.obsidian` | `"1.8.7"`（**完全一致**） |
| `peerDependenciesMeta` | **未定義**。この peer は optional ではなく必須 |
| `dependencies.obsidian` | `"1.12.3"` — **自身の peer 指定に自分で違反している** |
| 修正版の有無 | `dist-tags.latest` は `0.4.1`。`0.4.0` も同一指定のため、版を下げても回避できない |

素直に読めば `obsidian: 1.13.1`（5.3）との併用は ERESOLVE で失敗するはずだが、実際には失敗しない。  

**検証結果（2026-08-11 / npm 11.11.0 / Node 24.14.1）:** 5.3 の `devDependencies` 一式だけを書いた `package.json` で `npm install` を実行し、353 packages が ERESOLVE も peer 警告もなく入ることを確認した。  
`obsidian` は次のように配置される。  

| 配置 | 解決版 |
| --- | --- |
| `node_modules/obsidian`（root） | **1.13.1** — 5.3 の指定どおり |
| `node_modules/eslint-plugin-obsidianmd/node_modules/obsidian` | **1.12.3** — plugin 自身の `dependencies` によるネスト |

plugin の `dependencies.obsidian` がネストに置かれることで peer が自己充足し、root の `1.13.1` と競合しない。  
同じ機構で `typescript` / `@types/node` も plugin 配下にネストされる。  

> [!note]
> **`overrides` は不要。**  
> 上流が peer 指定を直しても壊れないため、先回りして `overrides` を書かない。  
> 将来 npm の解決アルゴリズムが変わって失敗するようになったら、そのとき `overrides` で root の `obsidian` を明示する。  
> `--legacy-peer-deps` は他の peer 検査まで無効化するため使わない。  

雛形作成時に `npm install` が落ちた場合は、上の検証手順（一時ディレクトリで 5.3 の依存だけを入れる）で切り分ける。  

---

## 6. 開発ループ（ホットリロード）

**[Hot-Reload](https://github.com/pjeby/hot-reload) を検証 vault にインストールする。**  
検証 vault 側の設定であり、本プラグインの依存関係には含めない。  

### 6.1 何をするものか

Web の HMR とは別物で、**Obsidian の「プラグインを無効化 → 有効化」を自動で押すだけ**。  
状態は保持されない。  

Obsidian は `main.js` をプラグイン有効化時に一度読むだけのため、esbuild が再生成しても手動でトグルしない限り反映されない（[公式ドキュメント](https://docs.obsidian.md/Plugins/Getting+started/Build+a+plugin)）。  
Hot-Reload はこの手動操作を消すためのもの。  

| 項目 | 挙動 |
| --- | --- |
| 監視対象 | `main.js` / `styles.css`。`manifest.json` の変更も検知して監視リストを更新する |
| 発火条件 | 変更が止まってから約 0.75 秒後に disable → enable |
| 対象判定 | プラグインフォルダに `.git` または `.hotreload` があれば自動的に対象。設定ファイル不要 |
| 副次効果 | ビルドが壊れて読み込みに失敗した後も、保存し直せば再度有効化を試みる |

### 6.2 ビルド成果物は検証 vault へ実体コピーで反映する

`vault/`（チェックアウト直下の実ディレクトリ、Git管理外）が検証用 vault。  
`esbuild.config.mjs` が `npm run build` / `npm run dev`（watch）のどちらのリビルドでも、ビルド成功のたびに `dist/` の内容を `vault/.obsidian/plugins/time-tracker/` へミラーリングする（`onEnd` フックで実行、Node標準APIのみで実装しrsync等の外部コマンドには依存しない）。  
`vault/` が存在しないチェックアウト（CIなど）では反映処理自体をスキップする。  

反映時に vault 側の次のファイルは除外し、上書き・削除しない。  

| ファイル | 理由 |
| --- | --- |
| `data.json` | Obsidian がプラグイン設定として書き込む。`dist/` 側には存在しない |
| `.hotreload` | Hot-Reload の対象判定用マーカー（下記）。`dist/` から運ぶものではない |

worktree ごとに `vault/` が独立しているため、あるチェックアウトでの `npm run build` が他のチェックアウトの検証 vault に影響することはない。  

`vault/.obsidian/plugins/time-tracker/` には `.git` が無いため、Hot-Reload の対象判定（`.git` または `.hotreload` の存在）を自動では満たさない。  
検証 vault のセットアップ時に `vault/.obsidian/plugins/time-tracker/.hotreload` を空ファイルで作成し、対象判定を通す（反映処理が上表のとおり除外するため、ビルドのたびに消えることはない）。  

### 6.3 `onunload()` の後始末が試される

disable → enable が繰り返されるため、`onunload()` での片付けが不十分だと多重登録が起きる。  
本プラグインはステータスバーの経過時間タイマー（[spec.md](spec.md) 2.5）とログのファイル監視（[spec.md](spec.md) 2.2）を持つため要注意だが、裏を返せば**リークが開発中に早期に露見する**利点でもある。  

### 6.4 ビルド成果物を `dist/` に集約する

`main.js` / `styles.css` は `src/main.ts` / `src/styles.css` から esbuild が生成し `dist/` に出力する（[`esbuild.config.mjs`](../esbuild.config.mjs)）。  
`manifest.json` だけは次の理由でリポジトリルートに正本を置き、ビルド時に `dist/manifest.json` へ実ファイルとしてコピーする。  

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| `manifest.json` の置き場所 | ルート据え置き | `package.json` / `tsconfig.json` と同じリポジトリレベルのメタデータであり、`src/` の実装ファイルとは性質が異なる。加えて `eslint-plugin-obsidianmd` が `fs.readFileSync("manifest.json")` と cwd 決め打ちで読むため（`node_modules/eslint-plugin-obsidianmd/dist/lib/manifest.js:8`）、移動すると読み込みに失敗する |
| `dist/manifest.json` の実体 | symlink ではなく実ファイル | `dist/` の外へ出るリンクが1本でもあると `cp -R` / `rsync` / `zip` での持ち出しが壊れ、「配布されるプラグインフォルダと同一内容の自己完結したディレクトリ」という `dist/` の目的を損なう。手書きの正本はルートの1つだけなので二重管理にはならない |
| `dist/` のクリーン | ビルドのたびに丸ごと削除しない | `dist/` はビルド成果物のみを持つ自己完結したディレクトリ（Obsidian の `saveData()` が書く `data.json` は検証 vault 側 `vault/.obsidian/plugins/time-tracker/` に同居し、`dist/` には無い。6.2）。削除しないのは、リビルドごとの差分反映（6.2）の前提を単純に保つため |

`manifest.json` の `dist/` への反映はビルド開始時の1回のみ（`esbuild.config.mjs` 冒頭で `fs.copyFileSync` を実行）。  
`npm run dev`（watch）起動中に編集した場合は再起動が必要になるが、4 のとおり運用上 `version` はバンプしないため編集頻度は事実上ゼロであり、既知の制約として許容する。  

---

## 7. 環境上の制約

| 制約 | 内容 |
| --- | --- |
| ネットワーク | コンテナの egress ファイアウォールで許可されているレジストリは `registry.npmjs.org`（npm）と `pypi.org` / `files.pythonhosted.org`（codd-dev 用）のみ（`.devcontainer/init-firewall.sh`）。それ以外の取得元を持つツールは追加できない |
| 実行場所 | 依存インストール・ビルド・自動テストはコンテナ内。Obsidian での動作確認はホスト |

---

## 8. 参照

- [Obsidian 公式サンプルプラグイン `package.json`](https://raw.githubusercontent.com/obsidianmd/obsidian-sample-plugin/master/package.json) — ビルド構成・依存バージョンの基準
- [npm registry](https://registry.npmjs.org/) — 5.3 / 5.4 のバージョンと peerDependencies の確認元（`https://registry.npmjs.org/<pkg>/latest`、dist-tag は `https://registry.npmjs.org/-/package/<pkg>/dist-tags`）
- [Obsidian 公式ドキュメント Build a plugin](https://docs.obsidian.md/Plugins/Getting+started/Build+a+plugin) — 必須ファイル・vault への読み込み方
- [eslint-plugin-obsidianmd](https://github.com/obsidianmd/eslint-plugin) — ルール一覧
- [Hot-Reload (pjeby/hot-reload)](https://github.com/pjeby/hot-reload) — 監視対象・対象判定・symlink の制約
- [Node.js リリース一覧](https://nodejs.org/en/about/previous-releases) — LTS の判定基準
