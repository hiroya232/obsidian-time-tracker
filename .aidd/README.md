# AI駆動開発テンプレート

AI エージェントによる開発で共通に使う設定（CI・git フックなど）を、各プロジェクトに配布するためのテンプレート。

> [!IMPORTANT]
> このファイルは aidd リポジトリが管理する。  
> 利用側のプロジェクト固有の内容は、利用側の `README.md` に書く。

## 初期セットアップ

テンプレートのプレースホルダーを新プロジェクトの内容に置き換える。

### `README.md`

- タイトルをプロジェクト名に変え、内容はプロジェクトに合わせて自由に書く。
- 末尾の `## AI駆動開発環境` セクションはそのまま残す。  
- `.aidd/` は削除しない。  
  削除すると、次の同期で modify/delete コンフリクトになる。

### aidd リポジトリ自身のファイル

`mise.toml`・`mise.lock`・`.mise/locks/pypi-yq/`・`apm.yml` は、aidd リポジトリがプラグインの開発に使う内容になっている。  
同期の対象外なので、プロジェクトに合わせて書き換える（`apm.yml` の `marketplace` と `compilation.exclude` は削除する）。  
`plugins/core`・`plugins/dev` などプラグインの開発だけに使うファイルは、初回同期で `sync.sh` が取り除く。  

### 初回同期

