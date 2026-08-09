#!/usr/bin/env bash
set -euo pipefail

if [[ "${CODESPACES:-}" == "true" ]]; then
  TITLE='☁️ ${activeRepositoryName} [Codespaces] '
  SETTINGS_FILE="${HOME}/.vscode-remote/data/Machine/settings.json"
elif [[ "${REMOTE_CONTAINERS:-}" == "true" ]]; then
  TITLE='📦 ${rootName} [DevContainer]'
  SETTINGS_FILE="${HOME}/.vscode-server/data/Machine/settings.json"
else
  exit 0
fi

mkdir -p "$(dirname "${SETTINGS_FILE}")"
[[ -s "${SETTINGS_FILE}" ]] || echo '{}' > "${SETTINGS_FILE}"

tmp=$(mktemp)
jq --arg t "${TITLE}" '. + {"window.title": $t}' "${SETTINGS_FILE}" > "${tmp}"
mv "${tmp}" "${SETTINGS_FILE}"
