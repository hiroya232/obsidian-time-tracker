#!/usr/bin/env bash
set -euo pipefail
# Codex認証情報を扱う4サブコマンド共通で、安全側に倒して適用する。
umask 077

: "${RUNNER_TEMP:?}"
codex_auth_file="$RUNNER_TEMP/codex-auth.json"
codex_auth_updated_file="$RUNNER_TEMP/codex-auth-updated.json"

case "${1:?}" in
restore)
  : "${CODEX_AUTH_SECRET_NAME:?}"
  aws secretsmanager get-secret-value \
    --secret-id "$CODEX_AUTH_SECRET_NAME" \
    --query SecretString --output text >"$codex_auth_file"
  jq -e 'type == "object"' "$codex_auth_file" >/dev/null
  # 以降のジョブログで tokens.* の値が出力されても Actions がマスクするよう、
  # ここで一括登録する（例: stop_run が Codex の認証失敗時の stderr をログへ出す経路）。
  jq -r '.tokens // {} | .[] | select(type == "string" and length > 0)' "$codex_auth_file" |
    while IFS= read -r secret_value; do
      printf '::add-mask::%s\n' "$secret_value"
    done
  ;;

install)
  : "${GITHUB_WORKSPACE:?}"
  devcontainer exec --workspace-folder "$GITHUB_WORKSPACE" \
    sh -c 'set -eu; umask 077; mkdir -p "$HOME/.codex"; chmod 700 "$HOME/.codex"; cat >"$HOME/.codex/auth.json"; chmod 600 "$HOME/.codex/auth.json"' \
    <"$codex_auth_file"
  ;;

read-updated)
  : "${AGENT_CONTAINER_ID:?}"
  test "$(docker inspect --format '{{.State.Running}}' "$AGENT_CONTAINER_ID")" = true
  docker exec --user node "$AGENT_CONTAINER_ID" \
    sh -c 'test -s /home/node/.codex/auth.json && cat /home/node/.codex/auth.json' \
    >"$codex_auth_updated_file"
  jq -e 'type == "object"' "$codex_auth_updated_file" >/dev/null
  jq -en --slurpfile a "$codex_auth_file" --slurpfile b "$codex_auth_updated_file" '
    def is_jwt: type == "string" and test("^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+$");
    $a[0] as $a | $b[0] as $b
    | ($a | del(.tokens, .last_refresh)) == ($b | del(.tokens, .last_refresh))
    and ($a.tokens | keys) == ($b.tokens | keys)
    and $a.tokens.account_id == $b.tokens.account_id
    and ($b.tokens.access_token | is_jwt)
    and ($b.tokens.id_token | is_jwt)
    and ($b.tokens.refresh_token | type == "string" and length > 0)
    and ($b.last_refresh | type == "string")' >/dev/null || {
      echo '::error::Codex auth.json changed outside token rotation; not persisted' >&2
      exit 1
    }
  ;;

persist)
  : "${CODEX_AUTH_SECRET_NAME:?}"
  aws secretsmanager put-secret-value \
    --secret-id "$CODEX_AUTH_SECRET_NAME" \
    --secret-string "file://$codex_auth_updated_file" >/dev/null
  ;;

*)
  echo "::error::unknown codex-auth.sh subcommand: $1" >&2
  exit 2
  ;;
esac
