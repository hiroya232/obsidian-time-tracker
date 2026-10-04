# AI駆動開発コンテナテンプレート

GitHub Codespaces / Dev Container 上で、Claude Code・Codex CLI による対話的なコーディングと、GitHub Actions による AI 自動実装を、セキュアに実行するためのテンプレート。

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
- `AIDD-TEMPLATE.md` へのリンク1行は残す。
- `AIDD-TEMPLATE.md` は編集も削除もしない。  
  削除すると、次のマージで modify/delete コンフリクトになる。
- `SECURITY.md` は、セキュリティ構成を変えなければそのまま流用する。  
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
利用側の README にまだ `AIDD-TEMPLATE.md` へのリンクがなければ、利用側の内容はそのままに、このリンクだけ追記する。  
1行目が `# aidd-template` のままだと、`post-create.sh` がテンプレート自身と誤判定し、`.git/info/exclude` に `.claude/`・`.codex/` など APM 展開物のパスを追加する。  
その結果、これらのディレクトリに新しく追加したファイルが `git status` に出なくなり、コミットし忘れる原因になる。

## 同梱機能

### DevContainer のツール

`Dockerfile` で image に組み込み済み（ファイアウォール起動後でも利用可能）。  
インストール定義は [`.devcontainer/Dockerfile`](.devcontainer/Dockerfile) を参照。  
バージョンを固定しているのは APM・RTK のみで、Claude Code・Codex CLI は image ビルド時点の最新版が入る。

- [Claude Code](https://claude.ai/) — Dev Container 内のエージェント実行環境
- [Codex CLI](https://github.com/openai/codex) — VS Code 拡張 (`openai.chatgpt`) も同梱。  
  更新は `codex update` で行う
- [APM](https://github.com/microsoft/apm) (Agent Package Manager) — マーケットプレイスの publisher/consumer 運用に使用
- [RTK](https://github.com/rtk-ai/rtk) (Token Killer) — Claude Code の Bash hook (`rtk hook claude`) で利用

### GitHub Actions ワークフロー

- `ci` — push（main）・pull_request で起動し、lint・test・build と smoke test を行う
- `claude` — Issue・PR コメントの `@claude` メンションで起動し、その場で応答して変更やコミットを行う
- `agent-implement` — Issue への `agent` ラベル付与で起動し、DevContainer 内で計画・実装・レビュー・チェックを行い、`agent/issue-<number>` ブランチの Pull Request を作成または更新する。  
  Pull Request のマージは自動化せず、人間の承認を必要とする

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

2 層防御によるファイアウォール構成、Codex CLI 用の seccomp 緩和、信頼できないリポジトリを開く際の注意事項は [SECURITY.md](SECURITY.md) を参照。
