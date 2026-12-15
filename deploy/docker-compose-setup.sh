#!/usr/bin/env bash
set -euo pipefail

# Run on the destination after staging both checkouts and their .env files.
# Example: sudo bash /opt/droids/4-A7/deploy/docker-compose-setup.sh

if (( EUID != 0 )); then
    printf 'Run this script as root or with sudo.\n' >&2
    exit 1
fi

if ! read -r -p 'Enter the existing non-root Linux account for the bot: ' bot_account || [[ -z "$bot_account" ]]; then
    printf 'A bot account name is required.\n' >&2
    exit 1
fi

production=/opt/droids/4-A7/deploy/production
maintenance=/opt/droids/4-A7-maintenance/deploy/maintenance
units=(
    "$production/xwsbot.service"
    "$maintenance/xwsbot.maintenance.service"
)

for path in "${units[@]}" "$production/docker-compose.yml" "$production/.env" \
    "$maintenance/docker-compose.yml" "$maintenance/.env"; do
    if [[ ! -f "$path" || ! -r "$path" ]]; then
        printf 'Missing or unreadable deployment file: %s\n' "$path" >&2
        exit 1
    fi
done

if ! bot_uid=$(id -u -- "$bot_account") || ! bot_gid=$(id -g -- "$bot_account") || [[ "$bot_uid" == 0 ]]; then
    printf 'Create the non-root bot account %s before running setup.\n' "$bot_account" >&2
    exit 1
fi

for project in "$production" "$maintenance"; do
    log_path="$project/../../xwsbot.log"
    if [[ ! -f "$log_path" ]] || ! runuser -u "$bot_account" -- test -w "$log_path"; then
        printf 'Restore the source log to %s and give %s write access.\n' "$log_path" "$bot_account" >&2
        exit 1
    fi
done

package_installed() {
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) == installed ]]
}

if ! docker compose version >/dev/null 2>&1; then
    source /etc/os-release
    if [[ "$ID" != ubuntu ]]; then
        printf 'Install Docker Engine and its Compose plugin for your distribution.\n' >&2
        exit 1
    fi

    if package_installed docker.io; then
        packages=(docker-compose-v2)
    elif package_installed docker-ce; then
        packages=(docker-compose-plugin)
    elif ! command -v docker >/dev/null 2>&1; then
        packages=(docker.io docker-compose-v2)
    else
        printf 'Install the Compose plugin for the existing Docker installation.\n' >&2
        exit 1
    fi

    apt-get update
    apt-get install --no-install-recommends --no-remove "${packages[@]}"
fi

install -d -m 0755 /etc/docker
staging=$(mktemp -d /etc/docker/.4a7-setup.XXXXXX)
trap 'rm -rf -- "$staging"' EXIT

# Apply the diagnostic limit without modifying the server's Git checkouts.
cat > "$staging/mongo-diagnostics.compose.yml" <<'EOF'
services:
  mongo:
    command:
      - mongod
      - --wiredTigerCacheSizeGB
      - "0.25"
      - --setParameter
      - diagnosticDataCollectionDirectorySizeMB=50
EOF

for project in "$production" "$maintenance"; do
    (
        cd "$project"
        docker compose -f docker-compose.yml -f "$staging/mongo-diagnostics.compose.yml" config --format json | python3 -c '
import json
import sys

expected_user = sys.argv[1]
bot = json.load(sys.stdin)["services"]["xwsbot"]
if bot.get("user") != expected_user:
    sys.exit(f"Set XWSBOT_USER={expected_user} in the Compose project .env file.")
' "$bot_uid:$bot_gid"
    )
done

docker_config=/etc/docker/daemon.json
python3 - "$docker_config" "$staging/daemon.json" <<'PY'
import json
from pathlib import Path
import sys

current, candidate = map(Path, sys.argv[1:])
settings = json.loads(current.read_text()) if current.exists() else {}
if settings.get("log-driver", "json-file") != "json-file":
    settings["log-opts"] = {}
settings["log-driver"] = "json-file"
settings.setdefault("log-opts", {}).update({"max-size": "10m", "max-file": "3"})
candidate.write_text(json.dumps(settings, indent=2) + "\n")
PY
dockerd --validate --config-file "$staging/daemon.json"

install -d -m 0755 /etc/4-a7 /etc/systemd/journald.conf.d
install -m 0644 "$staging/mongo-diagnostics.compose.yml" /etc/4-a7/
cat > "$staging/40-mongo-diagnostics.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/bin/docker compose -f docker-compose.yml -f /etc/4-a7/mongo-diagnostics.compose.yml up --detach
EOF
cat > "$staging/60-stargate-disk-budget.conf" <<'EOF'
[Journal]
SystemMaxUse=300M
SystemKeepFree=2G
EOF
install -m 0644 "$staging/60-stargate-disk-budget.conf" /etc/systemd/journald.conf.d/

install -m 0644 "${units[@]}" /etc/systemd/system/
for unit in "${units[@]}"; do
    dropin="/etc/systemd/system/${unit##*/}.d"
    install -d -m 0755 "$dropin"
    install -m 0644 "$staging/40-mongo-diagnostics.conf" "$dropin/"
done
systemd-analyze verify xwsbot.service xwsbot.maintenance.service
systemctl daemon-reload
systemctl restart systemd-journald.service

if ! cmp -s "$docker_config" "$staging/daemon.json"; then
    if [[ -f "$docker_config" ]]; then
        chmod --reference="$docker_config" "$staging/daemon.json"
        chown --reference="$docker_config" "$staging/daemon.json"
    else
        chmod 0644 "$staging/daemon.json"
    fi
    mv -f -- "$staging/daemon.json" "$docker_config"
    if systemctl is-active --quiet docker.service; then
        running_containers=$(docker ps --quiet)
        if [[ -z "$running_containers" ]]; then
            systemctl restart docker.service
        else
            printf 'Docker log defaults are saved. Restart Docker during planned maintenance to activate them for new containers.\n'
        fi
    fi
fi

printf 'Both units are installed. Enable and start each unit during its planned cutover.\n'
