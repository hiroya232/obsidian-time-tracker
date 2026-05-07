#!/usr/bin/env bash
set -euo pipefail

if [[ "${CODESPACES:-}" == "true" ]]; then
  TITLE='☁️ ${activeRepositoryName} [Codespaces] '
  MACHINE_DIR="${HOME}/.vscode-remote/data/Machine"
else
  TITLE='📦 ${activeRepositoryName} [DevContainer]'
  MACHINE_DIR="${HOME}/.vscode-server/data/Machine"
fi

SETTINGS_FILE="${MACHINE_DIR}/settings.json"
mkdir -p "${MACHINE_DIR}"

if [[ -s "${SETTINGS_FILE}" ]]; then
  tmp="$(mktemp)"
  jq --arg title "${TITLE}" '. + {"window.title": $title}' "${SETTINGS_FILE}" > "${tmp}"
  mv "${tmp}" "${SETTINGS_FILE}"
else
  jq -n --arg title "${TITLE}" '{"window.title": $title}' > "${SETTINGS_FILE}"
fi
