# AI issue implementation automation  

Adding the `agent` label to an issue starts `.github/workflows/agent-implement.yml`. The workflow restores the Codex subscription credential from AWS Secrets Manager, runs every development phase in the existing DevContainer, and creates or updates `agent/issue-<number>` only after both implementation reviews pass, directly or after at most one Codex fix round per failing review, with confirmation from that reviewer. Pull requests still require the normal CI and human review; the workflow never merges them.  

## GitHub configuration  

Create an `agent` issue label and install a dedicated GitHub App with repository access set to **All repositories** for the `hiroya232` account. This lets an APM dependency resolve any private repository selected for the App installation; do not hard-code `agent-kit` in the workflow. Grant these repository permissions:

- Contents: Read & Write  
- Issues: Read & Write  
- Pull requests: Read & Write  
- Workflows: Read & Write, used only by the publishing token so implemented workflow changes can be pushed  
- Metadata: Read  

The workflow still creates its write-capable tokens with `repositories: ${{ github.event.repository.name }}`, so issue, branch, and PR updates are limited to the repository that started the run. Its separate read-only DevContainer token uses the App installation's selected repositories, solely for lifecycle commands and APM dependency retrieval.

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

Store the raw contents of a locally authenticated `~/.codex/auth.json` as a Secrets Manager secret string. The IAM permission policy must allow only `secretsmanager:GetSecretValue` and `secretsmanager:PutSecretValue` on that secret. If the secret uses a customer-managed KMS key, grant only the required operations on that key: `kms:Decrypt`, `kms:Encrypt`, and `kms:GenerateDataKey`.

Configure the role trust policy for GitHub's `token.actions.githubusercontent.com` OIDC provider with audience `sts.amazonaws.com` and subject `repo:hiroya232/*`. Narrow the subject to the intended GitHub environment where one is used. Each target repository needs the same `AGENT_AUTH_AWS_ROLE_ARN`, `CODEX_AUTH_SECRET_NAME`, and `AGENT_AWS_REGION` settings.

The workflow retrieves and updates the secret on the runner because the DevContainer firewall does not allow AWS endpoints. It validates JSON before both installation and write-back, and its `always()`-guarded read-back runs only after Codex credentials were successfully installed. The concurrency group is repository-local, so it cannot serialize updates to one shared secret across repositories; avoid concurrent runs or use a separate secret per repository. GitHub Actions cannot run cleanup after a forced cancellation or runner loss, so `cancel-in-progress` remains disabled.

## Rollout checklist for all repositories

Apply the workflow and its companion `.github` files to every target repository's default branch through a normal pull request. Then complete this checklist before applying the `agent` label:

| Scope | Required setting | Verification |
| --- | --- | --- |
| GitHub App | Grant Workflows read/write, approve the updated permission for the App installation, verify the publishing token has it, then merge the workflow that requests `permission-workflows: write`. The publishing token alone receives this permission. | Create both an installation token limited to the triggering repository and the APM read-only token. |
| Repository settings | Create the `agent` label; restrict who can apply it; configure branch protection to require PRs and `ci / checks`; keep automatic merge disabled; require CODEOWNERS review for `.github/workflows/**`. | Confirm an untrusted user cannot apply the label and the workflow cannot merge. |
| Actions secrets | Add `ISSUE_IMPLEMENTER_APP_ID`, `ISSUE_IMPLEMENTER_APP_PRIVATE_KEY`, `AGENT_AUTH_AWS_ROLE_ARN`, `CODEX_AUTH_SECRET_NAME`, and `CLAUDE_CODE_OAUTH_TOKEN` to each repository. | Run `gh secret list --repo OWNER/REPO`. |
| Actions variables | Add `AGENT_APM_APP_OWNER=hiroya232` and `AGENT_AWS_REGION` to each repository. Optionally set `AGENT_MENTION_USER` for PR review notifications. Set the APM owner only when this template is intentionally adapted for different private dependencies. | Run `gh variable list --repo OWNER/REPO`. |
| Codex credential | Store a locally authenticated subscription `auth.json` in the scoped Secrets Manager secret. | Confirm the runner restores it and the DevContainer can read `/home/node/.codex/auth.json`. |
| Dependency access | The App installation at `AGENT_APM_APP_OWNER` must include every private repository named by `apm.yml`; no repository name is hard-coded in the workflow. | Run the DevContainer lifecycle command with the read-only token. |

## Operation  

The fixed branch name and existing-PR lookup make reruns idempotent. A preflight query reads the live Issue state, so closed Issues stop without a comment. An open Issue whose branch has a merged pull request receives a stop comment and has its `agent` label removed. An open or closed unmerged pull request is updated or reopened; a merged pull request blocks duplicate creation. Each implementation reviewer performs at most one full review; a failing review can trigger at most one Codex fix round for that reviewer. If a review returns `FAIL`, Codex gets workspace-write access to resolve only that review's findings; the workflow then regenerates checks and the diff, and the same reviewer confirms only whether those findings are resolved. A confirmation `FAIL`, an authoritative check failure (including after a fix), an invalid verdict format, an unexpected verdict, or a failed command stops publication and posts the available failure reason. Markdown decoration on a verdict line is normalized and accepted; any other invalid verdict format is recorded with its reason in `failure.md`. The confirmation does not perform a new full review or raise new findings, so authoritative checks gate newly introduced defects.  

The checks phase runs an authoritative path using check scripts from the trusted default-branch SHA and a read-only, network-isolated advisory path using working-tree check scripts. Checks and the implementation diff are regenerated after each Codex fix round; only an authoritative failure stops publication. Check scripts must confine writes to `/tmp` so they can run in the advisory sandbox.  

After confirmation, Claude writes the pull request description from the trusted default branch's `PULL_REQUEST_TEMPLATE.md` and separates unresolved non-blocking findings into review notes. Claude then invokes the `/commit` skill with review and push disabled and only Git staging and commit operations allowed. The trusted runner verifies that the reviewed diff was not changed by this phase. The publisher uses the commit type and issue title for `<type>: <Issue title> (#N)`, neutralizes closing keywords supplied by generated text, appends `Closes #N` under `## 関連`, and posts one mention notification for the review notes. Successful runs do not comment on the issue; failed runs post the available failure reason. If Codex finds no diff relative to the trusted default, the run posts a stop comment and does not push or create a pull request whether or not its report ends in `VERDICT: UNCHANGED`.  

Only users trusted to start code generation should be allowed to apply the `agent` label. Issue text is treated as untrusted requirements data in every agent prompt. The short-lived GitHub App token is passed only to the DevContainer lifecycle commands through `--remote-env` for APM installation and GitHub Meta API lookup; it is not passed to the AI execution command or written to a file. AWS credentials are kept on the runner. Claude receives its OAuth token only on Claude subprocesses; Codex reads its subscription credential file from its normal home directory.  
