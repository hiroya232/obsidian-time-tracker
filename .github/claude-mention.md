# `@claude` メンションでの起動  

## 概要  

Issue または PR のコメント・レビュー・Issue 本文/タイトルへの `@claude` の記述で workflow が起動。 [.github/workflows/claude.yml](workflows/claude.yml) (1-19)  
GitHub-hosted runner 上で `anthropics/claude-code-action` を直接実行。 [.github/workflows/claude.yml](workflows/claude.yml) (20-37)  

## トリガー  

| イベント | 条件 | `@claude` の記述位置 |
| --- | --- | --- |
| `issue_comment` | `created` | コメント本文 |
| `pull_request_review_comment` | `created` | コメント本文 |
| `pull_request_review` | `submitted` | レビュー本文 |
| `issues` | `opened`、`assigned` | Issue 本文またはタイトル |

`issues` イベントは `opened` と `assigned` の両方で `@claude` を判定するため、本文またはタイトルに既に `@claude` を含む Issue は、担当者の再アサインのたびに同じ内容で再起動。 [.github/workflows/claude.yml](workflows/claude.yml) (8-9, 19)  

## 制約  

MVP のため公式の手動セットアップ手順どおりに導入。  
制約は次のとおり。  

- **DevContainer 非対応**: steps は checkout と action 呼び出しの2つのみで、DevContainer を起動するステップは無し。 [.github/workflows/claude.yml](workflows/claude.yml) (27-37)  
- **skill・settings 利用不可**: APM を実行するステップも無いため `.claude/` は生成されない。 [.github/workflows/claude.yml](workflows/claude.yml) (27-37)  
- **プロジェクト指示は不適用**: 渡している入力は `claude_code_oauth_token` のみで、Claude Code は既定どおり `CLAUDE.md` を探す。  
  このリポジトリには `AGENTS.md` しかコミットされておらず `CLAUDE.md` は存在しない。 [.github/workflows/claude.yml](workflows/claude.yml) (36-37)  

## セットアップ  

- **Claude GitHub App のインストール**: `github_token` を渡していないため、Claude Code は公式 [Claude GitHub App](https://github.com/apps/claude) として認証。  
  このリポジトリへの App インストールが必要。 [.github/workflows/claude.yml](workflows/claude.yml) (33-37)  
- **`CLAUDE_CODE_OAUTH_TOKEN`**: Actions secret に設定。  
  「Use this template」で作成したリポジトリには Actions secret がコピーされないため、各リポジトリで個別の設定が必要。  
  aidd-template リポジトリ自体では設定済み。 [.github/agent-automation.md](agent-automation.md) (205)  
- **有効化はマージ後**: `issue_comment` などのイベントが参照するのはデフォルトブランチ上の workflow 定義のみのため、`.github/workflows/claude.yml` を `main` にマージするまでは非機能。  
