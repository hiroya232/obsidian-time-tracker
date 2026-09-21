# aidd-template

GitHub Codespaces / Dev Container 上で Claude Code・Codex CLI をセキュアに実行するためのテンプレート。

## 使い方

- Codespaces または Dev Container でこのリポジトリを開く
- 個人設定（zsh / `~/.claude/`）は dotfiles リポジトリ経由で取り込む

## 初期セットアップ（「Use this template」でコピーした直後にやること）

テンプレートのプレースホルダーを新プロジェクトの内容に置き換える。

### `.devcontainer/devcontainer.json`

- `name`: `"Your Project Name"` → プロジェクト名
- `service`: `"aidd"` → リポジトリ名、または短い識別子に変更し、`compose.yaml` のサービスキーと必ず一致させる（例: `dotfiles`は`cc`、`agent-kit`はリポジトリ名そのまま）
- `mounts` の `source=aidd-...`: プレフィックスを上記 `service` に合わせて変更（例: `agent-kit-bashhistory-...`）

### `.devcontainer/compose.yaml`

- サービスキー `aidd:` → `devcontainer.json` の `service` と同じ値
- `container_name: your_app_name-aidd` → `service` と同じ値、または `<リポジトリ名>-<service>`。本番/開発の環境区別があるわけではないので `-dev` 等の環境接尾辞は付けない

### `README.md`

- タイトル `# aidd-template` → プロジェクト名
- 「同梱ツール」は、使うツール構成が変わらなければそのまま流用可。「使い方」はプロジェクト内容に応じて書き換える
- `SECURITY.md` は、セキュリティ構成を変える予定がなければそのまま流用可

過去の実例: `dotfiles` リポジトリ（Codex不要のため `.codex` 関連mountを削除、service名・container_nameは `cc`／`dotfiles-cc`）、`agent-kit` リポジトリ（service名・container_name共に `agent-kit`）

## `.github` のワークフロー

`.github/` 配下のワークフロー・スクリプト・プロンプトテンプレートの一覧は [`.github/WORKFLOWS.md`](.github/WORKFLOWS.md) を参照。  

## Issue の AI 自動実装  

Issue に `agent` ラベルを付けると、AI が DevContainer 内で計画、実装、レビュー、チェックを実行し、`agent/issue-<number>` ブランチの Pull Request を作成または更新する。設定する GitHub App、Actions secrets、AWS OIDC の詳細は [`.github/agent-automation.md`](.github/agent-automation.md) を参照。Pull Request のマージは自動化せず、人間の承認を必要とする。  

## `@claude` メンションでの起動  

Issue または PR のコメントで `@claude` とメンションすると、AI がその場で応答し、変更やコミットを行う。実行環境や制約の詳細は [`.github/claude-mention.md`](.github/claude-mention.md) を参照。  

## PR テンプレート

共通 PR テンプレートは [`.github/PULL_REQUEST_TEMPLATE.md`](.github/PULL_REQUEST_TEMPLATE.md) に置く。GitHub が PR 作成時に自動適用するのはこの単一ファイルだけである。

各プロジェクトは aidd-template を remote として登録し、更新をマージして取り込む。共通ファイルは編集しない。

```bash
git remote add aidd-template https://github.com/hiroya232/aidd-template.git
git fetch aidd-template
git merge aidd-template/main   # 履歴が繋がらない場合は --allow-unrelated-histories
```

### プロジェクト固有のテンプレート

共通テンプレートを残したまま、用途別のテンプレートを追加できる。`.github/PULL_REQUEST_TEMPLATE.md` は編集しない。

1. `.github/PULL_REQUEST_TEMPLATE/<name>.md` を作成する
2. `AGENTS.md` の `<!-- apm:end -->` より外側に、次の1行を追記する（マーカー内側は `apm compile` が上書きする）

    ```markdown
    PR本文は `.github/PULL_REQUEST_TEMPLATE/<name>.md` に従う。
    ```

3. 人間が Web UI から固有テンプレートを使う場合は、PR 作成 URL に `?quick_pull=1&template=<name>.md` を付ける

ディレクトリ配下のファイルは GitHub Web UI では自動適用されない。固有テンプレートを持つプロジェクトでも、Web UI から PR を作ると共通テンプレートが入る。`AGENTS.md` の指示はエージェント向けであり、Web UI の挙動は変えない。

`template` クエリパラメータの仕様は [Using query parameters to create a pull request](https://docs.github.com/en/pull-requests/reference/using-query-parameters-to-create-a-pull-request) を参照。`expand=1` は公式ドキュメントにない。

## 同梱ツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）:

- [Claude Code](https://claude.ai/) — `curl -fsSL https://claude.ai/install.sh | bash`
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用。ユーザレベルのセットアップ (`~/.claude/RTK.md` 等) は `postStartCommand` で `rtk init -g --auto-patch` を実行して整える（dotfiles 展開後のタイミングで走らせる必要があるため）
- [Codex CLI](https://github.com/openai/codex) — `curl -fsSL https://chatgpt.com/codex/install.sh | sh` でインストール済み。本体は `~/.codex/packages/standalone`（named volume）に置かれ、fresh volume には image から初期化される。volume 側の版が優先されるため image をリビルドしても版は上がらず、更新は `codex update`。VS Code 拡張 (`openai.chatgpt`) も同梱  
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — `curl -fsSL https://aka.ms/apm-unix | VERSION=v0.31.0 sh && apm --version` でインストール済み。マーケットプレイスの publisher/consumer 運用に使用

## セキュリティ

2 層防御によるファイアウォール構成、Codex CLI 用の seccomp 緩和、信頼できないリポジトリを開く際の注意事項は [SECURITY.md](SECURITY.md) を参照。
