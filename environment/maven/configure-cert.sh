#!/bin/bash

# Script to add the Homelab Step CA root certificate to Java cacerts.
# JDKs are installed/managed by SDKMAN!
# Usage: ./configure-cert.sh

set -euo pipefail

STEP_CA_URL="${STEP_CA_URL:-https://ca.homelab}"
TMP_DIR="$(mktemp -d)"
CERT_FILE="$TMP_DIR/homelab-root.pem"
CERT_ALIAS="homelab-root"

trap 'rm -rf "$TMP_DIR"' EXIT

# Fetch certificate to temp directory
echo "Fetching root certificate from $STEP_CA_URL..."
curl -fsSL "${STEP_CA_URL}/roots.pem" -o "$CERT_FILE"

# Remove existing alias if present so the script can be re-run safely
keytool -delete -cacerts -alias "$CERT_ALIAS" -storepass changeit >/dev/null 2>&1 || true

# Import certificate
echo "Importing certificate to Java keystore as alias: $CERT_ALIAS"
keytool -importcert -cacerts -alias "$CERT_ALIAS" -file "$CERT_FILE" -storepass changeit -noprompt
