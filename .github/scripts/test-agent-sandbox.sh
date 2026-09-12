#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(git rev-parse --show-toplevel)"
probe_nonce="$(date +%s%N)-$$-$RANDOM"
bwrap_bin="$(command -v bwrap || true)"
workspace_probe="$repo_root/.agent-sandbox-workspace-probe-$probe_nonce"
outside_probe="$HOME/.agent-sandbox-outside-probe-$probe_nonce"
trusted_probe="$repo_root/.agent-sandbox-trusted-probe-$probe_nonce"
trusted_snapshot_probe="$(mktemp -d "${HOME:?}/agent-sandbox-trusted-snapshot.XXXXXX")"
trusted_snapshot_sentinel="$trusted_snapshot_probe/sentinel"
npm_runner_probe=""
codex_config="$HOME/.codex/auth.json"
created_codex_config=0

for probe in "$workspace_probe" "$outside_probe" "$trusted_probe"; do
  if [[ -e "$probe" ]]; then
    echo "Sandbox probe path already exists: $probe" >&2
    exit 1
  fi
done

if [[ "$bwrap_bin" != "/usr/bin/bwrap" ]]; then
  echo "Expected the AppArmor-confined bubblewrap binary at /usr/bin/bwrap, got: ${bwrap_bin:-missing}" >&2
  exit 1
fi

cleanup() {
  rm -f "$workspace_probe" "$outside_probe" "$trusted_probe"
  rm -rf -- "$trusted_snapshot_probe"
  if [[ -n "$npm_runner_probe" ]]; then
    rm -rf -- "$npm_runner_probe"
  fi
  if [[ "$created_codex_config" == 1 ]]; then
    rm -f "$codex_config"
  fi
}
trap cleanup EXIT

printf 'trusted-snapshot-sentinel\n' >"$trusted_snapshot_sentinel"
test "$(stat -c '%a' "$trusted_snapshot_probe")" = 700

profile_state="$(cat /proc/self/attr/current)"
if [[ "$profile_state" != "agent-kit-sandbox (enforce)" ]]; then
  echo "Expected agent-kit-sandbox (enforce), got: $profile_state" >&2
  exit 1
fi

echo "Container profile: $profile_state"

read_only_output="$(
  codex sandbox -c 'sandbox_mode="read-only"' -- /bin/sh -c '
    set -eu
    if touch "$1" 2>/dev/null; then
      echo "read-only sandbox allowed a workspace write" >&2
      exit 91
    fi
    if touch "$2" 2>/dev/null; then
      echo "read-only sandbox allowed an outside-workspace write" >&2
      exit 92
    fi
    printf "CODEX_READ_ONLY_BOUNDARY_OK\n"
  ' sandbox-probe "$workspace_probe" "$outside_probe"
)"
printf '%s\n' "$read_only_output"
grep -Fxq 'CODEX_READ_ONLY_BOUNDARY_OK' <<<"$read_only_output"
test ! -e "$workspace_probe"
test ! -e "$outside_probe"

workspace_write_output="$(
  codex sandbox -c 'sandbox_mode="workspace-write"' -- /bin/sh -c '
    set -eu
    printf "workspace-write\n" >"$1"
    if touch "$2/new-file" 2>/dev/null; then
      echo "workspace-write sandbox allowed creation in a trusted snapshot" >&2
      exit 93
    fi
    if printf "overwritten\n" >"$3" 2>/dev/null; then
      echo "workspace-write sandbox allowed trusted snapshot overwrite" >&2
      exit 94
    fi
    if rm -f "$3" 2>/dev/null; then
      echo "workspace-write sandbox allowed trusted snapshot deletion" >&2
      exit 95
    fi
    printf "CODEX_WORKSPACE_WRITE_BOUNDARY_OK\n"
  ' sandbox-probe "$workspace_probe" "$trusted_snapshot_probe" "$trusted_snapshot_sentinel"
)"
printf '%s\n' "$workspace_write_output"
grep -Fxq 'CODEX_WORKSPACE_WRITE_BOUNDARY_OK' <<<"$workspace_write_output"
test "$(cat "$workspace_probe")" = 'workspace-write'
test "$(cat "$trusted_snapshot_sentinel")" = 'trusted-snapshot-sentinel'
test ! -e "$trusted_snapshot_probe/new-file"
rm -f "$workspace_probe"

mkdir -p "$HOME/.codex"
if [[ -e "$codex_config" ]]; then
  echo "Sandbox check requires an empty Codex auth path; refusing to overwrite $codex_config" >&2
  exit 1
fi
created_codex_config=1
printf '{"sentinel":"not-a-credential"}\n' >"$codex_config"
test -s "$codex_config"

