# AI駆動開発コンテナテンプレート

GitHub Codespaces / Dev Container 上で、Claude Code・Codex CLI による対話的なコーディングを、セキュアに実行するためのテンプレート。

> [!IMPORTANT]
> このファイルは aidd-template が管理する。  
> 利用側のプロジェクト固有の内容は、利用側の `README.md` に書く。

## 使い方

- Codespaces または Dev Container でこのリポジトリを開く
- 個人設定（zsh / `~/.claude/`）は dotfiles リポジトリ経由で取り込む

## 初期セットアップ

テンプレートのプレースホルダーを新プロジェクトの内容に置き換える。

### `.devcontainer/devcontainer.json`

- `name`: `"Your Project Name"` → プロジェクト名。  
  VSCodeのウィンドウタイトルの視認性のため日本語推奨。
- `service`: `"aidd"` → リポジトリ名、または短い識別子に変更し、`compose.yaml` のサービスキーと必ず一致させる
- `mounts` の `source=aidd-...`: プレフィックスを上記 `service` に合わせて変更（例: `agent-kit-bashhistory-...`）

### `.devcontainer/compose.yaml`

- サービスキー `aidd:` → `devcontainer.json` の `service` と同じ値
- `container_name: your_app_name-aidd` → `service` と同じ値、または `<リポジトリ名>-<service>`。  
  本番/開発の環境区別があるわけではないので `-dev` 等の環境接尾辞は付けない

### `README.md`

- タイトルをプロジェクト名に変え、内容はプロジェクトに合わせて自由に書く。  
  1行目が `# aidd-template` のままだと、`post-create.sh` がテンプレート自身と誤判定し、`.git/info/exclude` に `.claude/`・`.codex/` など APM 展開物のパスを追加する。  
  その結果、これらのディレクトリに新しく追加したファイルが `git status` に出なくなり、コミットし忘れる原因になる。
- 末尾の `## AI駆動開発環境` セクションはそのまま残す。  
- `.aidd-template/` は削除しない。  
  削除すると、次の同期で modify/delete コンフリクトになる。

### 初回同期

