# Issue の AI 自動実装  

## 概要  

Issue に `agent` ラベルを付けると workflow が起動します。DevContainer 内で Claude と Codex が計画、実装、レビュー、チェックを行い、`agent/issue-<N>` の PR を作成または更新します。マージは自動化しません。固定ブランチ名と既存 PR の検索により再実行は冪等です。クローズ済み（未マージ）の PR は再利用せず新規作成します。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (3-5, 19, 56-67, 156-162) [.github/scripts/prepare-issue-branch.sh](scripts/prepare-issue-branch.sh) [.github/scripts/commit-and-push.sh](scripts/commit-and-push.sh) (52-66) [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (146-160, 497-533)  

## 全体フロー  

run は次の 6 フェーズで構成されます。フェーズ名は下の図の枠名と各節の見出しに対応します。`implement` ジョブが完了してから `publish` ジョブが動くため、「Codex 認証情報の書き戻し」は「結果の公開」より先に実行されます。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (13-279)  

| フェーズ | ジョブ | ステップ | 内容 |
| --- | --- | --- | --- |
| Issue 状態確認 | `preflight` | `完了済み・重複するIssue実行を停止` | クローズ済み Issue やマージ済み PR を検知して停止する。 |
| 実行環境の準備 | `implement` | `GitHub Appインストールトークンを発行` 〜 `冪等なIssueブランチを準備` | 資格情報を復元し、DevContainer を起動して `agent/issue-<N>` を準備する。 |
| AI 実装 | `implement` | `計画・実装・レビューを実行` | 計画、実装、checks、レビュー、PR 本文とコミットの生成を行う。[AI 実装フェーズの詳細](#ai-実装フェーズの詳細) を参照。 |
| コミットと push | `implement` | `実装結果をコミットしてpush` 〜 `エージェントの診断情報をアップロード` | ブランチを検証してコミット・push し、`.agent-run/` を artifact としてアップロードする。[結果の公開](#結果の公開) を参照。 |
| Codex 認証情報の書き戻し | `implement` | `更新されたCodex認証情報を読み取り` 〜 `更新されたCodex認証情報を永続化` | rotate された `auth.json` を検証して保存する。[AWS 設定](#aws-設定) を参照。 |
| 結果の公開 | `publish` | `GitHub Appで結果を公開` | push 結果と artifact を受け取り、PR を作成または更新し、停止・失敗を通知する。[結果の公開](#結果の公開) を参照。 |

```mermaid
flowchart TD
  label([Issue に agent ラベルを付与]) --> guard

  subgraph S1["Issue 状態確認 (preflight ジョブ)"]
    guard{Issue と既存 PR}
  end
  guard -->|クローズ済み| closed([停止])
  guard -->|マージ済み PR あり| merged([停止コメント・ラベル除去])
  guard -->|続行| setup

  subgraph S2["実行環境の準備 (implement ジョブ)"]
    setup[資格情報復元・DevContainer 起動・ブランチ準備]
  end
  setup --> sandbox

  subgraph S3["AI 実装 (implement ジョブ)"]
    sandbox[サンドボックス検証] --> plan[計画作成]
    plan --> planreview[計画レビュー]
    planreview -->|REVISE| finalplan[計画修正]
    planreview -->|PASS・スキップ| impl[実装]
    finalplan --> impl
    impl -->|差分あり| checks[チェックと修正]
    checks --> claudereview[Claude 実装レビュー]
    claudereview -->|指摘を修正| clauderereview[Claude 再レビュー]
    claudereview -->|PASS・skip| codexreview[Codex 実装レビュー]
    clauderereview --> codexreview
    codexreview -->|指摘を修正| codexrereview[Codex 再レビュー]
    codexreview -->|PASS・skip| simplifypreflight[/simplify 権限 preflight]
    codexrereview --> simplifypreflight
    simplifypreflight -->|skip| prbody[PR 本文生成]
    simplifypreflight -->|pass| simplify[Claude /simplify]
    simplify -->|変更なし・破棄| prbody
    simplify -->|変更あり| simplifychecks[checks]
    simplifychecks -->|失敗| prbody
    simplifychecks -->|成功| finalreview[Codex 最終レビュー]
    finalreview -->|PASS| prbody
    finalreview -->|指摘・検証不能| prbody
    prbody --> commit[コミット]
    commit --> gateeval[ゲート結果評価]
  end
  gateeval --> pushgate

  subgraph S4["コミットと push (implement ジョブ)"]
    pushgate{生成ワークフローの検知・マージ済み PR 再確認} -->|検出・マージ済み| skippush[コミット・push なしで終了]
    pushgate -->|問題なし| push[コミット・force-with-lease push]
  end
  S3 -->|停止・失敗・差分なし| rotate
  push --> rotate
  skippush --> rotate

  subgraph S5["Codex 認証情報の書き戻し (implement ジョブ)"]
    rotate[auth.json の検証と保存]
  end
  rotate --> publishgate

  subgraph S6["結果の公開 (publish ジョブ)"]
    publishgate{停止マーカー・push 結果の確認} -->|停止・push 失敗| issuecomment[Issue に停止・失敗コメント]
    publishgate -->|push 済み| recheck{マージ済み PR の再確認}
    recheck -->|マージ済み| issuecomment
    recheck -->|未マージ| gatecheck{ゲート判定}
    gatecheck -->|成功| ready[Ready 化・ラベル除去・PR コメント]
    gatecheck -->|失敗・Draft 対応| draftpr[Draft PR 化・PR コメント]
    gatecheck -->|失敗・Draft 非対応| needsattn[通常 PR・agent:needs-attention 付与・PR コメント]
  end
```

## ジョブとステップ構成  

| ジョブ | 制限時間 | 役割 |
| --- | ---: | --- |
| `preflight` | 5 分 | `proceed` 出力を作り、Issue と既存 PR を確認する。 |
| `implement` | 240 分 | 資格情報を復元し、AI 実装を実行してコミット・push し、Codex 認証情報を書き戻す。 |
| `publish` | 15 分 | `implement` の push 結果と artifact を受け取り、PR を作成または更新する。 |

`implement` の実行環境の準備では、token 作成、checkout、trusted scripts の staging、OIDC、Codex 認証復元、DevContainer 起動、ブランチ準備の順に実行します。  
Dev Container CLI の導入、user namespace の有効化も DevContainer 起動前に行います。  
Codex 認証復元・DevContainer 起動・ブランチ準備の本体は、それぞれ [`codex-auth.sh`](scripts/codex-auth.sh)・[`start-devcontainer.sh`](scripts/start-devcontainer.sh)・[`prepare-issue-branch.sh`](scripts/prepare-issue-branch.sh) に切り出されています。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (83-162)  

| token | ジョブ | 権限 | 用途 |
| --- | --- | --- | --- |
| `preflight-token` | `preflight` | `issues: write`、`pull-requests: read` | Issue 状態確認と停止コメント。 |
| `app-token` | `implement` | `contents/issues/pull-requests: write` | ブランチ準備。 |
| `apm-token` | `implement` | `contents: read`、`metadata: read` | APM 依存解決。repository は無指定。 |
| `push-token` | `implement` | `contents: write`、`issues: read`、`pull-requests: read` | 実装のコミットと push、PR タイトル用の Issue タイトル取得。AI 実装フェーズ完了後に再発行し、ジョブ開始時に発行した `app-token`（1 時間で失効）が実装の長時間実行中に失効するのを避ける。 |
| `publisher-app-token` | `publish` | `contents: read`、`issues/pull-requests: write` | 公開処理。push は `implement` 側で完了済みのため書き込み不要。 |

`workflows: write` は与えません。  
token 作成に使う action はすべて固定 SHA を参照します。  
`app-token`・`push-token`・`publisher-app-token` はジョブや発行タイミングが異なり必要権限も異なるため、YAML アンカーは共有せずそれぞれ独立した `with:` を定義しています。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (21-31, 85-97, 177-190, 242-254)  

## AI 実装フェーズの詳細  

AI 実装は runner の次のサブフェーズで構成されます。  
サブフェーズ名は図のノード名と一致します。  
記録名は `skipped-phases.md` と `failure.md` に出力されるフェーズ名で、Actions のログでは `::group::` によりサブフェーズ単位に折りたためます。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (65-97, 99-116, 120-124, 839-988)  

| サブフェーズ | 記録名 | 担当 | 主な成果物 | 失敗時 |
| --- | --- | --- | --- | --- |
| サンドボックス検証 | `Codex sandbox preflight` | Codex | sandbox 検証ログ | 実装を開始しない。 |
| 計画作成 | `Claude implementation planning` | Claude | `plan.md` | Issue から直接実装する計画へフォールバックする。 |
| 計画レビュー | `Codex plan review` | Codex | `plan-review.json` | モデル非対応なら run を失敗させ、それ以外の利用不能時は初期計画を使う。 |
| 計画修正 | `Claude final planning` | Claude | `final-plan.md` | `REVISE` のときだけ実行する。 |
| 実装 | `Codex implementation` | Codex | `implementation.diff` | 差分確定前の失敗は停止する。 |
| チェックと修正 | `lint, test, and build checks`、`Codex check fix (attempt N)` | checks / Codex | `checks-status.txt`、`sast-status.txt`、gate `checks` | check fix は run 全体で最大 3 回。使い切っても非 0 のままなら gate `checks` を `fail` のまま残す。 |
| Claude 実装レビュー | `Claude implementation review`、`Codex fix for Claude review findings`、`Claude implementation re-review` | Claude / Codex | `claude-review.md`、`claude-rereview.md`、`claude-fix.diff`、gate `claude-review` | `FAIL` なら Codex 修正後の checks を実行し、同じレビュアーが 1 回だけ再レビューする。 |
| Codex 実装レビュー | `Codex implementation review`、`Codex fix for Codex review findings`、`Codex implementation re-review` | Codex | `codex-review.md`、`codex-rereview.md`、`codex-fix.diff`、gate `codex-review` | `FAIL` なら Codex 修正後の checks を実行し、同じレビュアーが 1 回だけ再レビューする。 |
| 整理の権限検証と適用 | `Claude /simplify` | Claude | `simplify-preflight.md`、`simplify.md`、`simplify.diff`、`simplify-status.tsv` | preflight が成功した場合だけ `/simplify` を 1 回実行する。 |
| 整理後 checks と最終レビュー | `Codex /simplify final review` | checks / Codex | `simplify-checks.md`、`simplify-review.md` | checks または最終レビューが失敗した場合は整理差分を破棄する。 |
| PR 本文生成 | `Claude pull request description` | Claude | `pr-body.md` | publisher が本文をフォールバックする。 |
| コミット | `Claude commit` | Claude | `commit.md` | publisher がコミットをフォールバックする。 |
| ゲート結果評価 | `evaluating gate results` | runner | `gate-summary.txt` | gate に `fail` が 1 件でもあれば runner は非 0 終了する。 |

checks が失敗していても Claude、Codex の実装レビューはそれぞれ 1 回実行され、成果物は生成されます。  
レビュー指摘を Codex が修正して作業ツリーが変わった場合は、checks の後に同じレビュアーが 1 回だけ再レビューします。  
再レビューは初回指摘の解消と修正による退行だけを判定し、結果を同じ review gate に反映します。  
deadline、修正失敗、または変更なしの場合は再レビューを `skip` として別成果物に記録します。  
`/simplify` は再レビューまで完了した後に 1 回だけ実行し、変更がある場合だけ checks と Codex 最終レビューを実行します。  
整理後の checks または最終レビューが失敗した場合は整理差分を破棄し、整理前の実装と checks 状態を維持します。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`review_and_fix`, `run_simplify`, `discard_simplify`)  

各サブフェーズの gate 結果は `gate-results.tsv`（`gate\toutcome\tdetail\treason` の TSV、gate ごとに最新の行だけを残す）に記録され、run の最後に `gate-summary.txt`（1 行目が `gate_failed=true|false`、以降に `gate-results.tsv` の内容）としてまとめられます。gate 名は `checks`、`claude-review`、`codex-review` の 3 つです。`fail` が 1 件でもあれば `gate_failed=true` となり、runner 自体が非 0 終了します。`skip` と、レビュー指摘（`FAIL` 判定）が残っただけの `findings` は `gate_failed` に影響しません。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`record_gate_result`, 124-137; `write_gate_summary`, 139-150; 982)  

Claude は 1200 秒、Codex は 1800 秒、checks は 900 秒、run 全体は 12600 秒が既定です。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (20-23)  

| 成果物 | 消費者 |
| --- | --- |
| `implementation.diff` | checks、レビュー、PR 本文生成。 |
| `checks-status.txt`、`checks-fix-attempts.txt`、`sast-status.txt`、`skipped-phases.md` | publisher の PR コメントと SAST 実行結果。 |
| `claude-review.md`、`codex-review.md`、`*-rereview.md`、`*-fix.diff` | publisher の PR コメントとレビュー指摘の再検証。 |
| `simplify-preflight.md`、`simplify-guard.log`、`simplify.md`、`simplify.diff`、`simplify-review.md`、`simplify-checks.md`、`simplify-status.tsv`、`implementation.pre-simplify.diff` | `/simplify` の適用・破棄を追跡し、publisher の PR コメントに結果を出す。 |
| `gate-results.tsv`、`gate-summary.txt` | publisher の公開可否判定（後続ステップの失敗より優先）、PR 本文の `## 実行結果`、失敗時の PR コメントと commit トレーラー。 |
| `model-usage.tsv` | 診断用の工程・CLI・モデル・effort の記録（呼び出し前に追記し、失敗した呼び出しも含む）。 |
| `pr-body.md` | publisher の PR 本文。 |
| `stopped.md`、`failure.md` | publisher の Issue コメント。 |

## モデルと reasoning effort  

全工程のモデルと effort は [agent-implement.sh](scripts/agent-implement.sh) (29-41) 冒頭の変数ブロックに集約します。  
工程ごとの設定変更は、このブロックの該当変数だけで行います。  
Claude はフルモデル名を `--model`、effort を `--effort` で指定し、Codex は `-c` で `model` と `model_reasoning_effort` を指定します。  

| 工程 | CLI | モデル | effort |
| --- | --- | --- | --- |
| 計画・最終計画 | `claude` | `claude-opus-5-5` | `high` |
| 実装後レビュー | `claude` | `claude-opus-5-5` | `high` |
| PR 本文・コミット | `claude` | `claude-sonnet-5` | `medium` |
| プランレビュー | `codex exec` | `gpt-5.6-terra` | `high` |
| 実装・check fix・レビュー指摘の修正 | `codex exec` | `gpt-5.6-terra` | `high` |
| 実装後レビュー | `codex exec` | `gpt-5.6-terra` | `high` |

- CLI の既定値に依存せず、工程ごとの選択と Codex 起動ヘッダーの effort を明確にするため、両方を明示します。  
- 計画の詳細化と Claude レビューには Opus / `high`、利用枠と作業品質のバランスを取る Codex 工程には `gpt-5.6-terra` / `high` を使います。  
- PR 本文・コミットは Issue、計画、diff、レビュー、修正内容の要約を担うため、Sonnet / `medium` を使います。  
- Claude 1200 秒・Codex 1800 秒のフェーズ上限内で実行する設計とし、`xhigh`・`max` は既定にしません。  
- モデルの廃止・移行時にも呼び出し箇所を個別修正せずに済むよう、設定を一元化します。  

Codex のモデル非対応エラーを検出した場合は、別モデルへのフォールバックや修正の再試行をせず、モデル名を失敗理由に含めて run を非 0 終了させます。  
判定と失敗記録は [agent-implement.sh](scripts/agent-implement.sh) (`is_codex_model_error`、`fail_run_for_model_error`, 132-166) が行い、理由を `failure.md` に残します。  
`is_codex_model_error` は 4096 バイトを超えるログを判定対象から除外します。Codex は失敗時に Issue・計画・レビューなど信頼できないプロンプト全文を stderr に書き出すことがあり、そこに偶然「unsupported model」等の語句が含まれていても誤検出しないようにするためです。  
各呼び出し前に `.agent-run/model-usage.tsv` へ `phase\tcli\tmodel\teffort` の順で追記し、試行した設定を artifact に残します。  
この記録は成功を意味せず、結果は既存のログと gate 記録で確認します。 [agent-implement.sh](scripts/agent-implement.sh) (`record_model_usage`, 180-183)  

再レビュー、`/simplify`、権限 preflight、Codex 最終レビューは、同じレビュアーの実装後レビュー設定（`claude_review_*` / `codex_review_*`）を使います。  

## 結果の公開  

コミット・push と PR 公開は別ジョブが担当します。`implement` ジョブの `実装結果をコミットしてpush`（[commit-and-push.sh](scripts/commit-and-push.sh)）がブランチ検証・コミット・push を行い、結果を job output `pushed` と `.agent-run/` artifact で `publish` ジョブへ引き継ぎます。`publish` ジョブの `GitHub Appで結果を公開`（[publish-agent-results.sh](scripts/publish-agent-results.sh)）は `implement` ジョブが解決した trusted SHA（job output `trusted_sha`）を checkout し、artifact をダウンロードして PR の作成・更新を行います。デフォルトブランチを再度解決すると、`implement` 実行中にデフォルトブランチが進んだ場合に古い artifact の内容と新しいスクリプトの契約がずれるおそれがあるため、同じ SHA を固定で使います。両スクリプトは共通ヘルパーを [agent-publish-lib.sh](scripts/agent-publish-lib.sh) から source します。`implementation.diff` が存在する限り、有効な `gate-summary.txt`（1 行目が `gate_failed=false`）を後続ステップの失敗より優先して公開可否（`agent_failed`）を決めるため、後続ステップの失敗だけで生成済みの実装が握りつぶされることはありません。`gate-summary.txt` が欠落・不正なときは失敗として扱います。 [.github/scripts/commit-and-push.sh](scripts/commit-and-push.sh) (35-50) [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (43-64)  

コミットの author・committer は、ローカルでの Claude Code 利用時と同じ帰属表示にするため、固定値 `hiroya232 <42272538+hiroya232@users.noreply.github.com>` を使います。  
リポジトリ変数 `vars` は使いません。  
ブランチ準備時の rebase にも同じ committer を使い、公開前の amend では `--reset-author` で author も揃えます。  
[prepare-issue-branch.sh](scripts/prepare-issue-branch.sh) (13-14)、[commit-and-push.sh](scripts/commit-and-push.sh) (95-96, 124-151) を参照してください。  

実装差分を作る Codex は常に `Co-Authored-By: Codex <noreply@openai.com>` に記録し、Claude がコミットを作成した場合は `Co-Authored-By: Claude <noreply@anthropic.com>` と `Closes: #<Issue 番号>` も付けます。  
機械生成コミットは `Generated-By: agent-implement` trailer で識別できます。  
これらはメッセージ末尾の連続した trailer ブロックに置き、gate 失敗理由はその手前に配置して Git から解析できる状態を保ちます。  
[claude-commit.md](agent-prompts/claude-commit.md) (7-12)、[agent-publish-lib.sh](scripts/agent-publish-lib.sh) (97-184) を参照してください。  

`verify_commit_phase` は固定 author・committer と必須 trailer を検証します。  
不一致の場合は Claude のコミットを soft reset して差分を残し、Codex の帰属と機械生成 trailer を持つフォールバックコミットを作成します。  
[agent-implement.sh](scripts/agent-implement.sh) (`verify_commit_phase`, 754) を参照してください。  

`commit-and-push.sh`（`implement` ジョブ）:  

1. `AGENT_RESULT != success`（直前の `run-agent` ステップの outcome）かつ `implementation.diff` がないとき、または `stopped.md` があるときは、コメントを投稿せず `pushed=false` で終了する（コメントは `publish` 側が担当する）。  
2. ブランチと既存 PR を検証し、マージ済み PR を検知したときは `stopped.md` を書いて `pushed=false` で終了する（コミット・push なし）。  
3. PR タイトルを生成して `.agent-run/pr-title.txt` に書く。  
4. 生成された `.github/workflows` の変更を検知したときも `stopped.md` を書いて `pushed=false` で終了する（コミット・push なし）。  
5. コミット、`--force-with-lease` push を行う。`agent_failed` のときはコミット本文に失敗理由トレーラーを追記する。成功時は `pushed=true`、失敗時は `.agent-run/push-failure.md` を書いて `pushed=false` を `$GITHUB_OUTPUT` に書く。 [.github/scripts/commit-and-push.sh](scripts/commit-and-push.sh) (35-45, 52-70, 72-92, 94-154)  

`publish-agent-results.sh`（`publish` ジョブ）:  

1. `stopped.md` があるときは、その内容（停止理由）をそのまま Issue にコメントして停止する。`implement` ジョブ側の `stop_run` が意図的な停止として書いたものであり、失敗判定より先に評価する。  
2. `stopped.md` がなく、`AGENT_PUSHED != true`（`implement` ジョブの job output）かつ `implementation.diff` がないときは、原因不明の失敗として Issue にコメントして停止する。push 自体は成功していても artifact のダウンロードに失敗して診断ファイルが欠けているだけの場合はこの分岐に入らない。  
3. `gate-summary.txt` を読み、`agent_failed` を決定する。  
4. `AGENT_PUSHED != true` のときは `.agent-run/push-failure.md`（なければ生成）を Issue にコメントして終了する。  
5. 既存 PR を再検索し、push 後にマージされていたときは Issue にコメントして停止する。  
6. `pr-title.txt` から PR タイトルを読み、本文末尾に gate 結果（`## 実行結果`）を追記し、`## 関連` とともに温存する。  
7. PR を作成または更新する。既存 PR がクローズ済み（未マージ）のときは再利用せず新規作成する。ブランチが残っていると `prepare-issue-branch.sh` がそのコミットを引き継ぐため、実装を破棄する場合は PR のクローズに加えてブランチも削除する。`agent_failed` のときは Draft PR として公開し、既存の Ready PR は Draft に戻す。Draft PR が使えないと判明したときは通常の PR を作成・更新して `agent:needs-attention` を付与する。`agent_failed` でなければ Ready 化し、`agent:needs-attention` を除去する。  
8. checks 結果・省略フェーズ・レビュー結果・テストファイル変更・設定ファイル変更をまとめた PR コメントを投稿する。`agent_failed` のときは Draft／通常 PR のどちらで公開したかと失敗理由を先頭に追記する。Issue にはコメントしない。  
9. `agent_failed` のときは publisher 自体も非 0 終了する（PR は公開済みのまま）。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (43-61, 64, 132-160, 497-533, 542-574, 577-578)  

PR タイトルは `commit-and-push.sh` が生成して `pr-title.txt` に書きます。エージェントが `commit` スキルで単一コミットとしてコミット済み（`TRUSTED_DEFAULT_SHA..HEAD` が1コミットのみ）なら、そのコミット件名（`create-pr` スキルと同じ絵文字付き Conventional Commits 形式）をそのまま使います。コミットがまだ無い異常系や、既存の `agent/issue-N` ブランチが再実行で rebase され複数コミットが積まれている場合は、直近のコミット件名がブランチ全体を代表しないため `feat: <Issue タイトル> (#N)` 形式のフォールバックへ回します。本文の `## 要確認項目` は PR コメントへ移し、closing keyword を無効化して `## 関連` に `Closes #N` を追加します。生成本文が上限を超えたときも実行結果と `## 関連` は温存されます。診断文字列のバッククォートは剥がし、inline code 化して他の Issue を閉じないようにします。 [.github/scripts/agent-publish-lib.sh](scripts/agent-publish-lib.sh) (`render_pr_title`, 156-168) [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (`compose_agent_body`, 165-302; `render_pr_body`, 436-472)  

gate の `fail`（checks 失敗、レビューのコマンド失敗・不正出力）は `gate-results.tsv` から決定的に通知します。PR 本文の `## 実行結果` に全 gate の結果を、PR コメントの「失敗理由」に `fail` の gate と理由を出力します。レビュー指摘が残っただけの `FAIL` 判定は gate `findings` として記録し、`fail` とは区別して PR 本文の `## 実行結果` と PR コメントの `@AGENT_MENTION_USER 要確認項目`（「未解消の可能性があるレビュー指摘」）に指摘の要約を出力します。レビューのスキップ、省略フェーズ、テスト・設定ファイルの変更も同じ要確認項目にまとめます。成功時は Issue にコメントしません。 [.github/scripts/agent-publish-lib.sh](scripts/agent-publish-lib.sh) (`render_gate_failure_reasons`, 60-73) [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (`render_gate_results_section`, 66-87; `render_review_comment`, 304-457; 556-570)  

`commit-and-push.sh` の `push_error` は、失敗フェーズと exit code を `.agent-run/push-failure.md` に書くだけで、コメントは投稿しません（コメントは `publish` ジョブが担当します）。`publish-agent-results.sh` の `publish_error` は、PR 番号が確定する前（既存 PR 検索・作成）は Issue に、確定した後（Draft/Ready 切り替え、ラベル操作、レビューコメント投稿）は PR にコメントし、常に元の非 0 終了コードを返します。PR コメント投稿自体の失敗は警告だけです。 [.github/scripts/commit-and-push.sh](scripts/commit-and-push.sh) (`push_error`, 16-31) [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (`publish_error`, 17-39)  

## 失敗・スキップ時の挙動  

| 状況 | 挙動 |
| --- | --- |
| Issue 状態確認の失敗 | `preflight` が Issue にコメントし、`implement` を実行しない。 |
| 計画作成の失敗 | `計画なし。Issue から直接実装` にフォールバックして続行する。 |
| 差分確定前の想定外エラー（サンドボックス検証の失敗など） | `on_error` が `failure.md` を書き、runner は非 0 終了する。publisher が Issue にコメントし、PR は作らない。 |
| Codex のモデル非対応 | 別モデルに切り替えず、拒否されたモデル名を失敗理由に含めて runner を非 0 終了させる。 |
| 実装前の時間予算不足・モデル非対応以外の Codex 実装コマンドの失敗・実装差分が空 | `stop_run` が `stopped.md` を書き、直近フェーズの `current.err` があれば Actions のログへ出力し、runner は終了コード 0 で終わる。publisher は失敗判定より先に `stopped.md` を確認し、その内容を Issue にコメントして公開しない。 |
| checks | 最大 3 回まで Codex 修正を試みる。最終的に非 0 で終わると gate `checks` を `fail` のまま記録する。deadline で checks を実行できない場合だけ `SKIPPED` と記録し、既存の `fail` は維持する。 |
| 実装レビューの判定 | checks が失敗していても Claude・Codex の両レビューを実行する。コマンド失敗・不正出力は gate を `fail` のまま残す。`FAIL` 判定（指摘）は gate `findings` として記録し、`gate_failed` には影響しない。 |
| レビュー修正後の再レビュー | 修正後の checks が成功し時間も足りる場合だけ 1 回実行し、変更なし・修正失敗・deadline では `*-rereview.md` と `skipped-phases.md` に `skip` を記録する。 |
| deadline による実装レビューのスキップ | gate を `skip` と記録する。checks は再実行せず、直前の結果を維持する。 |
| reviewer による作業ツリー・index・履歴の変更 | レビュー前の状態に戻して gate を `skip` と記録し、checks を再実行する。checks が `SKIPPED` になるのは再実行の時間が足りないときだけ。 |
| SAST を実行できない | Semgrep、trusted rules、または base revision が利用不能なら `sast-status.txt` と `skipped-phases.md` に `skip` を記録し、checks gate を失敗させない。 |
| `/simplify` 権限 preflight の不合格 | `/simplify` を適用せず `simplify-status.tsv` に `skipped` を記録する。 |
| `/simplify` 後の checks または最終レビューの失敗 | 整理前の作業ツリーと checks 状態へ復元し、`simplify-status.tsv` に `discarded` と理由を記録する。 |
| PR 本文・コミット | 省略やフォールバック警告を記録し、publisher が安全なフォールバックを使う。`gate-summary.txt` が欠落・不正なときは成果物を失敗として公開する。 |
| 差分確定後の gate 失敗 | ブランチを push し、Draft PR を作成・更新する（Draft 非対応時は通常 PR + `agent:needs-attention`）。失敗理由をコミットと PR コメントに記録し、Issue ではなく PR にコメントする。publisher は非 0 終了する。 |
| レビュー指摘のみ残る（gate `findings`、checks 成功・コマンド失敗や不正出力なし） | 通常 PR として公開する（Draft 化しない）。残った指摘は PR コメントの要確認項目にまとめる。publisher は 0 終了する。 |
| マージ済み PR・生成された GitHub Actions workflow の変更 | 安全停止する。実装差分や gate 結果に関わらず Issue にコメントし、コミット・push を行わない。 |
| PR 番号確定前の publisher 失敗 | ブランチ検証・コミット・push・PR 作成のエラーを Issue に報告し、非 0 終了する。 |
| PR 番号確定後の publisher 失敗 | Draft/Ready 切り替えやラベル操作のエラーを PR に報告し、非 0 終了する。レビューコメント投稿の失敗は警告だけ記録する。 |

## セキュリティ設計  

1. **trusted SHA 方式**  
   プロンプト、チェック用スクリプト、PR テンプレートは `git show <TRUSTED_DEFAULT_SHA>:` から読みます。  
   `implement` ジョブは checkout 直後に `.github/scripts/*.sh`（`agent-publish-lib.sh`・`commit-and-push.sh` を含む）を `$RUNNER_TEMP` へ退避し、それ以降の runner 側 step はこの退避版だけを実行します。エージェントが作業ツリー上のスクリプトを書き換えても、退避済みコピーには影響しません。  
   `publish` ジョブは `implement` ジョブが解決した trusted SHA だけを checkout してエージェントのブランチを一切扱わないため、退避を行わず checkout 済みの `publish-agent-results.sh` をそのまま実行します。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`render_prompt`, 177-209; 844, 912) [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (106, 255-262, 271-278)  

2. **Codex permission profile と sandbox preflight**  
   `ci-review` は `:read-only`、`ci-implement` は `:workspace` を継承し、`auth.json`、`.env`、IPC、app-server socket を deny して network を無効化します。`~/.codex` 全体を deny しないのは Codex が `packages` から自己再実行するためです。両プロファイルを実装前に probe します。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`codex_permission_args`, 220-234; `probe_codex_sandbox`, 249-299)  

3. **トークン分離**  
   Claude token は開始時に unset し、Claude subprocess にだけ渡します。Claude は Codex 資格情報を読めず、commit は `core.hooksPath=/dev/null` で hook を無効化します。DevContainer に渡るのは APM の読み取り専用 token だけで、書き込み token は runner の GitHub 操作に使います。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (4-7, 211-218, 817-825) [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (139-143, 156-162, 211-230)  

4. **untrusted 入力**  
   プロンプトは Issue、計画、レビュー結果を信頼できない入力として扱います。`<untrusted-*>` を使うテンプレートでは、入力中の閉じタグをエスケープします。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`render_prompt`, 177-209)  

5. **公開側の防御**  
   生成 workflow は push 前に拒否し（`implement` ジョブの commit-and-push.sh）、publisher token に `workflows: write` を与えず、PR 本文と gate 失敗トレーラーの closing keyword を無効化します（agent-publish-lib.sh）。firewall と bwrap 向け `security_opt` は [SECURITY.md](../SECURITY.md) を参照してください。 [.github/scripts/commit-and-push.sh](scripts/commit-and-push.sh) (`reject_generated_workflows`, 72-92) [.github/scripts/agent-publish-lib.sh](scripts/agent-publish-lib.sh) (`sanitize_closing_references`, 75-92)  

6. **`/simplify` の書き込み制限**  
   `/simplify` は permissions deny、PreToolUse guard、適用後の作業ツリー検査の 3 層で保護対象への変更を防ぎます。  
   実物の CLI による canary preflight が書き込み制限を確認できない場合は整理を実行しません。 [.github/scripts/agent-implement.sh](scripts/agent-implement.sh) (`simplify_settings_json`, `preflight_simplify_permissions`, `run_simplify`)  

## テスト構成  

[`scripts/run-agent-implement-smoke.sh`](../scripts/run-agent-implement-smoke.sh) はモデルを呼ばない決定的な smoke test です。関数抽出と stub、Git fixture の振る舞い検査、`grep` と `awk` の構造検証を組み合わせます。ジョブ分割の不変条件（checkout 対象・secrets 非露出・concurrency の適用範囲・ステップ順序など）も検証します。Codex sandbox probe は実機で走り、`AGENT_SMOKE_REQUIRE_SANDBOX=1` で SKIP を禁止できます。 [scripts/run-agent-implement-smoke.sh](../scripts/run-agent-implement-smoke.sh) (1-26, 84-121, 790-826)  

```bash
scripts/run-agent-implement-smoke.sh
scripts/run-agent-implement-smoke-as-trusted.sh
```

trusted driver は `git archive HEAD` のコピーから起動し、`AGENT_RUNNER_SOURCE`、`AGENT_PUBLISH_SOURCE`、`AGENT_PUBLISH_LIB_SOURCE`、`AGENT_COMMIT_PUSH_SOURCE`、`AGENT_WORKFLOW_SOURCE`、`AGENT_CHECK_TARGET_ROOT` で検査対象を作業ツリーに向けます。`codex-auth.sh`・`prepare-issue-branch.sh`・`start-devcontainer.sh` は `AGENT_RUNNER_SOURCE` と同じディレクトリから解決するため、専用の環境変数はありません。CI は作業ツリー版と trusted 版を直列実行します。 [scripts/run-agent-implement-smoke-as-trusted.sh](../scripts/run-agent-implement-smoke-as-trusted.sh) (6-19) [scripts/run-agent-implement-smoke.sh](../scripts/run-agent-implement-smoke.sh) (13-26) [.github/workflows/ci.yml](workflows/ci.yml) (24-34)  

## セットアップ  

### GitHub 設定  

`agent` ラベルを作成し、専用 GitHub App を `hiroya232` の全リポジトリへインストールします。APM が private dependency を解決できるようにし、workflow に `agent-kit` は固定しません。App に Contents、Issues、Pull requests の read/write と Metadata の read-only を与えます。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (85-97, 129-137, 177-189, 241-253)  

Draft PR が使えないリポジトリで gate が失敗したときは publisher が `agent:needs-attention` ラベルを作成して付与するため、事前に用意する必要はありません。 [.github/scripts/publish-agent-results.sh](scripts/publish-agent-results.sh) (`manage_needs_attention_label`, 119-128)  

| Secrets | 値 |
| --- | --- |
| `ISSUE_IMPLEMENTER_APP_PRIVATE_KEY` | PEM private key |
| `AGENT_AUTH_AWS_ROLE_ARN` | OIDC IAM role |
| `CODEX_AUTH_SECRET_NAME` | raw `auth.json` の secret 名または ARN |
| `CLAUDE_CODE_OAUTH_TOKEN` | `claude setup-token` の token |

| Variables | 値 |
| --- | --- |
| `ISSUE_IMPLEMENTER_APP_CLIENT_ID` | GitHub App の Client ID（`Iv1.` 始まり。App 設定画面の General から取得） |
| `AGENT_AWS_REGION` | Secrets Manager のリージョン |

AWS access key は保存しません。設定は各 non-archived repository に適用します。  

```bash
while IFS= read -r repo; do
  gh variable set ISSUE_IMPLEMENTER_APP_CLIENT_ID --repo "$repo" --body "$ISSUE_IMPLEMENTER_APP_CLIENT_ID"
  gh secret set ISSUE_IMPLEMENTER_APP_PRIVATE_KEY --repo "$repo" --body "$ISSUE_IMPLEMENTER_APP_PRIVATE_KEY"
  gh secret set AGENT_AUTH_AWS_ROLE_ARN --repo "$repo" --body "$AGENT_AUTH_AWS_ROLE_ARN"
  gh secret set CODEX_AUTH_SECRET_NAME --repo "$repo" --body "$CODEX_AUTH_SECRET_NAME"
  gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo "$repo" --body "$CLAUDE_CODE_OAUTH_TOKEN"
  gh variable set AGENT_AWS_REGION --repo "$repo" --body "$AGENT_AWS_REGION"
done < <(gh repo list hiroya232 --no-archived --limit 1000 --json nameWithOwner --jq '.[].nameWithOwner')
```

Codex GitHub integration の PR review を有効にし、`main` では direct push を禁止、PR と `ci / checks` を必須、自動マージを無効にします。リポジトリ設定でこれらを構成します。  

### AWS 設定  

専用 CI Codex login の `auth.json` を Secrets Manager に保存します。refresh token は rotate するためローカル login と共有しません。IAM policy は対象 secret の `secretsmanager:GetSecretValue` と `secretsmanager:PutSecretValue` のみに制限します。customer-managed KMS key では `kms:Decrypt`、`kms:Encrypt`、`kms:GenerateDataKey` のみを許可します。OIDC trust policy は `token.actions.githubusercontent.com`、設定した audience、`repo:hiroya232/*` に制限します。 [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (78, 114-120)  

資格情報の書き戻しでは tokens のキー集合、`account_id`、access/id token の JWT 形式、refresh token、`last_refresh` を検証します。  
Concurrency group はリポジトリ単位です。  
secret を共有する複数リポジトリは直列化されないため、secret を分けるか同時実行を避けます。  
`cancel-in-progress` は無効です。 [.github/scripts/codex-auth.sh](scripts/codex-auth.sh) (`read-updated`, 26-46) [.github/workflows/agent-implement.yml](workflows/agent-implement.yml) (74-76, 211-230)  

### ロールアウトチェックリスト  

| 範囲 | 必須設定 | 確認方法 |
| --- | --- | --- |
| GitHub App | 必要な read/write 権限。workflow の自動公開は不可。 | 起動元限定 token と APM 読み取り token を作成できる。 |
| Repository settings | `agent` 付与者、PR、`ci / checks`、CODEOWNERS を制限する。`agent:needs-attention` は publisher が作成するため事前作成は不要。 | workflow が自動マージできない。 |
| Actions secrets / variables | 上記の値を各リポジトリへ設定する。 | `gh secret list` と `gh variable list` を実行する。 |
| Codex credential | 専用 CI `auth.json` を scoped secret に保存する。 | runner が復元し、許可された rotation だけを書き戻せる。 |
| Dependency access | App installation に `apm.yml` の全 private repository を含める。 | DevContainer lifecycle command を実行する。 |