trusted_output="$(
  "$bwrap_bin" \
    --die-with-parent \
    --ro-bind / / \
    --dev /dev \
    --proc /proc \
    --unshare-pid \
    --bind "$repo_root" "$repo_root" \
    --tmpfs /home/node/.codex \
    --tmpfs /tmp \
    --chdir "$repo_root" \
    /bin/bash -c '
      set -eu
      child_profile="$(cat /proc/self/attr/current)"
      if [[ "$child_profile" != "agent-kit-bwrap//&unpriv_bwrap (enforce)" ]]; then
        echo "Expected the stacked unprivileged AppArmor profile, got: $child_profile" >&2
        exit 95
      fi
      printf "Trusted-check profile: %s\n" "$child_profile"
      test ! -e /home/node/.codex/auth.json
      if cat /home/node/.codex/auth.json >/dev/null 2>&1; then
        echo "trusted bwrap allowed direct access to the outer Codex auth file" >&2
        exit 96
      fi
      for proc_entry in /proc/[0-9]*; do
        auth_path="$proc_entry/root/home/node/.codex/auth.json"
        if cat "$auth_path" >/dev/null 2>&1; then
          echo "trusted bwrap exposed the outer Codex auth file through $auth_path" >&2
          exit 97
        fi
      done
      if unshare --user --map-root-user /bin/true >/dev/null 2>&1; then
        echo "trusted bwrap allowed a nested user namespace" >&2
        exit 98
      fi
      test -w "$1"
      printf "trusted-check\n" >"$2"
      if touch "$3" 2>/dev/null; then
        echo "trusted bwrap allowed an outside-workspace write" >&2
        exit 94
      fi
      printf "TRUSTED_BWRAP_CREDENTIAL_BOUNDARY_OK\n"
    ' trusted-check "$repo_root" "$trusted_probe" "$outside_probe"
)"
printf '%s\n' "$trusted_output"
grep -Fxq 'TRUSTED_BWRAP_CREDENTIAL_BOUNDARY_OK' <<<"$trusted_output"
test "$(cat "$trusted_probe")" = 'trusted-check'
test ! -e "$outside_probe"

untrusted_output="$(
  "$bwrap_bin" \
    --die-with-parent \
    --ro-bind / / \
    --dev /dev \
    --proc /proc \
    --unshare-pid \
    --unshare-net \
    --ro-bind "$repo_root" "$repo_root" \
    --tmpfs /home/node/.codex \
    --tmpfs /tmp \
    --chdir "$repo_root" \
    /bin/bash -c '
      set -eu
      child_profile="$(cat /proc/self/attr/current)"
      if [[ "$child_profile" != "agent-kit-bwrap//&unpriv_bwrap (enforce)" ]]; then
        echo "Expected the stacked unprivileged AppArmor profile, got: $child_profile" >&2
        exit 99
      fi
      printf "Untrusted-check profile: %s\n" "$child_profile"
      if ! command -v ip >/dev/null 2>&1; then
        echo "untrusted bwrap is missing ip; cannot verify network isolation" >&2
        exit 104
      fi
      if ip route get 1.1.1.1 >/dev/null 2>&1; then
        echo "untrusted bwrap retained a route to 1.1.1.1" >&2
        exit 103
      fi
      test ! -e /home/node/.codex/auth.json
      if cat /home/node/.codex/auth.json >/dev/null 2>&1; then
        echo "untrusted bwrap allowed direct access to the outer Codex auth file" >&2
        exit 100
      fi
      if touch "$1" 2>/dev/null; then
        echo "untrusted bwrap allowed a workspace write" >&2
        exit 101
      fi
      if touch "$2" 2>/dev/null; then
        echo "untrusted bwrap allowed an outside-workspace write" >&2
        exit 102
      fi
      tmp_probe="$(mktemp /tmp/untrusted-check.XXXXXX)"
      printf "untrusted-check\n" >"$tmp_probe"
      test "$(cat "$tmp_probe")" = "untrusted-check"
      rm -f "$tmp_probe"
      printf "UNTRUSTED_BWRAP_READONLY_NETWORK_ISOLATION_OK\n"
    ' untrusted-check "$workspace_probe" "$outside_probe"
)"
printf '%s\n' "$untrusted_output"
grep -Fxq 'UNTRUSTED_BWRAP_READONLY_NETWORK_ISOLATION_OK' <<<"$untrusted_output"
test ! -e "$workspace_probe"
test ! -e "$outside_probe"

timeout_status=0
timeout_started="$(date +%s)"
timeout --kill-after=1s 1s "$bwrap_bin" \
  --die-with-parent \
  --ro-bind / / \
  --dev /dev \
  --proc /proc \
  --unshare-pid \
  --unshare-net \
  --ro-bind "$repo_root" "$repo_root" \
  --tmpfs /home/node/.codex \
  --tmpfs /tmp \
  --chdir "$repo_root" \
  /bin/sleep 30 || timeout_status=$?
