# Issue の AI 自動実装  

## 概要  

Issue に `agent` ラベルを付けると workflow が起動します。DevContainer 内で Claude と Codex が計画、実装、レビュー、チェックを行い、`agent/issue-<N>` の PR を作成または更新します。マージは自動化しません。固定ブランチ名と既存 PR の検索により再実行は冪等です。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (3-5, 19, 56-69, 179-205) [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (95-110)  

## 全体フロー  

run は次の 5 フェーズで構成されます。フェーズ名は下の図の枠名と各節の見出しに対応します。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (18-298)  

| フェーズ | ジョブ | ステップ | 内容 |
| --- | --- | --- | --- |
| Issue 状態確認 | `preflight` | `Stop completed or duplicate issue runs` | クローズ済み Issue やマージ済み PR を検知して停止する。 |
| 実行環境の準備 | `implement` | `Create GitHub App installation token` 〜 `Prepare the idempotent issue branch` | 資格情報を復元し、DevContainer を起動して `agent/issue-<N>` を準備する。 |
| AI 実装 | `implement` | `Plan, implement, and review` | 計画、実装、checks、レビュー、PR 本文とコミットの生成を行う。[AI 実装フェーズの詳細](#ai-実装フェーズの詳細) を参照。 |
| 結果の公開 | `implement` | `Upload agent diagnostics` 〜 `Publish results with the GitHub App` | PR を作成または更新し、停止・失敗を通知する。[結果の公開](#結果の公開) を参照。 |
| Codex 認証情報の書き戻し | `implement` | `Read updated Codex credentials` 〜 `Persist updated Codex credentials` | rotate された `auth.json` を検証して保存する。[AWS 設定](#aws-設定) を参照。 |

```mermaid
flowchart TD
  label([Issue に agent ラベルを付与]) --> guard

  subgraph S1[Issue 状態確認]
    guard{Issue と既存 PR}
  end
  guard -->|クローズ済み| closed([停止])
  guard -->|マージ済み PR あり| merged([停止コメント・ラベル除去])
  guard -->|続行| setup

  subgraph S2[実行環境の準備]
    setup[資格情報復元・DevContainer 起動・ブランチ準備]
  end
  setup --> sandbox

  subgraph S3[AI 実装]
    sandbox[サンドボックス検証] --> plan[計画作成]
    plan --> planreview[計画レビュー]
    planreview -->|REVISE| finalplan[計画修正]
    planreview -->|PASS・スキップ| impl[実装]
    finalplan --> impl
    impl -->|差分あり| checks[チェックと修正]
    checks --> claudereview[Claude 実装レビュー]
    claudereview --> codexreview[Codex 実装レビュー]
    codexreview --> prbody[PR 本文生成]
    prbody --> commit[コミット]
  end
  S3 -->|停止・失敗・差分なし| issuecomment
  commit --> recheck

  subgraph S4[結果の公開]
    issuecomment[Issue に停止・失敗コメント]
    recheck{マージ済み PR の再確認} -->|マージ済み| issuecomment
    recheck -->|未マージ| wfcheck{生成ワークフローの検知}
    wfcheck -->|検出| issuecomment
    wfcheck -->|検出なし| pr[プッシュ・PR 作成または更新・PR コメント]
  end
  issuecomment --> writeback
  pr --> writeback

  subgraph S5[Codex 認証情報の書き戻し]
    writeback[auth.json の検証と保存]
  end
```

## ジョブとステップ構成  

| ジョブ | 制限時間 | 役割 |
| --- | ---: | --- |
| `preflight` | 5 分 | `proceed` 出力を作り、Issue と既存 PR を確認する。 |
| `implement` | 240 分 | 資格情報を復元し、AI 実装を実行して結果を公開する。 |

`implement` の実行環境の準備では、token 作成、checkout、trusted scripts の staging、OIDC、Codex 認証復元、DevContainer 起動、ブランチ準備の順に実行します。OIDC claim 表示、Dev Container CLI の導入、user namespace の有効化も DevContainer 起動前に行います。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (80-205)  

| token | 権限 | 用途 |
| --- | --- | --- |
| `preflight-token` | `issues: write`、`pull-requests: read` | Issue 状態確認と停止コメント。 |
| `app-token` | `contents/issues/pull-requests: write` | ブランチ準備、publisher のフォールバック。 |
| `apm-token` | `contents: read`、`metadata: read` | APM 依存解決。repository は無指定。 |
| `publisher-app-token` | `contents/issues/pull-requests: write` | 公開処理。作成失敗は継続する。 |

`workflows: write` は与えません。`app-token` と `publisher-app-token` を作る action は固定 SHA を参照します。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (80-92, 229-243)  

## AI 実装フェーズの詳細  

AI 実装は runner の次のサブフェーズで構成されます。サブフェーズ名は図のノード名と一致します。記録名は `skipped-phases.md` と `failure.md` に出力されるフェーズ名です。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (113-116, 371, 423, 555, 642, 785-929)  

| サブフェーズ | 記録名 | 担当 | 主な成果物 | 失敗時 |
| --- | --- | --- | --- | --- |
| サンドボックス検証 | `Codex sandbox preflight` | Codex | sandbox 検証ログ | 実装を開始しない。 |
| 計画作成 | `Claude implementation planning` | Claude | `plan.md` | Issue から直接実装する計画へフォールバックする。 |
| 計画レビュー | `Codex plan review` | Codex | `plan-review.json` | 利用不能なら初期計画を使う。 |
| 計画修正 | `Claude final planning` | Claude | `final-plan.md` | `REVISE` のときだけ実行する。 |
| 実装 | `Codex implementation` | Codex | `implementation.diff` | 差分確定前の失敗は停止する。 |
| チェックと修正 | `lint, test, and build checks`、`Codex check fix (attempt N)` | checks / Codex | `checks-status.txt` | check fix は run 全体で最大 3 回。 |
| Claude 実装レビュー | `Claude implementation review`、`Codex fix for Claude review findings` | Claude / Codex | `claude-review.md` | `FAIL` なら Codex 修正を試みる。 |
| Codex 実装レビュー | `Codex implementation review`、`Codex fix for Codex review findings` | Codex | `codex-review.md` | `FAIL` なら Codex 修正を試みる。 |
| PR 本文生成 | `Claude pull request description` | Claude | `pr-body.md` | publisher が本文をフォールバックする。 |
| コミット | `Claude commit` | Claude | `commit.md` | publisher がコミットをフォールバックする。 |

レビュー後の checks 再実行は、Codex 修正で作業ツリーが変わったときだけ行います。checks が失敗していても Claude、Codex の各 1 回のレビューを実行し、再レビューはしません。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`review_and_fix`, 554-682, 785-929)  

Claude は 1200 秒、Codex は 1800 秒、checks は 900 秒、run 全体は 12600 秒が既定です。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (20-25)  

| 成果物 | 消費者 |
| --- | --- |
| `implementation.diff` | checks、レビュー、PR 本文生成。 |
| `checks-status.txt`、`checks-fix-attempts.txt`、`skipped-phases.md` | publisher の PR コメント。 |
| `claude-review.md`、`codex-review.md` | publisher の PR コメント（`Review skipped:` 行のみ参照）。 |
| `pr-body.md` | publisher の PR 本文。 |
| `stopped.md`、`failure.md` | publisher の Issue コメント。 |

## 結果の公開  

publisher は `AGENT_RESULT != success` のとき、または `stopped.md` があるときは Issue にコメントして停止します。checks や Claude/Codex レビューの結果によって公開可否が変わることはなく、失敗・スキップした場合も PR コメントで通知するだけで通常どおり公開されます。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (66-84)  

1. `AGENT_RESULT != success` のとき、または `stopped.md` があるときは Issue にコメントして停止する。  
2. マージ済み PR を再検知したときは Issue にコメントして停止する（コミット・push なし）。  
3. PR タイトル・本文を生成する。  
4. 生成された `.github/workflows` の変更を検知したときは Issue にコメントして停止する（コミット・push なし）。  
5. コミット、`--force-with-lease` push、PR の作成または reopen と更新を行う。  
6. checks 結果・省略フェーズ・レビュー結果・テストファイル変更・設定ファイル変更をまとめた PR コメントを投稿する。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (95-110, 460-543)  

PR タイトルは `<type>: <Issue タイトル> (#N)` です。本文の `## 要確認項目` は PR コメントへ移し、closing keyword を無効化して `## 関連` に `Closes #N` を追加します。生成本文が上限を超えたときも `## 関連` は温存されます。診断文字列のバッククォートは剥がし、inline code 化して他の Issue を閉じないようにします。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (`render_pr_title`, 276-285; `compose_agent_body`, 116-252; `render_pr_body`, 420-452)  

checks 失敗やレビュー `FAIL`・スキップは PR 本文ではなく PR コメントの `@AGENT_MENTION_USER 要確認項目` にまとめて通知します。成功時は Issue にコメントしません。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (`render_review_comment`, 287-417)  

publisher の `on_error` はフェーズやブランチ・PR の確定状況にかかわらず、常に Issue にコメントします。PR コメント投稿自体の失敗は警告だけです。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (`on_error`, 18-33)  

## 失敗・スキップ時の挙動  

| 状況 | 挙動 |
| --- | --- |
| diff 確定前の失敗 | `failure.md` を書き、非 0 終了。PR は作らない。 |
| 実装前の時間予算不足 | `stopped.md` を書いて停止する。 |
| deadline 超過・reviewer によるリポジトリ改変 | `skip` を記録する。checks は `SKIPPED` を記録する。 |
| checks 失敗・review `FAIL`・レビュースキップ | PR コメントで通知するだけで、通常どおり公開する（非公開や Draft 化はしない）。 |
| 差分なし | 停止コメントを投稿し、push と PR 作成を行わない。 |
| マージ済み PR・生成 workflow | 安全停止する。コミット・push・PR 作成を行わない。 |

既知の制約として、workflow は `AGENT_RESULT` に `job.status` を渡しており、想定する `steps.run-agent.outcome` ではありません。runner 後の job 内ステップが失敗すると、差分があっても早期停止し得ます。この配線の修正は publisher token ではできず、別のレビュー付き PR が必要です。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (219-253) [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (77-87)  

## セキュリティ設計  

1. **trusted SHA 方式**  
   プロンプト、チェック用スクリプト、PR テンプレートは `git show <TRUSTED_DEFAULT_SHA>:` から読みます。runner と publisher は checkout 直後に `$RUNNER_TEMP` へ退避します。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`render_prompt`, 147-178; 351-354, 885) [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (101-104)  

2. **Codex permission profile と sandbox preflight**  
   `ci-review` は `:read-only`、`ci-implement` は `:workspace` を継承し、`auth.json`、`.env`、IPC、app-server socket を deny して network を無効化します。`~/.codex` 全体を deny しないのは Codex が `packages` から自己再実行するためです。両プロファイルを実装前に probe します。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`codex_permission_args`, 190-204; `probe_codex_sandbox`, 219-269)  

3. **トークン分離**  
   Claude token は開始時に unset し、Claude subprocess にだけ渡します。Claude は Codex 資格情報を読めず、commit は `core.hooksPath=/dev/null` で hook を無効化します。DevContainer に渡るのは APM の読み取り専用 token だけで、書き込み token は runner の GitHub 操作に使います。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (4-7, 181-188, 770-778) [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (149-163, 179-181, 245-253)  

4. **untrusted 入力**  
   プロンプトは Issue、計画、レビュー結果を信頼できない入力として扱います。`<untrusted-*>` を使うテンプレートでは、入力中の閉じタグをエスケープします。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`render_prompt`, 147-178)  

5. **公開側の防御**  
   生成 workflow は push 前に拒否し、publisher token に `workflows: write` を与えず、PR 本文の closing keyword を無効化します。firewall と bwrap 向け `security_opt` は [SECURITY.md](../SECURITY.md) を参照してください。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (202-210, 460-480)  

## テスト構成  

[`scripts/run-agent-implement-smoke.sh`](../scripts/run-agent-implement-smoke.sh) はモデルを呼ばない決定的な smoke test です。関数抽出と stub、Git fixture の振る舞い検査、`grep` と `awk` の構造検証を組み合わせます。Codex sandbox probe は実機で走り、`AGENT_SMOKE_REQUIRE_SANDBOX=1` で SKIP を禁止できます。 [scripts/run-agent-implement-smoke.sh](../scripts/run-agent-implement-smoke.sh) (1-15, 73-110, 781-815)  

```bash
scripts/run-agent-implement-smoke.sh
scripts/run-agent-implement-smoke-as-trusted.sh
```

trusted driver は `git archive HEAD` のコピーから起動し、`AGENT_RUNNER_SOURCE`、`AGENT_PUBLISH_SOURCE`、`AGENT_WORKFLOW_SOURCE`、`AGENT_CHECK_TARGET_ROOT` で検査対象を作業ツリーに向けます。CI は作業ツリー版と trusted 版を直列実行します。 [scripts/run-agent-implement-smoke-as-trusted.sh](../scripts/run-agent-implement-smoke-as-trusted.sh) (6-17) [.github/workflows/ci.yml](workflows/ci.yml) (24-34)  

## セットアップ  

### GitHub 設定  

`agent` ラベルを作成し、専用 GitHub App を `hiroya232` の全リポジトリへインストールします。APM が private dependency を解決できるようにし、workflow に `agent-kit` は固定しません。App に Contents、Issues、Pull requests の read/write と Metadata の read-only を与えます。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (80-92, 137-163)  

| Secrets | 値 |
| --- | --- |
| `ISSUE_IMPLEMENTER_APP_ID` | GitHub App ID |
| `ISSUE_IMPLEMENTER_APP_PRIVATE_KEY` | PEM private key |
| `AGENT_AUTH_AWS_ROLE_ARN` | OIDC IAM role |
| `CODEX_AUTH_SECRET_NAME` | raw `auth.json` の secret 名または ARN |
| `CLAUDE_CODE_OAUTH_TOKEN` | `claude setup-token` の token |

| Variables | 値 |
| --- | --- |
| `AGENT_AWS_REGION` | Secrets Manager のリージョン |
| `AGENT_AWS_AUDIENCE` | 任意の OIDC audience。未設定時は `sts.amazonaws.com`。 |
| `AGENT_APM_APP_OWNER` | 任意の APM 所有者。未設定時は `hiroya232`。 |
| `AGENT_MENTION_USER` | 任意の PR コメント宛先。 |

AWS access key は保存しません。設定は各 non-archived repository に適用します。  

```bash
while IFS= read -r repo; do
  gh secret set ISSUE_IMPLEMENTER_APP_ID --repo "$repo" --body "$ISSUE_IMPLEMENTER_APP_ID"
  gh secret set ISSUE_IMPLEMENTER_APP_PRIVATE_KEY --repo "$repo" --body "$ISSUE_IMPLEMENTER_APP_PRIVATE_KEY"
  gh secret set AGENT_AUTH_AWS_ROLE_ARN --repo "$repo" --body "$AGENT_AUTH_AWS_ROLE_ARN"
  gh secret set CODEX_AUTH_SECRET_NAME --repo "$repo" --body "$CODEX_AUTH_SECRET_NAME"
  gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo "$repo" --body "$CLAUDE_CODE_OAUTH_TOKEN"
  gh variable set AGENT_AWS_REGION --repo "$repo" --body "$AGENT_AWS_REGION"
done < <(gh repo list hiroya232 --no-archived --limit 1000 --json nameWithOwner --jq '.[].nameWithOwner')
```

Codex GitHub integration の PR review を有効にし、`main` では direct push を禁止、PR と `ci / checks` を必須、自動マージを無効にします。リポジトリ設定でこれらを構成します。  

### AWS 設定  

専用 CI Codex login の `auth.json` を Secrets Manager に保存します。refresh token は rotate するためローカル login と共有しません。IAM policy は対象 secret の `secretsmanager:GetSecretValue` と `secretsmanager:PutSecretValue` のみに制限します。customer-managed KMS key では `kms:Decrypt`、`kms:Encrypt`、`kms:GenerateDataKey` のみを許可します。OIDC trust policy は `token.actions.githubusercontent.com`、設定した audience、`repo:hiroya232/*` に制限します。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (77, 117-123)  

資格情報の書き戻しでは tokens のキー集合、`account_id`、access/id token の JWT 形式、refresh token、`last_refresh` を検証します。Concurrency group はリポジトリ単位です。secret を共有する複数リポジトリは直列化されないため、secret を分けるか同時実行を避けます。`cancel-in-progress` は無効です。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (13-15, 255-298)  

### ロールアウトチェックリスト  

| 範囲 | 必須設定 | 確認方法 |
| --- | --- | --- |
| GitHub App | 必要な read/write 権限。workflow の自動公開は不可。 | 起動元限定 token と APM 読み取り token を作成できる。 |
| Repository settings | `agent` 付与者、PR、`ci / checks`、CODEOWNERS を制限する。 | workflow が自動マージできない。 |
| Actions secrets / variables | 上記の値を各リポジトリへ設定する。 | `gh secret list` と `gh variable list` を実行する。 |
| Codex credential | 専用 CI `auth.json` を scoped secret に保存する。 | runner が復元し、許可された rotation だけを書き戻せる。 |
| Dependency access | App installation に `apm.yml` の全 private repository を含める。 | DevContainer lifecycle command を実行する。 |