プレースホルダーの置き換えをコミットした後、[更新の取り込み](#更新の取り込み)の手順で初回同期を行い、`.aidd/.version` に基点を記録する。

## 更新の取り込み

SessionStart フック（[`update-aidd.sh`](../plugins/core/.apm/hooks/scripts/update-aidd.sh)）が、起動・resume 時にテンプレートと APM 依存の更新を確認し、リポジトリごとに「更新あり」「最新」「確認できなかった」を表示する。  
フックは取り込まない。  
更新があれば、表示されたコマンド（`update-aidd.sh apply <リポジトリ>`）を実行するか、AI に取り込みを頼む。  
取り込みは1コミットにまとめ、origin の `main` から作る一時 worktree で行い、origin の `main` へ push する（force はしない）。  
そのあと、今の作業ブランチを最新の `main` の上にリベースする。  
未コミットの変更があるときは退避（stash）してリベースし、戻す。競合したときはリベースを取り消して元の状態に戻し、表示する。マージ等の途中のときはリベースしない。  
`main` がすでに更新済み（別のチェックアウトが取り込み済み）のときは、更新のコミットを作らず、作業ブランチだけ `main` の上にリベースする。  
作業ブランチが push 済みのときは履歴が origin と食い違うため、`git push --force-with-lease` が要る旨を表示する。  
フックが確認する対象は、ローカルではカレントディレクトリのリポジトリ、クラウド（`CLAUDE_CODE_REMOTE=true`）では `/home/user` 直下の全リポジトリである。  
失敗したときは、原因を表示する（一時 worktree は破棄するため、作業ブランチは変わらない）。  

次の手順は、取り込みが失敗・競合したとき、または初回同期（下記）のときに手で行う。  

反映済みのテンプレートのコミットを基点に、3-way マージで取り込む。  
テンプレートのコミットは利用側の履歴に入らず、同期1回が利用側自身のコミット1つになる。  
共通の設定はテンプレートで行い、プロジェクト固有の変更は利用側で編集してよい。  
利用側の編集は残り、双方が同じ行を変えたときだけ競合する。  

最後に反映したテンプレートのコミットの SHA は、利用側の `.aidd/.version` に1行で記録する（`#` で始まる行はコメント）。  
テンプレートは SHA の無い `.version` を持つ。  
初回同期は、`.version` に SHA が無く、かつその履歴にも SHA が一度も無い場合だけである。  
`.version` は同期の対象外なので、利用側の値はテンプレートの更新で変わらない。  

### 手順

1. テンプレートを remote として登録し、取得する（登録済みなら取得だけ）。

    ```bash
    git remote add template https://github.com/hiroya232/aidd.git
    git fetch template
    ```

2. 基点は、`sync.sh` が `.aidd/.version` から決める。
    - SHA があれば、その SHA を使う。
    - SHA が無く、`git log -p -- .aidd/.version` にも SHA が一度も無ければ、初回同期である（`.version` が無い場合を含む）。  
      基点を `empty` として、全体を取り込む。  
      利用側が意図して削除したファイルも追加として当たるので、同期後に削除し直す。
    - SHA が無いのに、履歴に SHA がある場合は、`.version` が消えた・空になったので、`sync.sh` が止まる。  
      同期を止めて報告する。  
      復旧は、SHA があった最後のコミットの内容を戻すか、現在の内容に最も近いテンプレートのコミットを基点に引数で指定する。
    - 浅い clone（`git rev-parse --is-shallow-repository` が `true`）では履歴を判定できないので、`sync.sh` が止まる。  
      `git fetch --unshallow` してからやり直す。
3. 基点を共通祖先として、テンプレートの更新を作業ツリーに当てる（作業ツリーはクリーンにしておく）。

    ```bash
    sync=$(mktemp "$(git rev-parse --absolute-git-dir)/sync.XXXXXX") &&
      git show template/main:.aidd/sync.sh > "$sync" &&
      bash "$sync"
    status=$?
    rm -f "$sync"
    test "$status" -eq 0
    ```

    基点は引数でも指定できる（`bash "$sync" <基点の SHA | empty>`）。  
    `sync.sh` は、通常の 3-way マージを、基点を指定して行う。  
    パイプで直接シェルに流すと実行の権限チェックで拒否されることがあるため、いったんファイルに保存してから実行する。  
    利用側にコピーは置かず、毎回テンプレートの最新版を使う。  
    一時ファイルは `.git` の中に作るので、作業ツリーはクリーンのままになる。  
    取得か実行に失敗したときは、ブロック全体が失敗で終わる（成功として手順 6 に進まない）。  
    実行前に内容を確認するには、`git show template/main:.aidd/sync.sh` を読む。  
    コミットは作らず、HEAD は変えないので、テンプレートのコミットは履歴に入らない。  
    競合は未マージのエントリ（`git status` の `UU`・`AA`・`DU`・`UD`）として残る。  
    `apm.lock.yaml`・`apm.yml`・`AGENTS.md`・ルートの `README.md`・各エージェントの `apm-hooks.json`・`.aidd/.version` は利用側が自分で持つファイルで、テンプレートの変更を反映しない。  
    `mise.toml`・`mise.lock`・`.mise/locks/pypi-yq/`・`tests/AGENTS.md` も、aidd リポジトリと利用側がそれぞれの内容で持つので反映しない。  
    `.gitignore` は、aidd が管理するブロック（`# >>>>>>>>>> aidd:start >>>>>>>>>>`〜`# <<<<<<<<<< aidd:end <<<<<<<<<<`）だけを同期する。  
    ブロックは利用側のものと置き換わり、常に先頭に置かれる。ブロックの外の行は利用側のものとして、その後ろにそのまま残る。  
    利用側の追加や、`!` による例外は、ブロックの外（下）に書く（後ろの行が勝つ）。  
    マーカーが片方だけなど壊れているときは、何も書き換えずに止まる。  
    `.aidd/sync.sh` も反映しない（上記のとおり、利用側には置かない）。  
    利用側に `.aidd/sync.sh` があれば（テンプレートから作ったリポジトリ）、削除する。  
    `plugins/core` などプラグインの開発だけに使うファイル（`sync.sh` の `aidd_only`）は、初回同期のときだけ削除する。  
    `.claude/settings.json`・`.codex/hooks.json` は、`apm install` が書き足したフックの登録ごと、コミット済みの状態に戻す（追跡していなければ、`.gitignore` 済みのものは残し、そうでなければ削除する）。  
    各エージェントの `apm-hooks.json`（`.claude/apm-hooks.json` など）も、追跡していればコミット済みの状態に戻す。  
    未追跡なら残す（理由は [APM の展開物](#apm-の展開物)）。  
    追跡しているこれらのファイルを手で編集したときは、同期の前にコミットしておく。  
    `AGENTS.md` はプロジェクト固有の指示を書くファイルなので、`apm.yml` と同じく利用側が持つ。  
    テンプレートの `AGENTS.md` は手書きのコメントと空の `<!-- apm:start -->`〜`<!-- apm:end -->` だけを持つ。  
    `targets` が claude だけの間は `apm compile` は不要（Claude Code は `.claude/rules/` を直接読む）で、他のエージェントを使うときに `targets` を足して `apm compile` すればマーカーの間が埋まる。  
    CLAUDE.md は使わない。  
    テンプレートの `apm.yml` はテンプレート自身の作業用で、配布しない。  
    利用側は、必要な APM パッケージを各自でインストールする。  
4. 競合を解消する。
5. `apm install` を実行し、戻したフックの登録を作り直す。
6. `.aidd/.version` の SHA の行を `git rev-parse template/main` の結果に更新（無ければコメント付きで作成）し、利用側の変更として1コミットにする。

### 競合の解消

- 基本は、利用側の変更の意図を残したうえで、テンプレートの変更を足す。
- テンプレートが削除・移動したファイル（`DU`・`UD`）は、利用側の固有の内容が無ければ、削除に従う。
- 判断できなければ、利用側を暫定採用して報告する。  
  暫定採用したテンプレートの変更は、次回以降の差分に出ないので、報告に残す。

## 同梱機能

### APM の展開物

共通の規約やスキルは、`apm install -g` でグローバルにインストールしておく前提とする。  
プロジェクトの `apm.yml` に書いた依存は、`apm install` がプロジェクトに展開する。  
クラウド開発環境では、[`scripts/cloud-setup.sh`](../scripts/cloud-setup.sh) の cloud-start が、共通のものも各リポジトリの `apm.yml` のものも、セッション開始のたびにグローバルに入れる（理由は[クラウド開発環境のセットアップ](#クラウド開発環境のセットアップ)）。  
展開されるスキル・エージェント・フックなど（`.claude/skills/` など、パスは `.gitignore` を参照）は、追跡から外す。  
追跡するのは `apm.yml`・`apm.lock.yaml`・`AGENTS.md` で、展開物はこれらから作り直す。  
`AGENTS.md` のマーカー外には、そのプロジェクト固有の指示だけを書く。  
マーカーの間（`<!-- apm:start -->`〜`<!-- apm:end -->`）は `apm compile` の管理領域で、`targets` が claude だけの間は空のままでよい。  
`.claude/` などのエージェントのディレクトリは、丸ごとは除外しない。  
`apm install` はフックの登録を `.claude/settings.json`・`.codex/hooks.json` に書き足し、書き足したエントリを同じディレクトリの `apm-hooks.json` に記録する。  
登録先の `.claude/settings.json`・`.codex/hooks.json` と記録の `apm-hooks.json` も展開物なので、追跡しない。  
追跡すると、リポジトリを作業ディレクトリにして始めたクラウドのセッションで、`apm install -g` でグローバルに入れたフックとコミット済みの登録が両方読み込まれ、フックが2回ずつ動く。  
`apm-hooks.json` だけを消すと、apm は残った登録を自分のものと認識できず、`apm install` が同じエントリをもう一度書き足し、フックが2回ずつ動く。  
apm は、すでに入った重複を取り除かない。  
プロジェクト共有の設定は、追跡しない `.claude/settings.json` には置けない。  
個人用の `.claude/settings.local.json` も追跡しない。  
作り直すのは、clone・`git worktree add`・checkout の後である。  
`.githooks/post-checkout` が、`apm_modules/` か `apm.lock.yaml` に記録された最初の展開先ファイルが無ければ `apm install` を実行する。  
エージェントや worktree の作り方によらず働くよう、git のフックにしている。  
フックは `core.hooksPath` で有効にする。  
clone 後は `git config core.hooksPath .githooks` と `apm install` を実行する（clone 時の checkout はフックの設定前に終わるため）。  
展開済みの作業ツリーでは何もしないため、`apm.lock.yaml` を更新したときは `apm install` か `apm update` を実行する。  

### CoDD による文書と実装の整合性

[CoDD](https://github.com/yohey-w/codd-dev)（codd-dev）は、設計文書と実装の対応を保つ。  
設計文書の frontmatter に `modules`（`source_dirs` の直下のディレクトリ名）を書くと、`codd propagate` が変更したファイルからその文書を見つけ、`--update` で AI が該当箇所を書き換える。  
テンプレートは codd-dev を入れず、`codd/codd.yaml` があるリポジトリでだけ働く git フックを配る。  
どの AI エージェントで開発しても同じように働くよう、エージェントの指示ではなく git フックにしている。  

`.githooks/pre-push` が、push する差分ごとに次を順に実行する。  

| 順 | 実行するもの | push を止める条件 |
| --- | --- | --- |
| 1 | `codd propagate --update`。AI が書き換えた文書をコミットする | 文書をコミットしたとき（もう一度 push すると、文書のコミットも送る）、codd の失敗、更新する文書が未追跡か未コミットの変更を持つとき |
| 2 | `codd impact`。影響を受ける文書のうち、差分に含まれないものを表示する | 止めない |
| 3 | `codd check`（最後に1回） | gate の失敗 |

- 文書と実装の乖離が問題になるのは push・PR の時点のため、コミットごとではなく push ごとに直す。  
  AI を呼ぶ回数が push の回数までで済む。  
- push 中のコミットには文書を足せないため、文書の修正は `CoDD-Propagated: true` の印を付けた別のコミットにする。  
  次の push では、印のコミットより後の差分だけを文書に反映し、同じ差分で AI を呼び直さない。  
  直す所が無かったときも、印だけのコミットを作る。  
- コードを正として文書を合わせるため、確認なしに文書を書き換える。  
  書き換えはコミットの差分に出るため、PR のレビューで読む。  
  更新が要る文書が無ければ AI は呼ばない。  
- 更新する文書に未コミットの変更があると止めるのは、AI の書き換えがその変更を上書きするのを防ぐため。  
- `impact` の候補は修正漏れとは限らないため、表示するだけで止めない。  
  確度の低い候補（Gray）は表示しない。  
- 更新と検査を飛ばすときは `git push --no-verify`。  
- codd が見つからないときは、警告だけ出して push を止めない。  
  codd は利用側の uv の dev 依存として `.venv` に入れる。  
  クラウド開発環境では、`cloud-setup.sh` の cloud-start が `uv sync --locked` で入れる。  
- フックは post-checkout と同じく `core.hooksPath` で有効になる。  

導入するリポジトリでは、次を用意する。  

`pyproject.toml`（codd-dev は uv の dev 依存で入れ、版を固定する。mise には Python と uv だけを入れる）

```toml
[dependency-groups]
dev = ["codd-dev==3.37.0"]

[tool.uv]
package = false
```

`codd/codd.yaml`（`source_dirs` と `doc_dirs` はリポジトリに合わせる）

```yaml
version: "0.1.0"

project:
  name: "<リポジトリ名>"
  language: "typescript"

scan:
  source_dirs:
    - "src/"
  doc_dirs:
    - "docs/"
  exclude:
    - "**/node_modules/**"

graph:
  store: "jsonl"
  path: "codd/scan"

# AI（claude コマンド）で文書を書くときのモデルと effort。
# 既定の Opus・effort max は、差分に合わせて文書の一部を直す propagate には過剰なため、
# 全体は Sonnet・effort medium にし、文書をゼロから作る generate だけ Opus・effort high にする。
ai_command: 'claude --print --model sonnet --effort medium --tools ""'
ai_commands:
  generate: 'claude --print --model opus --effort high --tools ""'
```

`mise.toml`

```toml
# 文書の frontmatter の検証。CI は lint として実行する。
[tasks."codd:check"]
alias = "lint"
run = ["uv run --locked codd scan", "uv run --locked codd validate"]

# コードの変更で更新が要る文書を出す（AI は使わない）。
[tasks."codd:propagate"]
run = ["uv run --locked codd scan", "uv run --locked codd propagate --diff main"]

# 更新が要る文書を AI で書き換え、書き換えた文書に依存する文書を出す。
# 使用量がかかるため、結果は人が読んでから確定する。
[tasks."codd:update"]
run = [
  "uv run --locked codd scan",
  "uv run --locked codd propagate --diff main --update",
  "uv run --locked codd scan",
  "uv run --locked codd impact --diff main",
]

# 要件や設計文書を直したとき、依存する文書（depends_on）を出す。
[tasks."codd:impact"]
run = ["uv run --locked codd scan", "uv run --locked codd impact --diff main"]
```

- `impact` は、変更したファイルから依存グラフ（`depends_on` と `conventions`）をたどって影響を受ける文書を出し、書き換えはしない。  
  コードの変更が `impact` の起点になるのは、`conventions` に挙げたファイルだけ。  
  `codd:update` は、`propagate` で文書を更新したあとに `impact` を続けて実行し、更新した文書の下流を確かめる。  
- `impact` の下流は、`depends_on` を人が書いただけでは確度が低い（Gray）。  
- `propagate` は、変更したコードに対応する文書が無いとき、変更した文書に依存する文書を更新の対象にする。  
  要件定義だけを直した push でも、依存する仕様書を AI で直す。  
  コードに対応する文書が見つかった push では、依存する文書は直さず、候補として表示する。  

- `claude` コマンドの認証がサブスクリプションなら、その枠を使う。`ANTHROPIC_API_KEY` が環境にあれば、API 課金になる。  
- モジュールは `source_dirs` の直下のディレクトリ名で、直下に置いたファイル（`src/worker.ts` など）や、`source_dirs` の外のファイル（`scripts/`・`wrangler.jsonc` など）は属さない。  
  そうしたファイルを文書に対応づけるときは、文書の frontmatter の `conventions` に `file:<パス>` を挙げる。`impact` とフックが見る。  
- `codd.yaml` と mise タスクは、リポジトリごとに内容が違うため同期の対象にしない。  
  `codd/codd.yaml` があるかどうかが、フックを有効にする条件になるためでもある。  

### 外部コードの固定

CI とセットアップスクリプトが取得する外部コードは、タグやブランチではなく内容で固定する。  

| 対象 | 固定方法 | 更新時に書き換える箇所 |
| --- | --- | --- |
| APM | [`scripts/cloud-setup.sh`](../scripts/cloud-setup.sh) が `microsoft/apm` のリリース commit SHA 付き `install.sh` を取得し、`VERSION=` で CLI 版を指定する | `APM_INSTALLER_SHA`（`gh api repos/microsoft/apm/commits/<tag> --jq .sha`）と `APM_VERSION`（`apm.lock.yaml` の `apm_version` と同版） |
| GitHub Actions | `uses:` をコミット SHA で指定し、版をコメントに残す | SHA とコメント |
| mise | [`scripts/cloud-setup.sh`](../scripts/cloud-setup.sh) がリリース tag の tar.gz を取得し、プラットフォーム別 SHA-256 を照合する | `MISE_VERSION` と 2 つのダイジェスト（`https://github.com/jdx/mise/releases/download/<tag>/SHASUMS256.txt`。版は `ci.yml` の mise と同じ） |
| Playwright CLI・Node | [`.mise/conf.d/aidd.toml`](../.mise/conf.d/aidd.toml) で版を完全一致で指定し、`.mise/mise.lock` でロックする | 版と `mise lock --platform macos-arm64,linux-arm64,linux-x64` |

### クラウド開発環境のセットアップ

[`scripts/cloud-setup.sh`](../scripts/cloud-setup.sh) の全体を、環境のセットアップスクリプトの欄にそのまま貼り付ける。  
貼り付けた内容は環境側に残り、同期では更新されないので、`cloud-setup.sh` を変えたら貼り直す。  
Claude Code のクラウドの入力欄は100行・1行200バイトまでなので、その範囲に収める。  

1つのファイルの中で、実行する時ごとに次の2つに分かれる（境目はファイル内の `=====` のコメント）。  

| 部分 | 実行する時 | 内容 |
| --- | --- | --- |
| セットアップ | セットアップ時に1回 | APM・mise の導入、各リポジトリの `mise.toml` が使う bats-core の導入、`~/.claude/settings.json` の `attribution.sessionUrl: false` の設定 |
| cloud-start | セッション開始のたび | 共通の規約とスキルと各リポジトリの `apm.yml` の依存を `apm install -g` で入れ、各リポジトリで `mise install` と `mise reshim`（`uv.lock` があれば `uv sync --locked` も）を行い、`core.hooksPath` を設定し、テンプレートが配るツールの版をグローバルの mise 設定にも置き、mise の shims を PATH に足す |

- 呼び出しではなく貼り付けにするのは、セットアップスクリプトが private のリポジトリを取得できないため。  
- セットアップの部分は、mise が使える前に動くので、CLI を mise で入れる規約（`AGENTS.md`）の例外として直接入れる。  
- cloud-start は、private の APM 依存の取得にセッションの認証が要るので、セットアップ時には実行できない。  
  そのため `/usr/local/bin/cloud-start` に書き出し、Claude Code の SessionStart フックに登録する。  
  matcher を指定しないので、startup・resume・clear・compact・fork のすべてで実行する。  
- bats-core はリリースに配布物が無く、mise はソースを GitHub API から取る。  
  クラウドのプロキシはセッションに付けていないリポジトリの GitHub API とソースのアーカイブを拒否するので、`mise install` では入らない。  
  そのため、`/home/user/*/mise.toml` の `[tools]` に `bats` の版があれば、セットアップで公式リポジトリを `git clone` し、公式の `install.sh` で `~/.local/opt/bats/<版>` に入れ、`mise link` で登録する。  
  セットアップはリポジトリの clone の後に動くので、各リポジトリの `mise.toml` を読める。  
  セットアップは新しいセッションごとに動くので、`mise.toml` の版を上げたら次のセッションで入る。  
  版は利用側の `mise.toml` が決めるので、「外部コードの固定」と違い内容ではなくタグで取得する。  
  `mise link` した bats の shim は、`/home/user` など `mise.toml` の無い場所で `mise reshim` しても作られない。  
  そのため shim の作り直しは、各リポジトリに入る cloud-start で行う。  
- `attribution.sessionUrl: false` は、クラウドセッションが作るコミットと PR 本文に入るセッション URL を省く。  
  手元のユーザー設定はクラウドに届かないので、セットアップスクリプトでクラウド側の `~/.claude/settings.json` に書く。  
  `Co-Authored-By` 行と「Generated with Claude Code」行は、AI の関与を示す記録として残す。  
- cloud-start は `/home/user/` 下のリポジトリを対象にしており、Claude Code のクラウドの配置を前提とする。  
  ログは `/tmp/cloud-start.log` に出る。  
- プロジェクトのスレッドは `/home/user` で始まり、リポジトリ内の `.claude/` は読み込まれないので、APM の依存はすべて `~/.claude` にグローバルに入れる。  
  プロジェクトにも展開すると、同じフックが2回ずつ動き、`apm install` が書き足したフックで `.claude/settings.json` が変更済みになるので、プロジェクトには展開しない。  
  worktree の作成などで `.githooks/post-checkout` が展開しないよう、`SKIP_APM_INSTALL=1` を `CLAUDE_ENV_FILE` に書く。  
  環境は一時的なものなので、`apm.lock.yaml` の版ではなく `apm.yml` の指定どおりに解決する。  
- `apm.yml` は、mise の Python には PyYAML が無いので、システムの Python（`/usr/bin/python3`）で読む。  
  ローカルパスの依存は、リポジトリの外から入れるため絶対パスにし、文字列でない依存は入れない。  

### ブラウザ操作（Playwright CLI）

エージェントのブラウザ操作ツールの標準は、Playwright CLI（`@playwright/cli`、コマンドは `playwright-cli`）とする。  
自分のアプリの動作確認・バグ再現・E2E テストの下書きに使う。  
使い分けの規約は aidd リポジトリの `dev` プラグイン（`plugins/dev`）の instructions（`browser.instructions.md`）にあり、`apm install -g` で配布される。  

- [`.mise/conf.d/aidd.toml`](../.mise/conf.d/aidd.toml) が Playwright CLI と Node を持ち、同期で全利用側に配られる。  
  ロックは `.mise/mise.lock` と `.mise/locks/` にあり、利用側の `mise.lock` とは別のファイルである。  
  CLI は 0.1.x で版ごとに仕様が変わり、スキルも CLI と同じ版のものが要るので、版を固定する。  
  更新するときは `aidd.toml` の版を書き換え、`mise lock --platform macos-arm64,linux-arm64,linux-x64` でロックを作り直す。  
- クラウド開発環境では、`cloud-setup.sh` の cloud-start が `mise install` と `playwright-cli install --skills -g` を実行し、スキルを `~/.claude/skills` に入れる。  
  手元では、同じコマンドを自分で実行する。  
- クラウド開発環境では、`cloud-setup.sh` の cloud-start が `aidd.toml` を `~/.config/mise/conf.d/` にも置き、リポジトリの外（プロジェクトのスレッドが始まる `/home/user` など）でも同じ版の `playwright-cli` を使えるようにする。  
  複数のリポジトリにある場合は、最後に処理したリポジトリのものが残る。  
  利用側の `mise.toml` が版を上書きしていてもその版が入るよう、リポジトリの外でも `mise install` を実行する。  
- 利用側の `mise.toml` に同じツールがあれば、`mise.toml` が優先される。  
  Node を使わない利用側は、`mise.toml` に `node` を書かなければ、`aidd.toml` の版が使われる。  
- 依存の Playwright は alpha 版に固定されている。  
- Linux の同梱 Chromium は、サンドボックスが既定で無効（0.1.20 以降）である。  
- 実行時の出力（スナップショット・状態ファイル）は `.playwright-cli/` に出る。  
  状態ファイル（`state-save`）は平文でトークンを含むため、`.gitignore` で追跡から外している。  
  `--profile` でリポジトリ内の別の場所に保存する場合は、その場所も追跡から外す。  

外部サービスを本物のアカウントで操作するリポジトリには、agent-browser をそのリポジトリのローカルプラグイン（`.apm-plugins/<name>/`）として追加する。  
テンプレートには入れない。  
Chrome DevTools MCP も常設せず、性能改善などのときだけ足す。  

### mise によるツール導入

利用側が使うランタイムと CLI（Node・Python・uv・pnpm など）は、リポジトリ直下の `mise.toml` に書く。  
`ci` ワークフローが `mise install --locked` で導入する。  
`mise.toml` が無いリポジトリでは何も導入しない。  

- `mise.toml` と `mise.lock` は利用側が所有し、テンプレートは持たない。  
  テンプレートが配るツールは `.mise/conf.d/aidd.toml` に置き、ロックは `.mise/mise.lock` と `.mise/locks/` に出る（`conf.d` のファイルは、親ディレクトリの `mise.lock` を共有する）。  
- `mise.lock` は `macos-arm64`・`linux-arm64`・`linux-x64` を含めてコミットする。  
  `mise.lock` に無いツールがあると、`--locked` により導入が失敗する。  
- Python と Node の版は `mise.toml` だけに書く。  
- uv は mise の Python だけを使う。  
  `mise.toml` の `[env]` に `UV_PYTHON_PREFERENCE = "only-system"` を置く。  
  uv の既定は、uv 自身が管理する Python を PATH 上の Python より優先する。  
  置かないと、`mise.toml` で固定した版ではなく、別の版で仮想環境が作られる場合がある。  
  `only-system` は、uv が自分で管理する Python を使わず、ダウンロードもしない。  
  mise 経由（`mise exec`・`mise activate`・`mise run`）でだけ有効になる。  
  PATH に要件を満たす Python が無いと、uv はダウンロードせずに失敗する。  
  すでに別の Python で作った `.venv` は、`uv run` が再利用する。  
  設定を置いたあとは、`.venv` を削除してから `uv sync` で作り直す。  
- `pypi:` のツールは、依存ロックが `.mise/` に生成され、`mise.lock` から参照される。  
  `mise.lock` と一緒に `.mise/` もコミットする。  
  uv は 0.12.10 以上にする。  
  0.12.10 未満では mise が依存ロックの生成・再生を拒否する。  

### GitHub Actions ワークフロー

- `ci` — push（main）・pull_request で起動し、利用側の `mise.toml` に定義した `lint`・`test`・`build` タスクを実行する

一覧・詳細は [`.github/WORKFLOWS.md`](../.github/WORKFLOWS.md) を参照。

`ci` は同期で全利用側に配布され、利用側のワークフローは不要である。  
タスクが未定義でも、`mise.toml` が無くても失敗しない。  
検査の内容は利用側の mise のタスクだけで決まり、`ci.yml` は編集しない。  
`.mise/tasks` 配下のファイルで定義した `lint`・`test`・`build` も、`mise.toml` が無くてもタスクとして実行される。  
既存の CI からの移行手順と `mise.toml` の例は [`.github/ci.md`](../.github/ci.md) を参照。  

ブランチ保護の必須ステータスチェックは、`ci / checks` にする。  
独自のワークフローを残した検査があれば、そのチェックも必須に加える。  

## セキュリティ

### 危険コマンドの防御

危険コマンド deny / 機密パスアクセス検知 / プロンプトインジェクション検知は、このテンプレートには同梱せず、次の2つで構成する。  
ネットワークの隔離は、エージェントを動かす環境（クラウド環境の VM など）が担い、このテンプレートは持たない。  

- deny ルール: dotfiles の `claude/settings.json`。ユーザレベルの `~/.claude/` に展開される。  
- hooks: aidd リポジトリの `core` プラグイン（`plugins/core`）。`apm install` がプロジェクトの `.claude/hooks/core/` に（クラウド開発環境では `apm install -g` が `~/.claude/hooks/core/` に）展開するため、APM 展開物が無い環境では働かない。

deny ルールの追加は dotfiles の `claude/settings.json` を編集する（このリポジトリの管理外）。

### 更新の取り込み（`update-aidd.sh apply`）

`update-aidd.sh apply` は、`apm.yml` の依存から導いた自分の aidd リポジトリから `template/main:.aidd/sync.sh` を取得・実行する。  
取り込めた更新は、確認なしに origin の `main` へ push する（force はしない）。  
そのあと、今の作業ブランチを `main` の上にリベースする（履歴を書き換える。push 済みなら `--force-with-lease` が要る）。  
取得・push の対象は、依存に書いた自分の aidd リポジトリと、そのプロジェクト自身の origin に限られる。  
依存に書いた owner は、origin の URL の owner と一致するときだけ信頼する（一致しなければテンプレートは取り込まない）。  
取り込み中の git 操作は、対象リポジトリ側の `core.hooksPath` のフックを実行しない。

### ⚠️ 信頼できないリポジトリで起動しない

Claude Code の起動時に出る信頼ダイアログで「Yes, proceed」を選ぶと、フォルダ内のファイルが追加の確認なしに実行されうる。  
1.0.87 未満の Claude Code は、この旨の警告が不十分である（GHSA-ph6w-f82w-28w6）。  
このテンプレート自体は `.claude/` を同梱しないが、開発対象としてクローンするリポジトリが独自に
`.claude/` や `.mcp.json` を持ち込む場合は、Claude Code 起動前に削除すること:

```bash
rm -rf .claude/ .mcp.json
```
