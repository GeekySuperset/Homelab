#!/bin/bash

# Script to configure npm to trust the Homelab Step CA root certificate.
# Usage: ./configure-cert.sh

set -euo pipefail

STEP_CA_URL="${STEP_CA_URL:-https://ca.homelab}"
CERT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
CERT_FILE="$CERT_DIR/homelab-root.crt"

# Create cert directory if it doesn't exist
mkdir -p "$CERT_DIR"

# Always fetch fresh certificate
echo "Fetching root certificate from $STEP_CA_URL..."
curl -fsSL "${STEP_CA_URL%/}/roots.pem" -o "$CERT_FILE"

echo "Configuring npm cafile: $CERT_FILE"
npm config set cafile "$CERT_FILE"
