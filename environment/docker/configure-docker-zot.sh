#!/bin/bash

# Configure Docker and containerd to use Zot as registry proxy/mirror
# Usage: sudo ./configure-docker-zot.sh

set -euo pipefail

# Check if running as root
if [ "$EUID" -ne 0 ]; then
	echo "This script must be run as root or with sudo."
	echo "Please run: sudo $0"
	exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_DIR="$SCRIPT_DIR"
SYSTEM_CA_CERT="/usr/local/share/ca-certificates/homelab-root.crt"
ZOT_CERTS_DIR="/etc/docker/certs.d/zot.homelab"
DOCKER_DAEMON_JSON="/etc/docker/daemon.json"
CONTAINERD_CERTS_DIR="/etc/containerd/certs.d"

echo "=== Configuring Docker and containerd for Zot registry ==="
echo ""

# Step 1: Copy root certificate to Docker certs.d directory
if [ ! -f "$SYSTEM_CA_CERT" ]; then
	echo "Error: Root certificate not found at $SYSTEM_CA_CERT"
	exit 1
fi

echo "Step 1: Copying root certificate to Docker certs.d..."
mkdir -p "$ZOT_CERTS_DIR"
cp "$SYSTEM_CA_CERT" "${ZOT_CERTS_DIR}/ca.crt"
echo "  Copied to: ${ZOT_CERTS_DIR}/ca.crt"
echo ""

# Step 2: Copy daemon.json
echo "Step 2: Configuring Docker daemon..."
if [ ! -f "${TEMPLATE_DIR}/daemon.json" ]; then
	echo "Error: daemon.json template not found: ${TEMPLATE_DIR}/daemon.json"
	exit 1
fi

# Backup existing daemon.json if it exists
if [ -f "$DOCKER_DAEMON_JSON" ]; then
	echo "  Backing up existing daemon.json..."
	cp "$DOCKER_DAEMON_JSON" "${DOCKER_DAEMON_JSON}.backup.$(date +%Y%m%d_%H%M%S)"
fi

# Create /etc/docker directory if it doesn't exist
mkdir -p /etc/docker

# Copy the template to the Docker daemon configuration
cp "${TEMPLATE_DIR}/daemon.json" "$DOCKER_DAEMON_JSON"
echo "  Copied to: $DOCKER_DAEMON_JSON"
echo ""

# Step 3: Configure Docker certs.d hosts.toml files (for containerd snapshotter)
echo "Step 3: Configuring Docker certs.d hosts.toml files..."
DOCKER_CERTS_DIR="/etc/docker/certs.d"
mkdir -p "$DOCKER_CERTS_DIR"

# Check if hosts.toml files exist
SH_FILES=$(find "$TEMPLATE_DIR" -name "*hosts.toml" -type f 2>/dev/null || true)
if [ -z "$SH_FILES" ]; then
	echo "  No hosts.toml files found in $TEMPLATE_DIR"
else
	copied_count=0
	for toml_file in "$TEMPLATE_DIR"/*hosts.toml; do
		[ -f "$toml_file" ] || continue

		# Extract registry name from filename
		filename=$(basename "$toml_file")

		# Determine target directory name based on filename
		case "$filename" in
		docker_io_hosts.toml)
			target_registry="docker.io"
			;;
		ghcr_io_hosts.toml)
			target_registry="ghcr.io"
			;;
		quay_io_hosts.toml)
			target_registry="quay.io"
			;;
		registry_k8s_io_hosts.toml)
			target_registry="registry.k8s.io"
			;;
		mcr_microsoft_com_hosts.toml)
			target_registry="mcr.microsoft.com"
			;;
		registry_access_redhat_com_hosts.toml)
			target_registry="registry.access.redhat.com"
			;;
		*)
			# Generic case: convert underscores to dots
			target_registry=$(echo "$filename" | sed 's/_hosts.toml$//' | tr '_' '.')
			;;
		esac

		# Create target directory for this registry
		target_dir="${DOCKER_CERTS_DIR}/${target_registry}"
		mkdir -p "$target_dir"

		# Copy the hosts.toml file
		target_file="${target_dir}/hosts.toml"
		cp "$toml_file" "$target_file"
		echo "  Configured ${target_registry}: $target_file"
		copied_count=$((copied_count + 1))
	done

	echo "  Configured $copied_count registry hosts.toml files"
fi
echo ""

# Step 4: Configure containerd hosts.toml files
echo "Step 4: Configuring containerd hosts.toml files..."
mkdir -p "$CONTAINERD_CERTS_DIR"

# Check if hosts.toml files exist
SH_FILES=$(find "$TEMPLATE_DIR" -name "*hosts.toml" -type f 2>/dev/null || true)
if [ -z "$SH_FILES" ]; then
	echo "  No hosts.toml files found in $TEMPLATE_DIR"
else
	copied_count=0
	for toml_file in "$TEMPLATE_DIR"/*hosts.toml; do
		[ -f "$toml_file" ] || continue

		# Extract registry name from filename
		filename=$(basename "$toml_file")

		# Determine target directory name based on filename
		case "$filename" in
		docker_io_hosts.toml)
			target_registry="docker.io"
			;;
		ghcr_io_hosts.toml)
			target_registry="ghcr.io"
			;;
		quay_io_hosts.toml)
			target_registry="quay.io"
			;;
		registry_k8s_io_hosts.toml)
			target_registry="registry.k8s.io"
			;;
		mcr_microsoft_com_hosts.toml)
			target_registry="mcr.microsoft.com"
			;;
		registry_access_redhat_com_hosts.toml)
			target_registry="registry.access.redhat.com"
			;;
		*)
			# Generic case: convert underscores to dots
			target_registry=$(echo "$filename" | sed 's/_hosts.toml$//' | tr '_' '.')
			;;
		esac

		# Create target directory for this registry
		target_dir="${CONTAINERD_CERTS_DIR}/${target_registry}"
		mkdir -p "$target_dir"

		# Copy the hosts.toml file
		target_file="${target_dir}/hosts.toml"
		cp "$toml_file" "$target_file"
		echo "  Configured ${target_registry}: $target_file"
		copied_count=$((copied_count + 1))
	done

	echo "  Configured $copied_count registry hosts.toml files"
fi
echo ""

# Step 5: Restart Docker
echo "Step 5: Restarting Docker..."
if systemctl is-active --quiet docker; then
	systemctl restart docker
	echo "  Docker restarted successfully."
else
	echo "  Docker is not running. Starting Docker..."
	systemctl start docker
	echo "  Docker started."
fi
echo ""

# Step 6: Restart containerd if it's running
echo "Step 6: Checking containerd..."
if systemctl is-active --quiet containerd; then
	echo "  Restarting containerd to apply hosts.toml configuration..."
	systemctl restart containerd
	echo "  containerd restarted successfully."
else
	echo "  containerd is not running. Skipping restart."
fi
echo ""
