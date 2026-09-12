#!/usr/bin/env bash
set -euo pipefail

: "${ACTIONS_ID_TOKEN_REQUEST_URL:?}"
: "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:?}"
: "${OIDC_AUDIENCE:?}"

response="$(curl --fail --silent --show-error \
  --header "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
  "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${OIDC_AUDIENCE}")"
token="$(jq -er '.value' <<<"$response")"

# JWTは認証情報である。メモリ上で復号し、GitHubの識別情報とIAMロールの信頼ポリシーを
# 照合するために必要な、秘密でないクレームだけを出力する。
OIDC_TOKEN="$token" python3 - <<'PY'
import base64
import json
import os

token = os.environ.pop("OIDC_TOKEN")
parts = token.split(".")
if len(parts) != 3:
    raise SystemExit("GitHub returned an invalid OIDC token")

payload = parts[1] + "=" * (-len(parts[1]) % 4)
claims = json.loads(base64.urlsafe_b64decode(payload))
allowed = (
    "iss",
    "aud",
    "sub",
    "repository",
    "repository_id",
    "repository_owner",
    "ref",
    "event_name",
    "workflow_ref",
    "job_workflow_ref",
    "environment",
)
print(json.dumps({key: claims[key] for key in allowed if key in claims}, indent=2))
PY
