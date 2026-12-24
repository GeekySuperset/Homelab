#!/bin/bash

# Provision a dedicated `renovate-bot` Gitea account for the Renovate workflow:
#   1. Creates the user (site admin by default, so it can access every repo)
#   2. Mints a personal access token with the scopes Renovate needs
#
# The bot PAT must then be stored as the RENOVATE_TOKEN repo secret in Gitea
# (repo Settings -> Actions -> Secrets).
#
# Usage: ADMIN_TOKEN=<admin-pat> ./scripts/setup-renovate-bot.sh [options]
#
# Options / env vars:
#   GITEA_URL        Gitea base URL            (default: https://gitea.homelab)
#   ADMIN_TOKEN      Admin PAT with user management rights (required)
#   BOT_USERNAME     Bot account name          (default: renovate-bot)
#   BOT_FULL_NAME    Bot display name          (default: Renovate Bot)
#   BOT_EMAIL        Bot account email         (default: renovate-bot@homelab.local)
#                    Must match RENOVATE_GIT_AUTHOR in .gitea/workflows/renovate.yaml
#                    so Gitea attributes commits to this account.
#   BOT_PASSWORD     Bot password; generated if unset (only needed again to mint tokens)
#   MAKE_ADMIN       true|false                (default: true)
#   SCOPES           JSON array of token scopes (default: Renovate's documented set;
#                    falls back to ["all"] automatically if the server rejects them)

set -euo pipefail

GITEA_URL="${GITEA_URL:-https://gitea.homelab}"
GITEA_URL="${GITEA_URL%/}"
ADMIN_TOKEN="${ADMIN_TOKEN:?Set ADMIN_TOKEN to a Gitea admin personal access token}"
BOT_USERNAME="${BOT_USERNAME:-renovate-bot}"
BOT_FULL_NAME="${BOT_FULL_NAME:-Renovate Bot}"
BOT_EMAIL="${BOT_EMAIL:-renovate-bot@homelab.local}"
MAKE_ADMIN="${MAKE_ADMIN:-true}"
DEFAULT_SCOPES='["write:repository","read:user","write:issue","read:organization","read:package"]'
SCOPES="${SCOPES:-$DEFAULT_SCOPES}"

api() { # api METHOD PATH [JSON_BODY]
	local method="$1" path="$2" body="${3:-}"
	local args=(-sS -X "$method" -o /tmp/renovate-bot-resp.json -w '%{http_code}'
		-H "Authorization: token $ADMIN_TOKEN" -H "Content-Type: application/json")
	[ -n "$body" ] && args+=(-d "$body")
	curl "${args[@]}" "$GITEA_URL/api/v1$path"
}

api_basic() { # api_basic METHOD PATH JSON_BODY USER PASS
	local method="$1" path="$2" body="$3" user="$4" pass="$5"
	curl -sS -X "$method" -o /tmp/renovate-bot-resp.json -w '%{http_code}' \
		-u "$user:$pass" -H "Content-Type: application/json" -d "$body" \
		"$GITEA_URL/api/v1$path"
}

echo "==> Checking for existing user '$BOT_USERNAME' on $GITEA_URL"
code=$(api GET "/users/$BOT_USERNAME")
if [ "$code" = "200" ]; then
	echo "    User already exists; skipping creation."
	BOT_EXISTS=true
else
	BOT_EXISTS=false
fi

if [ "$BOT_EXISTS" = false ]; then
	if [ -z "${BOT_PASSWORD:-}" ]; then
		BOT_PASSWORD="$(head -c 24 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 24)"
		echo "    Generated password (save it if you need to mint more tokens later): $BOT_PASSWORD"
	fi
	echo "==> Creating user '$BOT_USERNAME'"
	code=$(api POST /admin/users "{\"username\":\"$BOT_USERNAME\",\"email\":\"$BOT_EMAIL\",\"password\":\"$BOT_PASSWORD\",\"must_change_password\":false,\"send_notify\":false}")
	if [ "$code" != "201" ]; then
		echo "    FAILED ($code): $(cat /tmp/renovate-bot-resp.json)" >&2
		exit 1
	fi
	echo "    Created."
fi

# Set the display name (always) and admin flag (unless MAKE_ADMIN=false).
name_json=$(python3 -c 'import json,sys; print(json.dumps({"full_name": sys.argv[1]}))' "$BOT_FULL_NAME")
if [ "$MAKE_ADMIN" = "true" ]; then
	name_json=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d["admin"]=True; print(json.dumps(d))' "$name_json")
fi
echo "==> Updating profile for '$BOT_USERNAME' (full_name=$BOT_FULL_NAME, admin=$MAKE_ADMIN)"
code=$(api PATCH "/admin/users/$BOT_USERNAME" "$name_json")
if [ "$code" = "200" ]; then
	[ "$MAKE_ADMIN" = "true" ] && echo "    Admin granted (access to all current and future repos)."
else
	echo "    WARNING: profile update returned $code: $(cat /tmp/renovate-bot-resp.json)" >&2
	echo "    Set it manually: Site Administration -> User Accounts -> $BOT_USERNAME." >&2
fi

echo "==> Minting access token for '$BOT_USERNAME'"
if [ "$BOT_EXISTS" = true ] && [ -z "${BOT_PASSWORD:-}" ]; then
	cat >&2 <<'EOF'
    The user already existed and BOT_PASSWORD is unset, so a token cannot be
    minted non-interactively (token creation uses basic auth). Re-run with
    BOT_PASSWORD=<the bot's password>, or create the token in the UI:
      bot login -> Settings -> Applications -> Generate New Token
EOF
	exit 1
fi

code=$(api_basic POST "/users/$BOT_USERNAME/tokens" \
	"{\"name\":\"renovate\",\"scopes\":$SCOPES}" "$BOT_USERNAME" "$BOT_PASSWORD")
if [ "$code" != "201" ]; then
	echo "    Granular scopes rejected ($code); retrying with [\"all\"]..."
	code=$(api_basic POST "/users/$BOT_USERNAME/tokens" \
		'{"name":"renovate","scopes":["all"]}' "$BOT_USERNAME" "$BOT_PASSWORD")
fi
if [ "$code" != "201" ]; then
	echo "    FAILED ($code): $(cat /tmp/renovate-bot-resp.json)" >&2
	exit 1
fi
BOT_TOKEN="$(python3 -c 'import json,sys; print(json.load(open("/tmp/renovate-bot-resp.json"))["sha1"])')"

echo
echo "==> Done."
echo "    1. Store this as the RENOVATE_TOKEN repo secret (Settings -> Actions -> Secrets):"
echo "       $BOT_TOKEN"
