#!/bin/bash

# Back up all Docker named volumes attached to a tool's container(s) (e.g. gitea, sonarqube, jenkins, nexus).
# Automatically includes companion containers such as <tool>-postgres, stops running containers
# during the backup for consistency, and restarts them afterward.
#
# Usage: ./scripts/backup-volumes.sh <tool-name> [-o <backup-dir>] [--db] [--no-stop] [--no-restart] [--dry-run]

set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/srv/homelab/backups}"
BACKUP_DB=false
STOP_CONTAINERS=true
RESTART_CONTAINERS=true
DRY_RUN=false
TOOL_NAME=""

usage() {
	cat <<EOF
Usage: $0 <tool-name> [options]

Options:
  -o, --output <dir>   Backup destination directory (default: $BACKUP_DIR)
      --db             Also run a logical SQL dump (pg_dumpall) for any Postgres container
      --no-stop        Do not stop running containers before backing up
      --no-restart     Leave stopped containers stopped after backup (useful before upgrades)
      --dry-run        Show matching containers and volumes without backing up
  -h, --help           Show this help message

Examples:
  $0 gitea --db
  $0 gitea --db --no-restart
  $0 sonarqube -o /tmp/backups
  $0 nexus --dry-run
EOF
}

is_postgres_container() {
	local c="$1"
	local img
	img="$(docker inspect -f '{{.Config.Image}}' "$c")"
	[[ "$img" == *postgres* ]]
}

get_container_env() {
	local c="$1"
	local key="$2"
	docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c" |
		sed -n "s/^${key}=//p" | head -n1
}

dump_postgres_container() {
	local c="$1"
	local out_file="$2"
	local db_user db_pass

	if [ "$(docker inspect -f '{{.State.Running}}' "$c")" != "true" ]; then
		echo "Error: Database container '$c' is not running; cannot run pg_dumpall." >&2
		return 1
	fi

	db_user="$(get_container_env "$c" "POSTGRES_USER")"
	db_pass="$(get_container_env "$c" "POSTGRES_PASSWORD")"

	if [ -z "$db_user" ]; then
		read -rp "Enter Postgres username for '$c': " db_user
	fi

	echo "Dumping Postgres database from '$c' (user: $db_user) -> $out_file"
	if [ -n "$db_pass" ]; then
		if docker exec -e PGPASSWORD="$db_pass" "$c" pg_dumpall -U "$db_user" >"$out_file" 2>/dev/null; then
			return 0
		fi
	elif docker exec "$c" pg_dumpall -U "$db_user" >"$out_file" 2>/dev/null; then
		return 0
	fi

	# Fallback: prompt if credentials were not in container env or were rejected
	read -rsp "Enter Postgres password for '${db_user}@${c}': " db_pass
	echo
	docker exec -e PGPASSWORD="$db_pass" "$c" pg_dumpall -U "$db_user" >"$out_file"
}

while [ $# -gt 0 ]; do
	case "$1" in
	-o | --output)
		[ $# -ge 2 ] || {
			echo "Error: $1 requires a directory argument" >&2
			exit 1
		}
		BACKUP_DIR="$2"
		shift 2
		;;
	--db)
		BACKUP_DB=true
		shift
		;;
	--no-stop)
		STOP_CONTAINERS=false
		shift
		;;
	--no-restart)
		RESTART_CONTAINERS=false
		shift
		;;
	--dry-run)
		DRY_RUN=true
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	-*)
		echo "Error: Unknown option: $1" >&2
		usage >&2
		exit 1
		;;
	*)
		if [ -n "$TOOL_NAME" ]; then
			echo "Error: Unexpected argument: $1" >&2
			usage >&2
			exit 1
		fi
		TOOL_NAME="$1"
		shift
		;;
	esac
done

if [ -z "$TOOL_NAME" ]; then
	echo "Error: <tool-name> is required" >&2
	usage >&2
	exit 1
fi

# Match exact container name or companion containers like <tool>-postgres / <tool>_db
mapfile -t CONTAINERS < <(
	docker ps -a --format '{{.Names}}' | grep -E "^${TOOL_NAME}($|-|_)" | sort -u
)

