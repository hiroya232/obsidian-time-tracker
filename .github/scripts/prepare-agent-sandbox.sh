#!/usr/bin/env bash
set -Eeuo pipefail

: "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is required}"
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"
: "${GITHUB_ENV:?GITHUB_ENV is required}"
cd "$GITHUB_WORKSPACE"

profile_file="$RUNNER_TEMP/agent-kit-sandbox.apparmor"
compose_override="$RUNNER_TEMP/agent-kit-sandbox.compose.yaml"
configuration_output="$RUNNER_TEMP/devcontainer-read-configuration.jsonl"
devcontainer_override="$RUNNER_TEMP/devcontainer.override.json"

if [[ ! -s "$profile_file" ]]; then
  echo "::error::Expected the staged AppArmor profile at $profile_file" >&2
  exit 1
fi

# プロファイル名はプロファイルファイル自体から導出し、ハードコードした一覧との
# 二重管理を避ける。
mapfile -t profile_names < <(grep -oP '^profile \K\S+' "$profile_file")
if [[ "${#profile_names[@]}" -eq 0 ]]; then
  echo "::error::Found no \"profile <name> ...\" declarations in $profile_file" >&2
  exit 1
fi

if ! command -v apparmor_parser >/dev/null 2>&1; then
  sudo apt-get update
  sudo apt-get install --no-install-recommends -y apparmor
fi

profiles_path="/sys/kernel/security/apparmor/profiles"
if ! sudo cat "$profiles_path" >/dev/null 2>&1; then
  echo "::error::The runner does not expose loaded AppArmor profiles." >&2
  exit 1
fi

sudo apparmor_parser --replace "$profile_file"
if ! profile_status="$(sudo cat "$profiles_path" 2>/dev/null)"; then
  echo "::error::Could not read loaded AppArmor profiles after loading the sandbox policy." >&2
  exit 1
fi

for profile_name in "${profile_names[@]}"; do
  if ! grep -Fq "$profile_name (enforce)" <<<"$profile_status"; then
    echo "::error::AppArmor did not load $profile_name in enforce mode." >&2
    exit 1
  fi
done

userns_restriction="$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || true)"
if [[ "$userns_restriction" != "1" ]]; then
  echo "::error::The runner must keep kernel.apparmor_restrict_unprivileged_userns=1; got: ${userns_restriction:-unavailable}" >&2
  exit 1
fi

cat >"$compose_override" <<'YAML'
services:
  __DEVCONTAINER_SERVICE__:
    security_opt:
      - apparmor=agent-kit-sandbox
      - systempaths=unconfined
YAML

devcontainer read-configuration \
  --include-merged-configuration \
  --log-format json \
  --workspace-folder "$GITHUB_WORKSPACE" >"$configuration_output"

python3 - \
  "$configuration_output" \
  "$compose_override" \
  "$devcontainer_override" <<'PY'
import json
import pathlib
import sys

output_path, compose_override_path, override_path = map(pathlib.Path, sys.argv[1:])
configuration = None
merged_configuration = None
for line in reversed(output_path.read_text(encoding="utf-8").splitlines()):
    try:
        candidate = json.loads(line)
    except json.JSONDecodeError:
        continue
    if (
        isinstance(candidate, dict)
        and isinstance(candidate.get("configuration"), dict)
        and isinstance(candidate.get("mergedConfiguration"), dict)
    ):
        configuration = candidate["configuration"]
        merged_configuration = candidate["mergedConfiguration"]
        break

if configuration is None or merged_configuration is None:
    raise SystemExit("devcontainer read-configuration returned no base and merged configurations")
service = configuration.get("service")
if not isinstance(service, str) or not service:
    raise SystemExit("the DevContainer configuration has no Compose service")
if merged_configuration.get("privileged"):
    raise SystemExit("the DevContainer must not request privileged mode")
if "SYS_ADMIN" in {cap.upper() for cap in merged_configuration.get("capAdd", [])}:
    raise SystemExit("the DevContainer must not request SYS_ADMIN")

compose_files = configuration.get("dockerComposeFile")
if isinstance(compose_files, str):
    compose_files = [compose_files]
if not isinstance(compose_files, list) or not compose_files:
    raise SystemExit("the DevContainer must define at least one Docker Compose file")

compose_override_path.write_text(
    compose_override_path.read_text(encoding="utf-8").replace(
        "__DEVCONTAINER_SERVICE__", service
    ),
    encoding="utf-8",
)
configuration["dockerComposeFile"] = [*compose_files, str(compose_override_path.resolve())]
override_path.write_text(json.dumps(configuration), encoding="utf-8")
override_path.chmod(0o600)
PY

resolved_compose="$RUNNER_TEMP/agent-kit-sandbox.compose.json"
docker compose \
  -f "$GITHUB_WORKSPACE/.devcontainer/compose.yaml" \
  -f "$compose_override" \
  config --format json >"$resolved_compose"

python3 - "$resolved_compose" "$devcontainer_override" <<'PY'
import json
import pathlib
import sys

model = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
configuration = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
service_name = configuration.get("service")
service = model.get("services", {}).get(service_name)
if not isinstance(service, dict):
    raise SystemExit("the resolved Compose model has no configured DevContainer service")
security_options = service.get("security_opt", [])
required = {"seccomp:unconfined", "apparmor=agent-kit-sandbox", "systempaths=unconfined"}
if not required.issubset(security_options):
    raise SystemExit(f"the resolved Compose model is missing security options: {sorted(required - set(security_options))}")
if service.get("privileged"):
    raise SystemExit("the DevContainer must not run privileged")
if "SYS_ADMIN" in {cap.upper() for cap in service.get("cap_add", [])}:
    raise SystemExit("the DevContainer must not receive SYS_ADMIN")
PY

printf 'DEVCONTAINER_OVERRIDE_CONFIG=%s\n' "$devcontainer_override" >>"$GITHUB_ENV"
printf 'AppArmor profiles %s are enforced; Docker Compose keeps seccomp and system paths unconfined without adding SYS_ADMIN or privileged mode.\n' "${profile_names[*]}"