プレースホルダーの置き換えをコミットした後、[更新の取り込み](#更新の取り込み)の手順で初回同期を行い、`.aidd-template/.version` に基点を記録する。

## 更新の取り込み

反映済みのテンプレートのコミットを基点に、3-way マージで取り込む。  
テンプレートのコミットは利用側の履歴に入らず、同期1回が利用側自身のコミット1つになる。  
共通の設定はテンプレートで行い、プロジェクト固有の変更は利用側で編集してよい。  
利用側の編集は残り、双方が同じ行を変えたときだけ競合する。  

最後に反映したテンプレートのコミットの SHA は、利用側の `.aidd-template/.version` に1行で記録する（`#` で始まる行はコメント）。  
テンプレートは SHA の無い `.version` を持つ。  
初回同期は、`.version` に SHA が無く、かつその履歴にも SHA が一度も無い場合だけである。  
`.version` は同期の対象外なので、利用側の値はテンプレートの更新で変わらない。  

### 手順

1. テンプレートを remote として登録し、取得する（登録済みなら取得だけ）。

    ```bash
    git remote add template https://github.com/hiroya232/aidd-template.git
    git fetch template
    ```

2. 基点は、`sync.sh` が `.aidd-template/.version` から決める。
    - SHA があれば、その SHA を使う。
    - SHA が無く、`git log -p -- .aidd-template/.version` にも SHA が一度も無ければ、初回同期である（`.version` が無い場合を含む）。  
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
      git show template/main:.aidd-template/sync.sh > "$sync" &&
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
    取得か実行に失敗したときは、ブロック全体が失敗で終わる（成功として手順 5 に進まない）。  
    実行前に内容を確認するには、`git show template/main:.aidd-template/sync.sh` を読む。  
    コミットは作らず、HEAD は変えないので、テンプレートのコミットは履歴に入らない。  
    競合は未マージのエントリ（`git status` の `UU`・`AA`・`DU`・`UD`）として残る。  
    `apm.lock.yaml`・`apm.yml`・`AGENTS.md`・ルートの `README.md`・`.aidd-template/.version` は利用側が自分で持つファイルで、テンプレートの変更を反映しない。  
    `.aidd-template/sync.sh` も反映しない（上記のとおり、利用側には置かない）。  
    `AGENTS.md` は `apm.yml` から生成されるため、`apm.yml` と同じ扱いにする。  
    テンプレートの `apm.yml` はテンプレート自身の作業用で、配布しない。  
    利用側は、必要な APM パッケージを各自でインストールする。  
4. 競合を解消する。
5. `.aidd-template/.version` の SHA の行を `git rev-parse template/main` の結果に更新（無ければコメント付きで作成）し、利用側の変更として1コミットにする。

### 競合の解消

- 基本は、利用側の変更の意図を残したうえで、テンプレートの変更を足す。
- `devcontainer.json` と `compose.yaml` のプレースホルダー（`name`・`service`・サービスキー・`container_name`・`mounts` の接頭辞）は、利用側の値を残す。
- テンプレートが削除・移動したファイル（`DU`・`UD`）は、利用側の固有の内容が無ければ、削除に従う。
- 判断できなければ、利用側を暫定採用して報告する。  
  暫定採用したテンプレートの変更は、次回以降の差分に出ないので、報告に残す。

## 同梱機能

### DevContainer のツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）。  
インストール定義は [`.devcontainer/Dockerfile`](../.devcontainer/Dockerfile) を参照。  
バージョンを固定しているのは APM・RTK・mise で、Claude Code・Codex CLI は image ビルド時点の最新版が入る。  
RTK と mise は、版に加えて配布物の内容も固定している。  
固定方法は [外部コードの固定](#外部コードの固定)を参照。  
この image は開発用で、本番環境では使わない。  
本番用の image は別の Dockerfile で作り、開発用のツールを含めない。  

- [Claude Code](https://claude.ai/) — Dev Container 内のエージェント実行環境
- [Codex CLI](https://github.com/openai/codex) — VS Code 拡張 (`openai.chatgpt`) も同梱。  
  更新は `codex update` で行う
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — マーケットプレイスの publisher/consumer 運用に使用
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用
- [mise](https://mise.jdx.dev/) — 利用側のランタイム・CLI の導入に使う。  
  [mise によるツール導入](#mise-によるツール導入)を参照

### 外部コードの固定

image ビルドと CI が取得する外部コードは、タグやブランチではなく内容で固定する。  

| 対象 | 固定方法 | 更新時に書き換える箇所 |
| --- | --- | --- |
| APM | [`.devcontainer/Dockerfile`](../.devcontainer/Dockerfile) が `microsoft/apm` のリリース commit SHA 付き `install.sh` を取得し、`VERSION=` で CLI 版を指定する | `install.sh` の commit SHA と `VERSION=`（`apm.lock.yaml` の `apm_version` と同版） |
| RTK | [`.devcontainer/install-rtk.sh`](../.devcontainer/install-rtk.sh) がタグ付きリリース URL からアーカイブを取得し、プラットフォーム別 SHA-256 を照合する（上流の `install.sh` は使わない） | `RTK_VERSION` と 4 つのダイジェスト |
| mise | `Dockerfile` の `COPY --from=ghcr.io/jdx/mise:<版>@sha256:...` | 版と digest |
| GitHub Actions | `uses:` をコミット SHA で指定し、版をコメントに残す | SHA とコメント |

RTK のリリースアセットは公開後に差し替えられる。  
同じリリースの `checksums.txt` も同時に差し替えられると検証を通ってしまうため、期待するダイジェストをリポジトリ側に持つ。  
RTK のダイジェストは次のコマンドで取得する。  

```bash
gh api repos/rtk-ai/rtk/releases/tags/<tag> --jq '.assets[] | "\(.name) \(.digest)"'
```

`install-rtk.sh` は利用側のホスト向けセットアップからも呼べる。  
導入先は `RTK_INSTALL_DIR` で変える（既定は `~/.local/bin`）。  

### mise によるツール導入

利用側が使うランタイムと CLI（Node・Python・uv・pnpm など）は、リポジトリ直下の `mise.toml` に書く。  
image のビルド時に `mise install --locked` で導入する。  
`mise.toml` が無いリポジトリでは何も導入せず、ビルドは失敗しない。  

- `mise.toml` と `mise.lock` は利用側が所有し、テンプレートは持たない。  
- `mise.lock` は `macos-arm64`・`linux-arm64`・`linux-x64` を含めてコミットする。  
  `mise.lock` に無いツールがあると、`--locked` によりビルドが失敗する。  
- Python と Node の版は `mise.toml` だけに書く。  
  ベースイメージの Node は、`mise.toml` に Node があれば mise の版が優先される。  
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
- ルートに `.dockerignore` を置く場合は、`mise.toml`・`mise.lock`・`.mise/`・`.devcontainer/init-firewall.sh`・`.devcontainer/install-rtk.sh` を許可する。  
  `compose.yaml` の build context がリポジトリルートのため、除外すると COPY が失敗するか、後続の `mise install --locked` が失敗するか、mise のツールが入らない。  

### GitHub Actions ワークフロー

- `verify-devcontainer` — push（main）・pull_request で起動し、DevContainer の build と起動を検証する
- `ci` — push（main）・pull_request で起動し、利用側の `mise.toml` に定義した `lint`・`test`・`build` タスクを実行する

一覧・詳細は [`.github/WORKFLOWS.md`](../.github/WORKFLOWS.md) を参照。

テスト方針は [`.github/verify-devcontainer.md`](../.github/verify-devcontainer.md#テスト方針) を参照。

`ci` は同期で全利用側に配布され、利用側のワークフローは不要である。  
タスクが未定義でも、`mise.toml` が無くても失敗しない。  
検査の内容は利用側の mise のタスクだけで決まり、`ci.yml` は編集しない。  
`.mise/tasks` 配下のファイルで定義した `lint`・`test`・`build` も、`mise.toml` が無くてもタスクとして実行される。  
既存の CI からの移行手順と `mise.toml` の例は [`.github/ci.md`](../.github/ci.md) を参照。  

ブランチ保護の必須ステータスチェックは、`ci / checks` と `verify-devcontainer / build-and-start` の2つにする。  
`ci / checks` を必須から外していた場合は、加え直す。  
独自のワークフローを残した検査があれば、そのチェックも必須に加える。  

## PR テンプレート

共通 PR テンプレートは [`.github/PULL_REQUEST_TEMPLATE.md`](../.github/PULL_REQUEST_TEMPLATE.md) に置く。  
GitHub が PR 作成時に自動適用するのはこの単一ファイルだけである。

Issue は `.github/ISSUE_TEMPLATE/task.yml` の Form を使う。  
`概要`・`背景`・`要件`・`対象外` を必須とし、`関連リソース` は必要な場合に記載する。  

### プロジェクト固有のテンプレート

共通テンプレートを残したまま、用途別のテンプレートを追加できる。  
`.github/PULL_REQUEST_TEMPLATE.md` は編集しない。

1. `.github/PULL_REQUEST_TEMPLATE/<name>.md` を作成する
2. `AGENTS.md` の `<!-- apm:end -->` より外側に、次の1行を追記する（マーカー内側は `apm compile` が上書きする）

    ```markdown
    PR本文は `.github/PULL_REQUEST_TEMPLATE/<name>.md` に従う。
    ```

3. 人間が Web UI から固有テンプレートを使う場合は、PR 作成 URL に `?quick_pull=1&template=<name>.md` を付ける

ディレクトリ配下のファイルは GitHub Web UI では自動適用されない。  
固有テンプレートを持つプロジェクトでも、Web UI から PR を作ると共通テンプレートが入る。  
`AGENTS.md` の指示はエージェント向けであり、Web UI の挙動は変えない。

`template` クエリパラメータの仕様は [Using query parameters to create a pull request](https://docs.github.com/en/pull-requests/reference/using-query-parameters-to-create-a-pull-request) を参照。  
`expand=1` は公式ドキュメントにない。

## セキュリティ

### 2 層防御

- **L2: [`.devcontainer/init-firewall.sh`](../.devcontainer/init-firewall.sh)**
  egress allowlist 以外をブロック（`postStartCommand` で起動時実行）。  
  SSH（tcp/22）も IPv4 の allowlist（GitHub・許可ドメインの解決 IP・ホストのゲートウェイ）の宛先にだけ通る。  
  ファイアウォール適用前に確立済みの接続も、allowlist 外への tcp/22 は塞ぐ。  
  次の経路は L2 では防げない。  
  - DNS（udp/53）は宛先を限定しないため、DNS 経由の持ち出し。  
  - IPv6 は `ip6tables` を設定していないため、IPv6 経由の通信。  
  - tcp/22 以外のポートで確立済みの接続は、`ESTABLISHED,RELATED` の許可により適用後も継続する。  
- **L1: 危険コマンド deny / 機密パスアクセス検知 / プロンプトインジェクション検知**
  このテンプレートには同梱せず、次の2つで構成する。  
  - deny ルール: dotfiles の `claude/settings.json`。ユーザレベルの `~/.claude/` に展開され、コンテナ起動後に有効になる。  
  - hooks: agent-kit の `dev` プラグイン。`apm install` がプロジェクトの `.claude/hooks/dev/` に展開するため、APM 展開物が無いリポジトリでは働かない。

許可ドメインの追加は [`init-firewall.sh`](../.devcontainer/init-firewall.sh) を直接編集する。  
deny ルールの追加は dotfiles の `claude/settings.json` を編集する（このリポジトリの管理外）。  
デフォルトで許可しているドメイン:

- **Anthropic**: `api.anthropic.com`, `claude.ai`, `downloads.claude.ai`, `console.anthropic.com`
- **OpenAI / Codex**: `auth.openai.com`, `chatgpt.com`, `api.openai.com`, `releases.openai.com`
- **その他**: GitHub, npm, VS Code Marketplace, Statsig, Sentry

### Codex CLI 用の sandbox 緩和

`/codex:review`（Codex CLI）は内部サンドボックスに `bwrap`（bubblewrap）を使い、非特権ユーザー名前空間
（`CLONE_NEWUSER`）、mount、`/proc` の再マウントを要求する。  
Docker の既定 seccomp、AppArmor、`/proc` マスクは
これを拒否するため、`compose.yaml` の該当サービスに `security_opt: [seccomp:unconfined, apparmor=unconfined,
systempaths=unconfined]` を設定している。

- **境界は崩さない**: `SYS_ADMIN` や `privileged: true` は付与しない。  
  コンテナの capability 制限（`cap_add: NET_ADMIN/NET_RAW` のみ）と
  `init-firewall.sh` による egress ホワイトリストが、Claude Code を `--dangerously-skip-permissions` で
  安全に運用するための境界として維持される。  
  OpenAI 公式の secure devcontainer 実装
  （[openai/codex PR #17547](https://github.com/openai/codex/pull/17547)）も同じ方針（`SYS_ADMIN`/カスタム
  seccomp プロファイルではなく `seccomp:unconfined`）を採用している
- 反映には DevContainer の Rebuild が必要（`security_opt` はランタイム反映不可）

### Codex CLI 実行体の配置

Codex CLI の本体は `~/.codex/packages/standalone`（named volume）に置く。  
background server が
このパスを固定参照するためで、公式インストーラの既定レイアウトそのものである。  
`~/.codex` は
`auth.json` と同居する node 書き込み可の領域なので、実行体が改変されるとコンテナ再作成を跨いで
持続する。  
この構成は node 権限の奪取自体を L1/L2 で防ぐ方針を変えるものではなく、
実行体の改変を疑う場合は volume を削除して再作成する。

### ⚠️ 信頼できないリポジトリで起動しない

Claude Code の起動時に出る信頼ダイアログで「Yes, proceed」を選ぶと、フォルダ内のファイルが追加の確認なしに実行されうる。  
1.0.87 未満の Claude Code は、この旨の警告が不十分である（GHSA-ph6w-f82w-28w6）。  
このテンプレート自体は `.claude/` を同梱しないが、開発対象としてクローンするリポジトリが独自に
`.claude/` や `.mcp.json` を持ち込む場合は、Claude Code 起動前に削除すること:

```bash
rm -rf .claude/ .mcp.json
```
