# AI issue implementation automation  

Adding the `agent` label to an issue starts `.github/workflows/agent-implement.yml`. The workflow restores the Codex subscription credential from AWS Secrets Manager, runs the implementation phases in the existing DevContainer, and creates or updates `agent/issue-<number>` after the implementation diff is available. Pull requests still require the normal CI and human review; the workflow never merges them.  

## GitHub configuration  

Create an `agent` issue label and install a dedicated GitHub App with repository access set to **All repositories** for the `hiroya232` account. This lets an APM dependency resolve any private repository selected for the App installation; do not hard-code `agent-kit` in the workflow. Grant these repository permissions:

- Contents: Read & Write  
- Issues: Read & Write  
- Pull requests: Read & Write  
- Metadata: Read  

The workflow still creates its write-capable tokens with `repositories: ${{ github.event.repository.name }}`, so issue, branch, and PR updates are limited to the repository that started the run. Its separate read-only DevContainer token uses the App installation's selected repositories, solely for lifecycle commands and APM dependency retrieval.

The publisher creates `agent:needs-attention` when a failed implementation must use a regular PR because Draft PRs are unavailable; this label does not need to exist beforehand.  

Configure these Actions secrets:  

| Name | Value |  
| --- | --- |
| `ISSUE_IMPLEMENTER_APP_ID` | GitHub App ID |
| `ISSUE_IMPLEMENTER_APP_PRIVATE_KEY` | GitHub App private key in PEM format |
| `AGENT_AUTH_AWS_ROLE_ARN` | IAM role assumed through GitHub Actions OIDC |
| `CODEX_AUTH_SECRET_NAME` | Secrets Manager secret name or ARN containing the raw `auth.json` JSON object |
| `CLAUDE_CODE_OAUTH_TOKEN` | Token produced locally by `claude setup-token` |  

Set the Actions variables `AGENT_APM_APP_OWNER=hiroya232`, `AGENT_AWS_REGION` (the Secrets Manager region), and, when PR review notifications should target a different account, `AGENT_MENTION_USER`. Do not store an AWS access key in GitHub.

Personal-account Actions secrets and variables cannot be shared account-wide. Apply the same values to every non-archived repository where this workflow is enabled (run locally after exporting the values; do not commit them):

```bash
while IFS= read -r repo; do
  gh secret set ISSUE_IMPLEMENTER_APP_ID --repo "$repo" --body "$ISSUE_IMPLEMENTER_APP_ID"
  gh secret set ISSUE_IMPLEMENTER_APP_PRIVATE_KEY --repo "$repo" --body "$ISSUE_IMPLEMENTER_APP_PRIVATE_KEY"
  gh secret set AGENT_AUTH_AWS_ROLE_ARN --repo "$repo" --body "$AGENT_AUTH_AWS_ROLE_ARN"
  gh secret set CODEX_AUTH_SECRET_NAME --repo "$repo" --body "$CODEX_AUTH_SECRET_NAME"
  gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo "$repo" --body "$CLAUDE_CODE_OAUTH_TOKEN"
  gh variable set AGENT_APM_APP_OWNER --repo "$repo" --body hiroya232
  gh variable set AGENT_AWS_REGION --repo "$repo" --body "$AGENT_AWS_REGION"
done < <(gh repo list hiroya232 --no-archived --limit 1000 --json nameWithOwner --jq '.[].nameWithOwner')
```

Enable the existing Codex GitHub integration for pull-request review separately. Protect `main` with a ruleset that disallows direct pushes, requires a pull request and the `ci / checks` status, disables automatic merge for this automation, and leaves final merge approval to a human.

## AWS configuration

Create a dedicated CI Codex login and store only that `auth.json` as a Secrets Manager secret string. Refresh tokens rotate, so one `auth.json` must be used in one place only; sharing it with a local login can invalidate either session.

```bash
CODEX_HOME="$(mktemp -d)"
export CODEX_HOME
codex login --device-auth
aws secretsmanager put-secret-value --secret-id "$CODEX_AUTH_SECRET_NAME" --secret-string "file://$CODEX_HOME/auth.json"
rm -rf "$CODEX_HOME"
```

The IAM permission policy must allow only `secretsmanager:GetSecretValue` and `secretsmanager:PutSecretValue` on that secret. If the secret uses a customer-managed KMS key, grant only the required operations on that key: `kms:Decrypt`, `kms:Encrypt`, and `kms:GenerateDataKey`.

