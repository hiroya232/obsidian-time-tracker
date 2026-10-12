# AI駆動開発コンテナテンプレート

GitHub Codespaces / Dev Container 上で、Claude Code・Codex CLI による対話的なコーディングと、GitHub Actions 上での `@claude` メンションによる AI 支援を、セキュアに実行するためのテンプレート。

> [!IMPORTANT]
> このファイルは aidd-template が管理する。  
> 利用側のプロジェクトでは編集・削除しない。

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
- 末尾の `## AI駆動開発環境` セクションはそのまま残す。  
- `AIDD-TEMPLATE.md` は編集も削除もしない。  
  削除すると、次のマージで modify/delete コンフリクトになる。
- `DEVCONTAINER-SECURITY.md` は、セキュリティ構成を変えなければそのまま流用する。  
  変える場合は利用側で更新する。  
  編集すると、次のマージでコンフリクトすることがある。

## 更新の取り込み

各プロジェクトは aidd-template を remote として登録し、更新をマージして取り込む。  
共通ファイルは編集しない。

```bash
git remote add template https://github.com/hiroya232/aidd-template.git
git fetch template
git merge template/main   # 履歴が繋がらない場合は --allow-unrelated-histories
```

`README.md` がコンフリクトした場合は、1行目のプロジェクト名を含めて利用側の版を採用する。  
利用側の README に `## AI駆動開発環境` セクションがなければ、利用側の内容はそのままに、このセクションを末尾に追記する。  
1行目が `# aidd-template` のままだと、`post-create.sh` がテンプレート自身と誤判定し、`.git/info/exclude` に `.claude/`・`.codex/` など APM 展開物のパスを追加する。  
その結果、これらのディレクトリに新しく追加したファイルが `git status` に出なくなり、コミットし忘れる原因になる。

## 同梱機能

### DevContainer のツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）。  
インストール定義は [`.devcontainer/Dockerfile`](.devcontainer/Dockerfile) を参照。  
バージョンを固定しているのは APM・RTK・mise で、Claude Code・Codex CLI は image ビルド時点の最新版が入る。  
この image は開発用で、本番環境では使わない。  
本番用の image は別の Dockerfile で作り、開発用のツールを含めない。  

- [Claude Code](https://claude.ai/) — Dev Container 内のエージェント実行環境
- [Codex CLI](https://github.com/openai/codex) — VS Code 拡張 (`openai.chatgpt`) も同梱。  
  更新は `codex update` で行う
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — マーケットプレイスの publisher/consumer 運用に使用
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用
- [mise](https://mise.jdx.dev/) — 利用側のランタイム・CLI の導入に使う。  
  [mise によるツール導入](#mise-によるツール導入)を参照

### mise によるツール導入

利用側が使うランタイムと CLI（Node・Python・uv・pnpm など）は、リポジトリ直下の `mise.toml` に書く。  
image のビルド時に `mise install --locked` で導入する。  
`mise.toml` が無いリポジトリでは何も導入せず、ビルドは失敗しない。  

- `mise.toml` と `mise.lock` は利用側が所有し、テンプレートは持たない。  
- `mise.lock` は `macos-arm64`・`linux-arm64`・`linux-x64` を含めてコミットする。  
  `mise.lock` に無いツールがあると、`--locked` によりビルドが失敗する。  
- Python と Node の版は `mise.toml` だけに書く。  
  ベースイメージの Node は、`mise.toml` に Node があれば mise の版が優先される。  
- ルートに `.dockerignore` を置く場合は、`mise.toml`・`mise.lock`・`.devcontainer/init-firewall.sh` を許可する。  
  `compose.yaml` の build context がリポジトリルートのため、除外すると COPY が失敗するか、mise のツールが入らない。  

### GitHub Actions ワークフロー

- `ci` — push（main）・pull_request で起動し、lint・test・build を行う
- `claude` — Issue・PR コメントの `@claude` メンションで起動し、その場で応答して変更やコミットを行う

一覧・詳細は [`.github/WORKFLOWS.md`](.github/WORKFLOWS.md) を参照。

## PR テンプレート

共通 PR テンプレートは [`.github/PULL_REQUEST_TEMPLATE.md`](.github/PULL_REQUEST_TEMPLATE.md) に置く。  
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

2 層防御によるファイアウォール構成、Codex CLI 用の seccomp 緩和、信頼できないリポジトリを開く際の注意事項は [DEVCONTAINER-SECURITY.md](DEVCONTAINER-SECURITY.md) を参照。