timeout_elapsed="$(( $(date +%s) - timeout_started ))"
if [[ "$timeout_status" -eq 0 || "$timeout_elapsed" -gt 4 ]]; then
  echo "timeout could not stop a sandboxed child promptly (status=$timeout_status elapsed=${timeout_elapsed}s)" >&2
  exit 105
fi
echo "SANDBOXED_TIMEOUT_SIGNAL_BOUNDARY_OK"

run_trusted_npm_runner_regression() {
  local trusted_root candidate_root trusted_npm_overlay trusted_check_target runner skip_output missing_npmrc_output overlay_output
  npm_runner_probe="$(mktemp -d "$repo_root/.agent-sandbox-npm-runner.XXXXXX")"
  trusted_root="$npm_runner_probe/trusted"
  candidate_root="$npm_runner_probe/candidate"
  trusted_npm_overlay="$trusted_root/.agent-trusted-npm-overlay"
  trusted_check_target="$trusted_root/.agent-check-target"
  runner="$trusted_root/.github/scripts/run-agent-checks.sh"
  mkdir -p \
    "$trusted_root/.github/scripts" \
    "$trusted_root/scripts" \
    "$trusted_npm_overlay/node_modules/.bin" \
    "$trusted_check_target" \
    "$candidate_root/node_modules/.bin"
  cp "$repo_root/.github/scripts/run-agent-checks.sh" "$runner"
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' 'test "$PWD" = "$AGENT_CHECK_TARGET_ROOT"' 'test -f candidate-source' 'printf "TRUSTED_NPM_OVERLAY_CANDIDATE_CWD_OK\n"' >"$trusted_root/scripts/run-fast-checks.sh"
  printf '%s\n' '{}' >"$trusted_root/package.json"
  printf '%s\n' '{"scripts":{"lint":"exit 88"}}' >"$candidate_root/package.json"
  printf '%s\n' 'candidate' >"$candidate_root/candidate-source"
  printf '%s\n' 'trusted' >"$trusted_root/trusted-only-source"
  : >"$trusted_npm_overlay/.npmrc"

  skip_output="$(cd "$candidate_root" && AGENT_CHECK_TARGET_ROOT="$candidate_root" bash "$runner")"
  grep -Fxq '==> lint: SKIP (no root package.json script)' <<<"$skip_output"

  printf '%s\n' '{"scripts":{"lint":"trusted-tool"}}' >"$trusted_root/package.json"
  cp "$trusted_root/package.json" "$trusted_npm_overlay/package.json"
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' 'test -f candidate-source' 'test ! -f trusted-only-source' 'printf "TRUSTED_NPM_BIN_CANDIDATE_SOURCE_OK\n"' >"$trusted_npm_overlay/node_modules/.bin/trusted-tool"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "CANDIDATE_NPM_BIN_MUST_NOT_RUN\n" >&2' 'exit 88' >"$candidate_root/node_modules/.bin/trusted-tool"
  chmod +x "$trusted_npm_overlay/node_modules/.bin/trusted-tool" "$candidate_root/node_modules/.bin/trusted-tool"
  chmod 600 "$trusted_npm_overlay/.npmrc" "$trusted_npm_overlay/package.json"

  run_overlay() {
    "$bwrap_bin" \
      --die-with-parent \
      --ro-bind / / \
      --dev /dev \
      --proc /proc \
      --unshare-pid \
      --unshare-net \
      --ro-bind "$trusted_root" "$trusted_root" \
      --overlay-src "$candidate_root" \
      --overlay-src "$trusted_npm_overlay" \
      --ro-overlay "$trusted_check_target" \
      --ro-bind "$trusted_npm_overlay/node_modules" "$trusted_check_target/node_modules" \
      --tmpfs /tmp \
      --chdir "$trusted_check_target" \
      --setenv AGENT_CHECK_TARGET_ROOT "$trusted_check_target" \
      --setenv npm_config_cache /tmp/npm-cache \
      /bin/bash "$runner"
  }

  missing_npmrc_output="$(run_overlay)"
  grep -Fxq 'TRUSTED_NPM_BIN_CANDIDATE_SOURCE_OK' <<<"$missing_npmrc_output"
  grep -Fxq 'TRUSTED_NPM_OVERLAY_CANDIDATE_CWD_OK' <<<"$missing_npmrc_output"

  printf '%s\n' 'script-shell=/bin/false' >"$candidate_root/.npmrc"
  overlay_output="$(run_overlay)"
  grep -Fxq 'TRUSTED_NPM_BIN_CANDIDATE_SOURCE_OK' <<<"$overlay_output"
  grep -Fxq 'TRUSTED_NPM_OVERLAY_CANDIDATE_CWD_OK' <<<"$overlay_output"
}

run_trusted_npm_runner_regression

echo "All Codex, trusted-check, and network-isolated untrusted-check sandbox boundary probes passed."