Configure the role trust policy for GitHub's `token.actions.githubusercontent.com` OIDC provider with audience `sts.amazonaws.com` and subject `repo:hiroya232/*`. Narrow the subject to the intended GitHub environment where one is used. Each target repository needs the same `AGENT_AUTH_AWS_ROLE_ARN`, `CODEX_AUTH_SECRET_NAME`, and `AGENT_AWS_REGION` settings.

The workflow retrieves and updates the secret on the runner because the DevContainer firewall does not allow AWS endpoints. Codex runs under `ci-review` or `ci-implement` permission profiles, which hide `~/.codex/auth.json` and the app-server socket directories and disable network access. The workflow validates JSON before installation and only persists updates where values outside `tokens` and `last_refresh` are unchanged. Its `always()`-guarded read-back runs only after Codex credentials were successfully installed. The concurrency group is repository-local, so it cannot serialize updates to one shared secret across repositories; avoid concurrent runs or use a separate secret per repository. GitHub Actions cannot run cleanup after a forced cancellation or runner loss, so `cancel-in-progress` remains disabled.  

## Rollout checklist for all repositories

Apply the workflow and its companion `.github` files to every target repository's default branch through a normal pull request. Then complete this checklist before applying the `agent` label:

| Scope | Required setting | Verification |
| --- | --- | --- |
| GitHub App | Grant Issues and Pull requests read/write, Contents read/write, and Metadata read-only. The publishing token cannot update GitHub Actions workflow files; submit those changes through a manually reviewed pull request. | Create both an installation token limited to the triggering repository and the APM read-only token. |
| Repository settings | Create the `agent` label; allow the publisher to create `agent:needs-attention` for Draft-unavailable failures; restrict who can apply `agent`; configure branch protection to require PRs and `ci / checks`; keep automatic merge disabled; require CODEOWNERS review for `.github/workflows/**`. | Confirm an untrusted user cannot apply the label and the workflow cannot merge. |  
| Actions secrets | Add `ISSUE_IMPLEMENTER_APP_ID`, `ISSUE_IMPLEMENTER_APP_PRIVATE_KEY`, `AGENT_AUTH_AWS_ROLE_ARN`, `CODEX_AUTH_SECRET_NAME`, and `CLAUDE_CODE_OAUTH_TOKEN` to each repository. | Run `gh secret list --repo OWNER/REPO`. |
| Actions variables | Add `AGENT_APM_APP_OWNER=hiroya232` and `AGENT_AWS_REGION` to each repository. Optionally set `AGENT_MENTION_USER` for PR review notifications. Set the APM owner only when this template is intentionally adapted for different private dependencies. | Run `gh variable list --repo OWNER/REPO`. |
| Codex credential | Store a dedicated CI subscription `auth.json` in the scoped Secrets Manager secret. | Confirm the runner restores it, Codex cannot read it, and permitted token rotation passes write-back validation. |
| Dependency access | The App installation at `AGENT_APM_APP_OWNER` must include every private repository named by `apm.yml`; no repository name is hard-coded in the workflow. | Run the DevContainer lifecycle command with the read-only token. |

## Operation  

The fixed branch name and existing-PR lookup make reruns idempotent. A preflight query reads the live Issue state, so closed Issues stop without a comment. An open Issue whose branch has a merged pull request receives a stop comment and has its `agent` label removed. An open or closed unmerged pull request is updated or reopened; a merged pull request blocks duplicate creation. Claude writes the initial plan, Codex reviews it once, and Claude writes a final plan only when the review requests revision. A plan failure falls back to direct implementation, and an unavailable plan review keeps the initial plan.  

Codex reviews run with read-only access and implementations run with workspace access. Both profiles hide `~/.codex/auth.json` and the app-server socket directories and disable network access. A sandbox preflight runs before planning and stops the workflow if those constraints are unavailable. Once a non-empty `implementation.diff` exists, checks failures do not prevent either implementation review or artifact generation. `gate-results.tsv` retains individual checks and review outcomes; `gate-summary.txt` records the final gate decision. Checks that remain non-zero, review command failures, invalid review output, and `FAIL` verdicts make the runner exit non-zero after artifact generation. A `FAIL` review can trigger one Codex fix, after which checks are regenerated without a confirmation review; that review remains failed. Deadline skips and reviews that modify repository state are recorded as skipped gates. An unexpected uncaught error can still interrupt later phases; a missing or invalid gate summary makes the publisher treat generated work as failed.  

