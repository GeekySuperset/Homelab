#!/bin/bash

# Restore a logical SQL dump (from backup-volumes.sh --db) into a running Postgres container.
# Stops any paired app container (e.g. gitea for gitea-postgres) during restore and restarts it afterward.
#
# Usage: ./scripts/restore-db.sh <db-container> <sql-file> [-y|--yes] [--no-stop]

set -euo pipefail

AUTO_YES=false
STOP_APP=true
DB_CONTAINER=""
SQL_FILE=""

usage() {
	cat <<EOF
Usage: $0 <db-container> <sql-file> [options]

Options:
  -y, --yes       Skip confirmation prompt
      --no-stop   Do not stop paired app container during restore
  -h, --help      Show this help message

Examples:
  $0 gitea-postgres /srv/homelab/backups/gitea/20261220-124500/gitea-postgres.sql
  $0 sonarqube-postgres /tmp/backups/sonarqube.sql --yes
EOF
}

get_container_env() {
	local c="$1"
	local key="$2"
	docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c" |
		sed -n "s/^${key}=//p" | head -n1
}

while [ $# -gt 0 ]; do
	case "$1" in
	-y | --yes)
		AUTO_YES=true
		shift
		;;
	--no-stop)
		STOP_APP=false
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
		if [ -z "$DB_CONTAINER" ]; then
			DB_CONTAINER="$1"
		elif [ -z "$SQL_FILE" ]; then
			SQL_FILE="$1"
		else
			echo "Error: Unexpected argument: $1" >&2
			usage >&2
			exit 1
		fi
		shift
		;;
	esac
done

if [ -z "$DB_CONTAINER" ] || [ -z "$SQL_FILE" ]; then
	echo "Error: <db-container> and <sql-file> are required" >&2
	usage >&2
	exit 1
fi

if [ ! -f "$SQL_FILE" ]; then
	echo "Error: SQL file not found: $SQL_FILE" >&2
	exit 1
fi

if ! docker inspect "$DB_CONTAINER" >/dev/null 2>&1; then
	echo "Error: Container '$DB_CONTAINER' not found" >&2
	exit 1
fi

DB_IMAGE="$(docker inspect -f '{{.Config.Image}}' "$DB_CONTAINER")"
if [[ "$DB_IMAGE" != *postgres* ]]; then
	echo "Error: '$DB_CONTAINER' is not a Postgres container (image: $DB_IMAGE)." >&2
	if docker inspect "${DB_CONTAINER}-postgres" >/dev/null 2>&1; then
		echo "Did you mean '${DB_CONTAINER}-postgres'?" >&2
	fi
	exit 1
fi

if [ "$(docker inspect -f '{{.State.Running}}' "$DB_CONTAINER")" != "true" ]; then
	echo "Error: Database container '$DB_CONTAINER' is not running. Start it first." >&2
	exit 1
fi

# Detect paired app container (e.g. gitea-postgres -> gitea, sonarqube-postgres -> sonarqube)
APP_CONTAINER=""
base_name="${DB_CONTAINER%-postgres}"
base_name="${base_name%-db}"
if [ "$base_name" != "$DB_CONTAINER" ] && docker inspect "$base_name" >/dev/null 2>&1; then
	APP_CONTAINER="$base_name"
fi

if [ "$AUTO_YES" = false ]; then
	echo "Target DB container: $DB_CONTAINER"
	[ -n "$APP_CONTAINER" ] && echo "Paired app container: $APP_CONTAINER"
	echo "SQL dump file:       $SQL_FILE"
	read -rp "Proceed with database restore? [y/N] " confirm
	case "$confirm" in
	[yY] | [yY][eE][sS]) ;;
	*)
		echo "Restore cancelled."
		exit 0
		;;
	esac
fi

STOPPED_APP=""
cleanup() {
	if [ -n "$STOPPED_APP" ]; then
		echo "Restarting paired app container: $STOPPED_APP"
		docker start "$STOPPED_APP" >/dev/null
	fi
}
trap cleanup EXIT

if [ "$STOP_APP" = true ] && [ -n "$APP_CONTAINER" ]; then
	if [ "$(docker inspect -f '{{.State.Running}}' "$APP_CONTAINER")" = "true" ]; then
		echo "Stopping paired app container: $APP_CONTAINER"
		docker stop "$APP_CONTAINER" >/dev/null
		STOPPED_APP="$APP_CONTAINER"
	fi
fi

db_user="$(get_container_env "$DB_CONTAINER" "POSTGRES_USER")"
db_pass="$(get_container_env "$DB_CONTAINER" "POSTGRES_PASSWORD")"
db_name="$(get_container_env "$DB_CONTAINER" "POSTGRES_DB")"

if [ -z "$db_user" ]; then
	read -rp "Enter Postgres username for '$DB_CONTAINER': " db_user
fi

# Verify connection before restoring so we only prompt for a password on actual auth failure
if ! docker exec -e PGPASSWORD="$db_pass" "$DB_CONTAINER" \
	psql -U "$db_user" -d postgres -c '\q' >/dev/null 2>&1; then
	read -rsp "Enter Postgres password for '${db_user}@${DB_CONTAINER}': " db_pass
	echo
	docker exec -e PGPASSWORD="$db_pass" "$DB_CONTAINER" \
		psql -U "$db_user" -d postgres -c '\q'
fi

# Drop existing app database so pg_dumpall's CREATE DATABASE + \connect restores cleanly
# (even if the app already booted once and created empty tables).
if [ -n "$db_name" ] && [ "$db_name" != "postgres" ]; then
	echo "Recreating clean database '$db_name' before restore..."
	docker exec -e PGPASSWORD="$db_pass" "$DB_CONTAINER" \
		psql -U "$db_user" -d postgres -c "DROP DATABASE IF EXISTS \"${db_name}\";"
fi

echo "Restoring '$SQL_FILE' into '$DB_CONTAINER' as user '$db_user'..."
# Do not use ON_ERROR_STOP=1 here: pg_dumpall emits CREATE ROLE for the bootstrap user,
# which reports "role already exists" on an initialized container and is expected.
docker exec -i -e PGPASSWORD="$db_pass" "$DB_CONTAINER" \
	psql -U "$db_user" -d postgres <"$SQL_FILE"

echo "Restore complete."
