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
| APM | [`.devcontainer/Dockerfile`](.devcontainer/Dockerfile) が `microsoft/apm` のリリース commit SHA 付き `install.sh` を取得し、`VERSION=` で CLI 版を指定する | `install.sh` の commit SHA と `VERSION=`（`apm.lock.yaml` の `apm_version` と同版）。[`.github/workflows/claude.yml`](.github/workflows/claude.yml) の `VERSION=` も同版にする |
| RTK | [`.devcontainer/install-rtk.sh`](.devcontainer/install-rtk.sh) がタグ付きリリース URL からアーカイブを取得し、プラットフォーム別 SHA-256 を照合する（上流の `install.sh` は使わない） | `RTK_VERSION` と 4 つのダイジェスト |
| mise | `Dockerfile` の `COPY --from=ghcr.io/jdx/mise:<版>@sha256:...` | 版と digest |
| GitHub Actions | `uses:` をコミット SHA で指定し、版をコメントに残す | SHA とコメント（Dependabot が追従する） |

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
- `pypi:` のツールは、依存ロックが `.mise/` に生成され、`mise.lock` から参照される。  
  `mise.lock` と一緒に `.mise/` もコミットする。  
  uv は 0.12.10 以上にする。  
  0.12.10 未満では mise が依存ロックの生成・再生を拒否する。  
- ルートに `.dockerignore` を置く場合は、`mise.toml`・`mise.lock`・`.mise/`・`.devcontainer/init-firewall.sh`・`.devcontainer/install-rtk.sh` を許可する。  
  `compose.yaml` の build context がリポジトリルートのため、除外すると COPY が失敗するか、後続の `mise install --locked` が失敗するか、mise のツールが入らない。  

### GitHub Actions ワークフロー

- `verify-devcontainer` — push（main）・pull_request で起動し、DevContainer の build と起動を検証する
- `claude` — Issue・PR コメントの `@claude` メンションで起動し、その場で応答して変更やコミットを行う

一覧・詳細は [`.github/WORKFLOWS.md`](.github/WORKFLOWS.md) を参照。

テスト方針は [`.github/verify-devcontainer.md`](.github/verify-devcontainer.md#テスト方針) を参照。

テンプレートは利用側の lint・test・build を CI で実行しない。  
利用側は、自分のワークフローで lint・test・build を実行し、そのチェックを必須ステータスチェックに加える。  
ブランチ保護で必須にしている `ci / checks` は、`verify-devcontainer / build-and-start` に置き換える。  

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

### 2 層防御

- **L2: [`.devcontainer/init-firewall.sh`](.devcontainer/init-firewall.sh)**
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

許可ドメインの追加は [`init-firewall.sh`](.devcontainer/init-firewall.sh) を直接編集する。  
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