The checks phase runs the script from the trusted default-branch SHA on every invocation. The smoke test accepts `AGENT_RUNNER_SOURCE`, `AGENT_PUBLISH_SOURCE`, and `AGENT_WORKFLOW_SOURCE` to inspect a candidate from a trusted-copy driver (agent-kit) or directly from the working-tree driver (aidd-template). A failed check can trigger Codex check-fix attempts, with a maximum of three attempts across the run. The final exit code is retained in `checks-status.txt`; a deadline skip is recorded as `SKIPPED` rather than passed. If checks remain failed, the branch is pushed and a Draft pull request is created or updated, with failure reasons in its comment and implementation commit message. The implementation diff is regenerated after each fix round.  

After the implementation and review phases, Claude writes the pull request description from the trusted default branch's `PULL_REQUEST_TEMPLATE.md` and separates unresolved non-blocking findings into review notes. Claude then invokes the `/commit` skill with review and push disabled and only Git staging and commit operations allowed. If the description or commit phase is skipped or fails, the publisher uses its safe fallback. The publisher uses the commit type and issue title for `<type>: <Issue title> (#N)`, neutralizes closing keywords supplied by generated text, appends `Closes #N` under `## 関連`, and posts one mention notification containing checks, skipped phases/reviews, test changes, and configuration changes. Successful runs do not comment on the Issue; failures before an implementation diff post an Issue comment and stop. If Codex produces no diff relative to the trusted default, the run posts a stop comment and does not push or create a pull request.  

The publisher uses a valid `gate-summary.txt` in preference to `AGENT_RESULT`, so a later diagnostics-upload failure alone cannot suppress publication of generated work. The workflow integration should pass the implementation step's `steps.run-agent.outcome` as `AGENT_RESULT`; the checked-in workflow currently passes `job.status`, and that wiring requires a separate workflow-authorized change.  

Failed implementations are published as Draft PRs, including converting existing Ready PRs back to Draft. When GitHub explicitly reports that Draft PRs are unsupported, the publisher creates or updates a regular PR and adds `agent:needs-attention`. Successful implementations become Ready and have that label removed. Gate results are appended deterministically to the PR body and retained when generated text is truncated. Failed publication outcomes remain non-zero; publishing failed work does not make the job successful.  

### Failure behavior  

| Phase | Failure or timeout behavior |
| --- | --- |
| Issue preflight, planning, or implementation | Stop without a pull request and comment on the Issue when diagnostics are available. Claude planning falls back to `計画なし。Issue から直接実装`. |
| Empty implementation diff | Stop without publishing and record `stopped.md`. |
| Checks | Retry with Codex up to three times; final non-zero checks publish a Draft PR and report failure on the PR. A deadline skip is recorded as `SKIPPED`. |  
| Implementation review | Run both reviewers despite gate failures. Command failures, invalid output, and `FAIL` verdicts publish a Draft PR with failure reasons; legitimate skipped reviews remain visible in the body. |  
| PR body or commit | Record the skipped phase or fallback warning and let the publisher use its safe fallback. Missing final gate results publish as failed work. |  
| Failure after a non-empty implementation diff | Push the branch, create or update a Draft PR (regular PR plus `agent:needs-attention` when unsupported), record reasons in the commit, and comment on the PR rather than the Issue. Return non-zero. |  
| Merged PR branch or generated GitHub Actions workflow changes | Safety stop: comment on the Issue and do not push, regardless of implementation diff or gate outcomes. |  
| Publisher failure before a PR number is established | Report branch-validation, commit, push, or PR-creation errors on the Issue and return non-zero. |  
| Publisher failure after a PR number is established | Report Draft/Ready or label-operation errors on the PR and return non-zero. Review-comment delivery failure is logged as a warning. |  

Only users trusted to start code generation should be allowed to apply the `agent` label. Issue text is treated as untrusted requirements data in every agent prompt. The short-lived GitHub App token is passed only to the DevContainer lifecycle commands through `--remote-env` for APM installation and GitHub Meta API lookup; it is not passed to the AI execution command or written to a file. AWS credentials are kept on the runner. Claude receives its OAuth token only on Claude subprocesses, with direct reads and `git diff --no-index` access to the Codex credential path denied. Codex receives its subscription credential from the normal home directory but its permission profiles make that path inaccessible to agent commands.  
