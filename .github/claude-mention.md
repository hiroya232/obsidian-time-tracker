# `@claude` メンションでの起動  

## 概要  

Issue または PR のコメント・レビュー・Issue 本文/タイトルへの `@claude` の記述で workflow が起動。 [.github/workflows/claude.yml](workflows/claude.yml) (3-22)  
起動者の権限確認後、デフォルトブランチのマニフェストから `apm install` で `.claude/`（プロジェクト設定）を解決してランナー側に用意し、GitHub-hosted runner 上で `anthropics/claude-code-action` を実行。 [.github/workflows/claude.yml](workflows/claude.yml)  

## トリガー  

| イベント | 条件 | `@claude` の記述位置 |
| --- | --- | --- |
| `issue_comment` | `created` | コメント本文 |
| `pull_request_review_comment` | `created` | コメント本文 |
| `pull_request_review` | `submitted` | レビュー本文 |
| `issues` | `opened` | Issue 本文またはタイトル |

いずれのイベントも、起動者の `author_association` が `OWNER` / `MEMBER` / `COLLABORATOR` のいずれかであることを条件に含める。 [.github/workflows/claude.yml](workflows/claude.yml) (16-22)  

## 実行モデル  

`.claude/` はプロジェクト側で git 追跡されるが、PR 由来の内容は信頼しない。`.claude/settings.json` 自体も APM プラグインの生成物のため、必ず削除したうえでデフォルトブランチのマニフェストから `apm install` で生成し直す。DevContainer は使わず、ランナー上で apm CLI を直接導入して `apm install` を実行する。  

依存の解決は `$GITHUB_WORKSPACE`（PR の内容）ではなく、**デフォルトブランチを別途チェックアウトした `trusted-default-branch/`** で行う。 [.github/workflows/claude.yml](workflows/claude.yml) の `Checkout default branch for the trusted APM manifest` ステップ  
`pull_request_review` / `pull_request_review_comment` イベントは `GITHUB_REF` が `refs/pull/N/merge`（PR のマージref）になるため、`ref` を指定しない checkout は PR 投稿者が変更した `apm.yml` / `apm.lock.yaml` を含む。APM プラグインは `.claude/hooks/` 配下に実行可能スクリプトを展開し、`.claude/settings.json` 自体もプラグイン生成物のため、悪意あるマニフェストは自前スクリプトとそれを呼ぶ hook 定義を仕込める。hook は Claude の `allowedTools` の外で動くため、Claude に Bash を許可しないことでは防げない。`agent-kit` に限定した APM 用 App token と同じ環境で実行されるため、依存解決は必ずデフォルトブランチのマニフェストで行う。  

`trusted-default-branch/` で `apm install` を実行した後（`.github/workflows/claude.yml` の `Materialize APM artifacts` ステップ）、PR 由来の `$GITHUB_WORKSPACE/.claude/` と `.mcp.json` を secret の有無に関わらず必ず削除し（`Remove untrusted .claude/ and .mcp.json before Claude Code` ステップ）、生成された `trusted-default-branch/.claude/` と（存在すれば）`.mcp.json`（rules・skills・agents・settings）を `$GITHUB_WORKSPACE/` へ明示的にコピーする。 [.github/workflows/claude.yml](workflows/claude.yml) の `Copy trusted .claude/ into the PR workspace` ステップ  
これにより、PR がコード自体や `.claude/` を改変できても、Claude Code が読み込む `.claude/` の内容（hook・skill を含む）は常にデフォルトブランチのものになる（secret が無い場合は削除のみでコピーされず、`.claude/` 無しで動く）。  
`.claude/` `.mcp.json` は consumer リポジトリでは git 追跡対象のため、上記の削除がそのまま Claude Code 自身のコミットに「削除」として混入しうる。`Run Claude Code` 直後に `.claude` と `.mcp.json` を別々に `git checkout HEAD -- <パス>` し、HEAD 追跡分を復元する。  
片方が未追跡でも他方を復元できるよう、失敗は無視する（aidd-template 自身は追跡しないため no-op）。 [.github/workflows/claude.yml](workflows/claude.yml) の `Restore tracked .claude/ and .mcp.json after Claude Code` ステップ  
ただし `claude-code-action` がこのステップより前に commit/push を完了させていた場合、既にリモートへ削除が反映されている可能性があり、この復元では防げない。  

`claude-code-action` が使う Claude Code の `settingSources` 既定値は `["user","project","local"]` で、作業ディレクトリ直下に `.claude/` があれば自動で読み込む。追加の入力は不要で、プロジェクト指示は `CLAUDE.md` ではなく `.claude/rules/base.md`（APM 生成）経由でロードされる。`AGENTS.md` は Claude Code がネイティブに読まないため、意図的に依存しない。  

## `.claude` の混同に注意  

同名のディレクトリが3箇所に存在する。  

| パス | 正体 | 本経路での扱い |
| --- | --- | --- |
| `trusted-default-branch/.claude/` | デフォルトブランチのマニフェストから `apm install` が生成したもの | ここから `$GITHUB_WORKSPACE/.claude/` へコピーする |
| `$GITHUB_WORKSPACE/.claude/` | コピー後の実体。`claude-code-action` の `settingSources` (`project`) が読む | 使う |
| ランナーの `~/.claude` | `settingSources` の `user` が見る場所 | ランナーに存在せず実質無効 |