if [ ${#CONTAINERS[@]} -eq 0 ]; then
	echo "Error: No containers found matching '${TOOL_NAME}' (or '${TOOL_NAME}-*' / '${TOOL_NAME}_*')" >&2
	exit 1
fi

# Collect all unique Docker named volumes mounted by the matched containers
mapfile -t VOLUMES < <(
	for c in "${CONTAINERS[@]}"; do
		docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{"\n"}}{{end}}{{end}}' "$c"
	done | sed '/^$/d' | sort -u
)

if [ ${#VOLUMES[@]} -eq 0 ]; then
	echo "Error: No named Docker volumes found on container(s): ${CONTAINERS[*]}" >&2
	exit 1
fi

DB_CONTAINERS=()
APP_CONTAINERS=()
for c in "${CONTAINERS[@]}"; do
	if is_postgres_container "$c"; then
		DB_CONTAINERS+=("$c")
	else
		APP_CONTAINERS+=("$c")
	fi
done

echo "Tool:       $TOOL_NAME"
echo "Containers: ${CONTAINERS[*]}"
echo "Volumes:    ${VOLUMES[*]}"
if [ "$BACKUP_DB" = true ]; then
	echo "DB dumps:   ${DB_CONTAINERS[*]:-none detected}"
fi
echo "Target dir: $BACKUP_DIR"

if [ "$DRY_RUN" = true ]; then
	echo "Dry run complete; no changes made."
	exit 0
fi

STOPPED_CONTAINERS=()

cleanup() {
	if [ "$RESTART_CONTAINERS" = true ] && [ ${#STOPPED_CONTAINERS[@]} -gt 0 ]; then
		echo "Restarting previously running containers: ${STOPPED_CONTAINERS[*]}"
		docker start "${STOPPED_CONTAINERS[@]}" >/dev/null
	elif [ "$RESTART_CONTAINERS" = false ] && [ ${#STOPPED_CONTAINERS[@]} -gt 0 ]; then
		echo "Leaving containers stopped (--no-restart): ${STOPPED_CONTAINERS[*]}"
	fi
}
trap cleanup EXIT

stop_running_containers() {
	local to_stop=()
	for c in "$@"; do
		if [ "$(docker inspect -f '{{.State.Running}}' "$c")" = "true" ]; then
			to_stop+=("$c")
			STOPPED_CONTAINERS+=("$c")
		fi
	done

	if [ ${#to_stop[@]} -gt 0 ]; then
		echo "Stopping running containers: ${to_stop[*]}"
		docker stop "${to_stop[@]}" >/dev/null
	fi
}

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
DEST_DIR="${BACKUP_DIR}/${TOOL_NAME}/${TIMESTAMP}"
mkdir -p "$DEST_DIR"

# Stop app containers first so nothing writes to the DB while dumping
if [ "$STOP_CONTAINERS" = true ] && [ ${#APP_CONTAINERS[@]} -gt 0 ]; then
	stop_running_containers "${APP_CONTAINERS[@]}"
fi

if [ "$BACKUP_DB" = true ]; then
	if [ ${#DB_CONTAINERS[@]} -eq 0 ]; then
		echo "Note: --db specified, but no Postgres containers were found for '$TOOL_NAME'."
	else
		for c in "${DB_CONTAINERS[@]}"; do
			dump_postgres_container "$c" "${DEST_DIR}/${c}.sql"
		done
	fi
fi

# Stop DB containers before tarring their volumes
if [ "$STOP_CONTAINERS" = true ] && [ ${#DB_CONTAINERS[@]} -gt 0 ]; then
	stop_running_containers "${DB_CONTAINERS[@]}"
fi

for vol in "${VOLUMES[@]}"; do
	ARCHIVE_NAME="${vol}.tar.gz"
	echo "Backing up volume '$vol' -> ${DEST_DIR}/${ARCHIVE_NAME}"
	docker run --rm \
		-v "${vol}:/source:ro" \
		-v "${DEST_DIR}:/backup" \
		alpine \
		tar czf "/backup/${ARCHIVE_NAME}" -C /source .
done

echo "Backup complete:"
ls -lh "$DEST_DIR"
