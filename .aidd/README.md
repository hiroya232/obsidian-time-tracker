# AI駆動開発テンプレート

AI エージェントによる開発で共通に使う設定（CI・git フックなど）を、各プロジェクトに配布するためのテンプレート。  

> [!IMPORTANT]  
> このファイルは aidd リポジトリが管理する。  
> 利用側のプロジェクト固有の内容は、利用側の `README.md` に書く。  

## 🚀 初期セットアップ

テンプレートから作ったリポジトリは、何も書き換えずに、[更新の取り込み](#-更新の取り込み)の手動の手順で初回同期する。  
初回同期では、`sync.sh` が aidd リポジトリ自身のためのファイルを消し、利用側のものに作り直す。  

| ファイル | 初回同期後 |
| --- | --- |
| `mise.toml` | `include = [".aidd/mise.toml"]` だけ |
| `mise.lock`・`.mise/locks/` | `.aidd/mise.toml` のツールだけをロックしたもの |
| `apm.yml`・`AGENTS.md`・`README.md` | [`.aidd/scaffold/`](scaffold) のひな形から作ったもの（`apm.yml`・`README.md` の名前は、origin の URL の末尾、origin が無ければディレクトリ名） |
| `apm.lock.yaml` | 無し（続く `apm install` が作る） |
| `plugins/core`・`plugins/dev`・`plugins/obsidian`・`plugins/writing` などプラグインの開発だけに使うファイル | 無し |

- `apm.yml` の依存は `core` プラグインだけ。開発するリポジトリでは、コメントにある `dev` プラグインの行を有効にしてから `apm install` する。  
- `.aidd/` は削除しない（削除すると、次の同期で modify/delete コンフリクトになる）。  
- Cloud Sessions のセットアップスクリプト（`scripts/cloud-setup.sh`）は aidd リポジトリから貼り付けるので、同期のたびに取り除く。  

## 🔄 更新の取り込み

### 自動（SessionStart フック）

[`update-aidd.sh`](../plugins/core/.apm/hooks/scripts/update-aidd.sh) が、起動・resume 時にテンプレートと APM 依存の更新を確認し、リポジトリごとに「更新あり」「最新」「確認できなかった」を表示する。  
フックは取り込まない。  
更新があれば、AI が最初の返事で、取り込むことを伝えてから `update-aidd.sh apply <リポジトリ>` を実行し、結果を伝える。  

- 取り込みは origin の `main` から作る一時 worktree で行い、1コミットにして `main` へ push する（force はしない）。  
- そのあと、今の作業ブランチを最新の `main` の上にリベースする。  
  push 済みの作業ブランチは、履歴が origin と食い違うので `git push --force-with-lease` が要る。  
- 競合したときはリベースを取り消して表示する。未コミットの変更は退避して戻す。  
- 確認する対象は、ローカルではカレントのリポジトリ、クラウド（`CLAUDE_CODE_REMOTE=true`）では `/home/user` 直下の全リポジトリ。  

> [!NOTE]  
> 自動取り込みの安全策は2つ。  
> - 依存に書いた owner は、origin の URL の owner と一致するときだけ信頼する（一致しなければテンプレートは取り込まない）。  
> - 取り込み中の git 操作は、対象リポジトリ側の `core.hooksPath` のフックを実行しない。  

挙動の詳細は、スクリプト冒頭のコメントを参照。  

### 手動（失敗・競合・初回同期のとき）

反映済みのテンプレートのコミットを基点に、3-way マージで取り込む。  
テンプレートのコミットは利用側の履歴に入らず、同期1回が利用側自身の1コミットになる。  
利用側の編集は残り、双方が同じ行を変えたときだけ競合する。  
最後に反映したテンプレートの SHA は、利用側の `.aidd/.version` に1行で記録する（`#` で始まる行はコメント）。  

1. テンプレートを remote として登録し、取得する（登録済みなら取得だけ）。

    ```bash
    git remote add template https://github.com/hiroya232/aidd.git
    git fetch template
    ```

2. 作業ツリーをクリーンにして、`sync.sh` を実行する。  
   基点は `.aidd/.version` から決まる（[基点の決まり方](#基点の決まり方)）。引数でも指定できる（`bash "$sync" <基点の SHA | empty>`）。  
   コミットは作らず、HEAD も変えない。  

    ```bash
    sync=$(mktemp "$(git rev-parse --absolute-git-dir)/sync.XXXXXX") &&
      git show template/main:.aidd/sync.sh > "$sync" &&
      bash "$sync"
    rc=$?
    rm -f "$sync"
    test "$rc" -eq 0
    ```

    - `sync.sh` は利用側に置かず、毎回テンプレートの最新版を使う（利用側に `.aidd/sync.sh` があれば削除する）。  
    - 保存してから実行するのは、パイプで直接シェルに流すと権限チェックで拒否されることがあるため。  
    - 競合は未マージのエントリ（`git status` の `UU`・`AA`・`DU`・`UD`）として残る。  

3. 競合を解消する（[競合の解消](#競合の解消)）。  
4. `apm install` を実行し、戻したフックの登録を作り直す。  
5. `.aidd/.version` の SHA の行を `git rev-parse template/main` の結果に更新し（無ければコメント付きで作成）、利用側の変更として1コミットにする。  

#### 基点の決まり方

| `.aidd/.version` の状態 | `sync.sh` の動作 |
| --- | --- |
| SHA がある | その SHA を基点にする |
| SHA が無く、履歴にも SHA が一度も無い（`.version` が無い場合を含む） | 初回同期。基点を `empty` として全体を取り込み、[初期セットアップ](#-初期セットアップ)のファイルを作り直す（自分の内容を持つリポジトリでは、それらも作り直されるので、コミット前に差分を確かめて戻す）。利用側が意図して削除したファイルも追加として当たるので、同期後に削除し直す |
| SHA が無いが、履歴には SHA がある | `.version` が消えた・空になったので止まる。報告する。復旧は、SHA があった最後のコミットの内容を戻すか、現在の内容に最も近いテンプレートのコミットを基点に引数で指定する |
| 浅い clone | 履歴を判定できないので止まる。`git fetch --unshallow` してやり直す |

#### 同期されないもの

`sync.sh` は、利用側が自分で持つファイル（`apm.yml`・`apm.lock.yaml`・`AGENTS.md`・ルートの `README.md`・`mise.toml`・`mise.lock`・`.aidd/.version` など）を反映しない。  
これらは初回同期でだけ作り直し、2回目以降は変えない（`mise.lock`・`.mise/locks/` は、`.aidd/mise.toml` のツールのエントリだけをロックし直す）。  
`.gitignore` は、aidd が管理するブロック（`# >>>>>>>>>> aidd:start >>>>>>>>>>`〜`# <<<<<<<<<< aidd:end <<<<<<<<<<`）だけを置き換えて先頭に置く。  
利用側の追加や `!` による例外は、ブロックの下に書く。  
`.claude/settings.json`・`.codex/hooks.json`・追跡中の `apm-hooks.json` は、コミット済みの状態に戻す。手で編集したときは、同期の前にコミットする。  
全体と理由は [`sync.sh`](sync.sh) の冒頭のコメントを参照。  

#### 競合の解消

- 基本は、利用側の変更の意図を残したうえで、テンプレートの変更を足す。  
- テンプレートが削除・移動したファイル（`DU`・`UD`）は、利用側の固有の内容が無ければ、削除に従う。  
- 判断できなければ、利用側を暫定採用して報告する。  
  暫定採用したテンプレートの変更は、次回以降の差分に出ないので、報告に残す。  

## 📦 同梱機能

### APM の展開物

- 共通の規約やスキルは `apm install -g` でグローバルに入れる。  
  プロジェクトの `apm.yml` の依存は、`apm install` がプロジェクトに展開する。  
  クラウド開発環境では、aidd リポジトリの `scripts/cloud-setup.sh` が登録する SessionStart フックが、すべてをセッション開始のたびにグローバルに入れる（private のリポジトリの取得にセッションの認証が要るため）。  
- 追跡するのは `apm.yml`・`apm.lock.yaml`・`AGENTS.md` だけ。  
  展開物は、これらから作り直す。  
  展開物には、`.claude/skills/` などのほか、フックの登録先 `.claude/settings.json`・`.codex/hooks.json` と記録の `apm-hooks.json` も含まれる（パスは `.gitignore` を参照）。  
  プロジェクト共有の設定は、追跡しない `.claude/settings.json` には置けない（個人用の `.claude/settings.local.json` も追跡しない）。  
- `AGENTS.md` には、マーカー外にそのプロジェクト固有の指示だけを書く。  
  マーカーの間（`<!-- apm:start -->`〜`<!-- apm:end -->`）は `apm compile` の管理領域で、`targets` が claude だけの間は空のままでよい。  
  `CLAUDE.md` は使わない。  
- 展開物は、clone・`git worktree add`・checkout の後に [`.githooks/post-checkout`](../.githooks/post-checkout) が作り直す。  
  フックは `git config core.hooksPath .githooks` で有効になる（clone 直後は、これと `apm install` を手で実行する）。  
  展開済みなら何もしないので、`apm.lock.yaml` を更新したときは `apm install` か `apm update` を実行する。  

> [!WARNING]  
> フックの登録（`.claude/settings.json` など）を追跡すると、グローバルのフックとコミット済みの登録が両方読み込まれ、フックが2回ずつ動く。  
> `apm-hooks.json` だけを消しても、apm は残った登録を自分のものと認識できず、同じエントリを書き足して2回ずつ動く。  
> apm は、すでに入った重複を取り除かない。  

### CoDD による文書と実装の整合性

[CoDD](https://github.com/yohey-w/codd-dev)（codd-dev）で、設計文書と実装の対応を保つ。  
文書の frontmatter に `modules`（`source_dirs` の直下のディレクトリ名）を書くと、`codd propagate --update` が、変更したファイルに対応する文書を AI で書き換える。  
テンプレートは codd-dev を入れず、`codd/codd.yaml` があるリポジトリでだけ働く [`.githooks/pre-push`](../.githooks/pre-push) を配る（git フックなので、どの AI エージェントでも同じように働く）。  

push のたびに、次を順に実行する。  

| 順 | 実行するもの | push を止める条件 |
| --- | --- | --- |
| 1 | `codd propagate --update`。書き換えた文書を、`CoDD-Propagated: true` の印を付けた別のコミットにする | 文書をコミットしたとき（もう一度 push すると送る）、codd の失敗、更新する文書が未追跡か未コミットの変更を持つとき |
| 2 | `codd impact`。影響を受けるのに差分に無い文書を表示する | 止めない（修正漏れとは限らない） |
| 3 | `codd check` | gate の失敗 |

- コードを正として、確認なしに文書を書き換える。書き換えはコミットの差分に出るので、PR のレビューで読む。  
- 飛ばすときは `git push --no-verify`。codd が見つからないときは、警告だけ出して止めない。  
- `claude` コマンドの認証がサブスクリプションならその枠を使い、`ANTHROPIC_API_KEY` が環境にあれば API 課金になる。  
- codd は利用側の uv の dev 依存として入れる（クラウド開発環境では、セットアップスクリプトが `uv sync --locked` で入れる）。  
- `source_dirs` の外のファイル（`scripts/` など）を文書に対応づけるときは、frontmatter の `conventions` に `file:<パス>` を挙げる。  
- `codd/codd.yaml` と mise タスクは、リポジトリごとに内容が違うので同期しない。  

<details>
<summary>導入するリポジトリで用意するもの</summary>

`pyproject.toml`

```toml
[dependency-groups]
dev = ["codd-dev==3.37.0"]

[tool.uv]
package = false
```

`codd/codd.yaml`（`source_dirs` と `doc_dirs` はリポジトリに合わせる）  
`ai_command` は、差分に合わせて直す propagate には Opus・effort max が過剰なので Sonnet・effort medium にし、文書を新規に作る generate だけ Opus・effort high にする。  

```yaml
version: "0.1.0"
project:
  name: "<リポジトリ名>"
  language: "typescript"
scan:
  source_dirs: ["src/"]
  doc_dirs: ["docs/"]
  exclude: ["**/node_modules/**"]
graph:
  store: "jsonl"
  path: "codd/scan"
ai_command: 'claude --print --model sonnet --effort medium --tools ""'
ai_commands:
  generate: 'claude --print --model opus --effort high --tools ""'
```

`mise.toml`（CI が lint として実行する）

```toml
[tasks."codd:check"]
alias = "lint"
run = ["uv run --locked codd scan", "uv run --locked codd validate"]
```

</details>

### 外部コードの固定

CI と mise が取得する外部コードは、タグやブランチではなく内容で固定する。  

| 対象 | 固定方法 | 更新時に書き換える箇所 |
| --- | --- | --- |
| GitHub Actions | `uses:` をコミット SHA で指定し、版をコメントに残す | SHA とコメント |
| aidd が配るツール（apm・jq・Node・Playwright CLI・Obsidian Headless） | [`.aidd/mise.toml`](mise.toml) で版を指定し、利用側の `mise.lock` でロックする | 版と `mise lock --platform macos-arm64,linux-arm64,linux-x64` |

### ブラウザ操作（Playwright CLI）

ブラウザ操作の標準は Playwright CLI（`playwright-cli`）で、自分のアプリの動作確認・バグ再現・E2E テストの下書きに使う。  
使い分けの規約は、`dev` プラグインの `browser.instructions.md`（[`plugins/dev`](../plugins/dev)）にある。  

- [`.aidd/mise.toml`](mise.toml) が Playwright CLI と Node の版を完全一致で持ち、利用側の `mise.toml` が `include = [".aidd/mise.toml"]` で読み込む（利用側の `mise.toml` に同じツールがあれば、そちらが優先される）。  
  CLI は版ごとに仕様が変わり、スキルも同じ版が要るので固定する。  
  ロックは利用側の `mise.lock` にあり、同期（`.aidd/sync.sh`）が `.aidd/mise.toml` にあるツールだけを対象に `mise lock --platform macos-arm64,linux-arm64,linux-x64` で作り直す。  
- クラウド開発環境では、セットアップスクリプトが `mise install` と `playwright-cli install --skills -g` を実行し、`.aidd/mise.toml` へのリンクを `~/.config/mise/conf.d/` に置く（リポジトリの外でも同じ版を使うため）。  
  手元では、同じコマンドを自分で実行する。  
- Linux の同梱 Chromium は、サンドボックスが既定で無効（0.1.20 以降）。  
- 状態ファイル（`state-save`）は平文でトークンを含むので、`.playwright-cli/` を追跡から外している。  
  `--profile` でリポジトリ内の別の場所に保存するときは、その場所も追跡から外す。  

外部サービスを本物のアカウントで操作するリポジトリには、agent-browser をそのリポジトリのローカルプラグイン（`.apm-plugins/<name>/`）として足す。  
Chrome DevTools MCP は、性能改善のときだけ足す。  

### mise によるツール導入

利用側が使うランタイムと CLI（Node・Python・uv・pnpm など）は、リポジトリ直下の `mise.toml` に書く。  
`ci` ワークフローが `mise install --locked` で導入し、`mise.toml` が無いリポジトリでは何も導入しない。  

- `mise.toml` と `mise.lock` は利用側が持つ。  
  テンプレートが配るツール（配るフック・CI・git フックが使う apm・jq・Obsidian Headless と、Playwright CLI・Node）は `.aidd/mise.toml` に置き、利用側の `mise.toml` が `include = [".aidd/mise.toml"]` で読み込む（同期が保証する）。  
- `mise.lock` は `macos-arm64`・`linux-arm64`・`linux-x64` を含めてコミットする（`mise.lock` に無いツールがあると、`--locked` で導入が失敗する）。  
- Python と Node の版は `mise.toml` だけに書く。  
- uv には、`mise.toml` の `[env]` に `UV_PYTHON_PREFERENCE = "only-system"` を置き、mise の Python だけを使わせる。  
  既定では uv 自身が管理する Python が優先され、固定した版と別の版で仮想環境が作られることがある。  
  置いたあとは、`.venv` を削除してから `uv sync` で作り直す。  
- `pypi:` のツールの依存ロックは `.mise/` に生成されるので、`mise.lock` と一緒にコミットする（uv は 0.12.10 以上）。  

### アーキテクチャの検査（dependency-cruiser）

層と依存の向きの規約（`dev` プラグインの `architecture.instructions.md`、[`plugins/dev`](../plugins/dev)）を、dependency-cruiser で検査する。  
利用側は共通ルール（[`.aidd/dependency-cruiser/architecture.cjs`](dependency-cruiser/architecture.cjs)）を `extends` で継承する。  

1. devDependency に `dependency-cruiser` と `typescript` を入れる（`typescript` も要る理由は [ADR 0018](../docs/decisions/0018-define-app-layers-and-lint-with-dependency-cruiser.md)）。  
2. プロジェクト直下に `.dependency-cruiser.cjs` を置く。  

   ```js
   const {
     DOMAIN,
     unlayeredFilesRule,
     packagePaths,
   } = require("./.aidd/dependency-cruiser/helpers.cjs");

   module.exports = {
     extends: "./.aidd/dependency-cruiser/architecture.cjs",
     required: [unlayeredFilesRule({ entries: ["(^|/)src/main[.]ts$"] })],
     forbidden: [
       {
         name: "domain-no-banned-packages",
         severity: "error",
         from: { path: [DOMAIN] },
         to: { path: packagePaths(["ms"]) },
       },
     ],
   };
   ```

   - `unlayeredFilesRule({ entries })` は、層にもエントリにも属さないファイルを違反にする。  
     `entries` にエントリの置き場所を渡す。  
     `.d.ts` も検査対象なので、グローバルな型宣言ファイル（`global.d.ts` など）を使う場合は `entries` に含める。  
   - `packagePaths(names)` は、指定した npm パッケージの import を禁止するときの `to.path` を作る（`node_modules/<名前>/`・`node_modules/@types/<名前>/`・未解決時の import 文字列の3通りを含む）。  
   - `options` は浅いマージなので、`tsConfig`・`builtInModules` など共通ルールに無い新しいキーを足すだけなら、そのまま `options: { tsConfig: { fileName: "./tsconfig.json" } }` のように書いてよい。  
     `enhancedResolveOptions` など既存のキーの中身を一部変えるときだけ、キー丸ごと置き換わらないよう `require("./.aidd/dependency-cruiser/helpers.cjs").options` からそのキーを展開する（例: `enhancedResolveOptions: { ...options.enhancedResolveOptions, extensions: [".ts"] }`）。  
3. `mise.toml` の `lint` タスクに依存の導入を挟んで `pnpm exec depcruise --output-type err-long <ソースのディレクトリ>` を組み込む（[利用側の定義（TypeScript）](../.github/ci.md#利用側の定義)の `install` タスクの例を参照）。  
   既定の出力形式（`err`）は違反先のファイルだけを示す。  
   `err-long` はルールの `comment` も表示し、直し方が伝わる。  
4. `depcruise` はプロジェクト直下（`node_modules` のある場所）で実行する。  
   共通ルールは実行時のディレクトリを起点に `typescript` を探すため、別の場所で実行すると見つからずエラーになる。  

### GitHub Actions ワークフロー

`ci` は、push（main）・pull_request で起動し、利用側の `mise.toml` に定義した `lint`・`test`・`build` タスクを実行する。  
同期で全利用側に配るので、利用側のワークフローは不要で、`ci.yml` は編集しない。  
タスクが未定義でも、`mise.toml` が無くても失敗しない（`.mise/tasks` 配下のファイルで定義したタスクも実行する）。  
ワークフローの一覧は [`.github/WORKFLOWS.md`](../.github/WORKFLOWS.md)、既存の CI からの移行手順と `mise.toml` の例は [`.github/ci.md`](../.github/ci.md) を参照。  

`llm-test` は、PR で `test:llm` タスクの `sources` か `llm-test` 自身が変わったときに、本物の LLM API を呼ぶテストを実行する。  
判定のぶれ（アサーションの失敗）はチェックを成功にし、PR のコメントで知らせる。  
設定手順は [`.github/llm-test.md`](../.github/llm-test.md) を参照。  

ブランチ保護の必須ステータスチェックは `ci / checks` にする（`llm-test` は加えない）。  
独自のワークフローを残した検査があれば、そのチェックも必須に加える。  

## 🔒 セキュリティ

### 危険コマンド・機密パス・プロンプトインジェクション

危険コマンドの遮断と機密パスへのアクセス拒否は、エージェント自身の判断と、dotfiles の `claude/settings.json`（ユーザレベルの `~/.claude/` に展開される。追加するときはそこを編集する）の deny ルールに任せる。  
deny ルールは dotfiles ごと Cloud Sessions には展開されず、使い捨ての VM と、VM の外に置かれる GitHub の認証情報が代わりを担う。  
プロンプトインジェクションは、ツールの結果をデータとして扱うエージェント自身の仕組みに任せ、aidd では検知しない。  
ネットワークの隔離は、エージェントを動かす環境（クラウド環境の VM など）が担う。  

### ⚠️ 信頼できないリポジトリで起動しない

Claude Code の起動時に出る信頼ダイアログで「Yes, proceed」を選ぶと、フォルダ内のファイルが追加の確認なしに実行されうる。  
1.0.87 未満の Claude Code は、この旨の警告が不十分である（GHSA-ph6w-f82w-28w6）。  
このテンプレート自体は `.claude/` を同梱しないが、開発対象としてクローンするリポジトリが `.claude/` や `.mcp.json` を持ち込む場合は、Claude Code の起動前に削除する。  

```bash
rm -rf .claude/ .mcp.json
```