apm CLI・Claude Code CLI・Codex CLI・rtk を同梱した DevContainer イメージ（`.devcontainer/Dockerfile`）は、`verify-devcontainer.yml` が使うが、本経路では**起動しない**。`.claude/` の生成に必要なのは apm CLI のみのため、コンテナのビルドと apt パッケージ群は不要と判断している。  

## hooks  

`.claude/settings.json` の hooks 定義自体はランナー上でも有効になるが、`@claude` は Claude に任意 Bash を許可しないため、実際に発火するのは次のみ。  

| hook | 扱い |
| --- | --- |
| `PostToolUse` → `scan-injection.sh` | 発火する。Issue/PR 本文という untrusted 入力を扱うため価値が高く、`Materialize APM artifacts` で存在と実行権限を検証する |
| `PreToolUse:Bash\|Read` → `block-dangerous-commands.sh` | `Bash` 側は allowedTools に無いため発火しない。`Read` 側は、`Read` が既定で許可される場合に `.env` 等の読み取りで発火しうる。いずれも検証しない |
| `Stop` → `rename-session-title.sh` | `APM_SESSION_TITLE_HOOK_ACTIVE` で抑止。ランナー上で `claude` CLI によるタイトル生成を走らせないため。効かなくても全経路で fail-open するため実害はない |

## skill・agent の露出  

`.claude/` を丸ごと有効化するため、APM 依存が持つ skill・agent（`commit`・`manage-issues`・`git-worktree` など）が、`contents: write` / `issues: write` / `pull-requests: write` を持つランナー上の Claude に露出する。絞り込みは行わない。安全性は起動者の権限ガードと、Claude に任意 Bash を許可しない `allowedTools` の既定値で担保する。  

## 検証とフィードバック  

Claude 自身は検証コマンドを実行しない（`allowedTools` に任意 Bash が無い）。検証は push 後の PR に委ねる。  

Claude GitHub App のトークンで push されたブランチに PR を作ると、`GITHUB_TOKEN` push の再帰防止の対象外なので `verify-devcontainer.yml` の `pull_request` トリガーが発火し、DevContainer の build と起動が検証される。  

CI が落ちた場合は、**PR コメント**に `@claude` と書けば `mcp__github_ci__*` のツールでジョブログを読んで修正できる（PR 文脈でのみ有効。Issue 文脈では利用できない）。この経路には `claude.yml` の `actions: read` 権限が前提になる。  

自動での再依頼は行わない。`@claude` は人間が対話的に指示する軽量な経路として位置づける。  

## セットアップ  

- **Claude GitHub App のインストール**: `github_token` を渡していないため、Claude Code は公式 [Claude GitHub App](https://github.com/apps/claude) として認証。  
  このリポジトリへの App インストールが必要。  
- **`CLAUDE_CODE_OAUTH_TOKEN`**: Actions secret に設定。  
  「Use this template」で作成したリポジトリには Actions secret がコピーされないため、各リポジトリで個別の設定が必要。  
  aidd-template リポジトリ自体では設定済み。  
- **`APM_APP_CLIENT_ID`（Variable） / `APM_APP_PRIVATE_KEY`（Secret）**: `.claude/` の materialize に使う App token の発行に必要。  
  無い場合は該当ステップがスキップされ、プロジェクト指示が適用されない従来動作になる（`@claude` 自体は引き続き動く）。  
  値は APM 用の GitHub App `apm-auth` の Client ID と private key。  
  App のインストール先は、token で**読まれる側**の APM private dependency（現状は `agent-kit` のみ）。`claude.yml` が動くリポジトリへのインストールは不要。  
  `claude.yml` は `repositories: agent-kit` で token の範囲も限定する。別の private dependency を足す場合は、そのリポジトリへ App をインストールし、`repositories` と `check-claude-workflow.sh` の検査も合わせて更新する。  
  App 権限は `claude.yml` が要求する Contents: read / Metadata: read とする。 [.github/workflows/claude.yml](workflows/claude.yml) の `Create GitHub App token for APM dependencies` ステップ  
- **一括設定**: 設定は各 non-archived repository に適用する。  

  ```bash
  while IFS= read -r repo; do
    gh variable set APM_APP_CLIENT_ID --repo "$repo" --body "$APM_APP_CLIENT_ID"
    gh secret set APM_APP_PRIVATE_KEY --repo "$repo" --body "$APM_APP_PRIVATE_KEY"
    gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo "$repo" --body "$CLAUDE_CODE_OAUTH_TOKEN"
  done < <(gh repo list hiroya232 --no-archived --limit 1000 --json nameWithOwner --jq '.[].nameWithOwner')
  ```

- **有効化はマージ後**: `issue_comment` などのイベントが参照するのはデフォルトブランチ上の workflow 定義のみのため、`.github/workflows/claude.yml` を `main` にマージするまでは非機能。  

## 起動時間  

DevContainer のビルドが無くなったため、apm CLI の導入と `apm install` のみで `.claude/` を用意する。所要時間は `workflow_dispatch` による実機検証で計測する（本節は計測後に更新する）。secret が無い場合は該当ステップがスキップされ、約90秒で応答する。  
