#!/bin/bash

# Script to add the step-ca root certificate to the OS trust store (Ubuntu/Debian)
# Usage: sudo ./install-root-cert.sh

set -euo pipefail

STEP_CA_URL="${STEP_CA_URL:-https://ca.homelab}"
TMP_DIR="$(mktemp -d)"
CERT_FILE="$TMP_DIR/homelab-root.crt"
CERT_DEST="/usr/local/share/ca-certificates/homelab-root.crt"

# Cleanup temp directory on exit
trap 'rm -rf "$TMP_DIR"' EXIT

# Check if running as root
if [ "$EUID" -ne 0 ]; then
	echo "This script must be run as root or with sudo."
	exit 1
fi

# Check if this is Ubuntu/Debian
if [ ! -f /etc/debian_version ]; then
	echo "This script is designed for Ubuntu/Debian systems."
	exit 1
fi

# Fetch the certificate to temp directory
echo "Fetching root certificate from $STEP_CA_URL..."
curl -fsSLk "${STEP_CA_URL}/roots.pem" -o "$CERT_FILE"

# Copy to system ca-certificates directory
echo "Copying certificate to $CERT_DEST..."
cp "$CERT_FILE" "$CERT_DEST"
chmod 644 "$CERT_DEST"

# Update the trust store
echo "Updating system trust store..."
update-ca-certificates
