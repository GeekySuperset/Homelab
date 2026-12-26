#!/bin/bash
# Deploy K3s cluster configuration and install or restart K3s.
#
# - Fresh node: installs config.yaml and registries.yaml into
#   /etc/rancher/k3s/, then runs the K3s installer.
# - Existing node: installs the same files, then restarts k3s.
#
# coredns-custom.yaml is deployed to the k3s manifest directory when the
# PIHOLE_IP environment variable is set (it replaces the <PIHOLE_IP>
# placeholder in the file). Traefik CRDs are downloaded into the same
# directory at $TRAEFIK_VERSION.
#
# Usage: sudo PIHOLE_IP=<ip> ./setup.sh [-h]

set -euo pipefail

K3S_CONFIG_DIR="/etc/rancher/k3s"
K3S_SERVICE="/etc/systemd/system/k3s.service"
K3S_KUBECONFIG="/etc/rancher/k3s/k3s.yaml"
ROOT_CA_CERT="/usr/local/share/ca-certificates/homelab-root.crt"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Keep in sync with the traefik image in
# stacks/core-infra/traefik/docker-compose.yaml (Renovate bumps the
# image; bump this manually to match).
TRAEFIK_VERSION="v3.8.1"

MANIFESTS_DIR="/var/lib/rancher/k3s/server/manifests"

usage() {
	cat <<EOF
Usage: PIHOLE_IP=<ip> $0 [-h]

Deploy kubernetes/k3s/{config,registries}.yaml to $K3S_CONFIG_DIR and
coredns-custom.yaml to $MANIFESTS_DIR (requires PIHOLE_IP), then install
K3s (fresh node) or restart it (existing install).

Environment:
  PIHOLE_IP    Pi-hole address substituted for <PIHOLE_IP> in
               coredns-custom.yaml; manifest is skipped if unset

Options:
  -h, --help    Show this help message
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "Unknown option: $1" >&2
		usage >&2
		exit 1
		;;
	esac
done

if [ "$EUID" -ne 0 ]; then
	echo "This script must be run as root or with sudo."
	exit 1
fi

# The step-ca root certificate must exist before containerd reads
# registries.yaml, or pulls from zot.homelab will fail TLS verification.
if [ ! -f "$ROOT_CA_CERT" ]; then
	echo "ERROR: root certificate not found at $ROOT_CA_CERT. Please install it first, then re-run this script." >&2
	exit 1
fi

echo "Installing K3s configuration files..."
install -d -m 700 "$K3S_CONFIG_DIR"
for file in config.yaml registries.yaml; do
	install -m 600 "$SCRIPT_DIR/$file" "$K3S_CONFIG_DIR/$file"
	echo "  $K3S_CONFIG_DIR/$file"
done

# CoreDNS override for the homelab zone, applied by the k3s deploy
# controller from the manifests directory.
install -d -m 700 "$MANIFESTS_DIR"
if [ -f "$SCRIPT_DIR/coredns-custom.yaml" ]; then
	if [ -n "${PIHOLE_IP:-}" ]; then
		sed "s/<PIHOLE_IP>/${PIHOLE_IP}/g" "$SCRIPT_DIR/coredns-custom.yaml" \
			>"$MANIFESTS_DIR/coredns-custom.yaml"
		chmod 644 "$MANIFESTS_DIR/coredns-custom.yaml"
		echo "  $MANIFESTS_DIR/coredns-custom.yaml (PIHOLE_IP=$PIHOLE_IP)"
	else
		echo "NOTE: PIHOLE_IP is not set; skipping coredns-custom.yaml." >&2
		echo "      Re-run with PIHOLE_IP=<ip> to deploy the homelab DNS override." >&2
	fi
fi

# Traefik CRDs (IngressRoute, Middleware, etc.) for the Docker Traefik's
# kubernetesCRD provider.
if command -v curl >/dev/null 2>&1; then
	curl -sfL "https://raw.githubusercontent.com/traefik/traefik/${TRAEFIK_VERSION}/docs/content/reference/dynamic-configuration/kubernetes-crd-definition-v1.yml" \
		>"$MANIFESTS_DIR/traefik-crds.yaml"
	chmod 644 "$MANIFESTS_DIR/traefik-crds.yaml"
	echo "  $MANIFESTS_DIR/traefik-crds.yaml (traefik $TRAEFIK_VERSION)"
else
	echo "NOTE: curl not found; skipping Traefik CRDs." >&2
fi

if [ -f "$K3S_SERVICE" ] || command -v k3s >/dev/null 2>&1; then
	echo "Existing K3s installation detected; restarting k3s..."
	systemctl restart k3s
else
	if ! command -v curl >/dev/null 2>&1; then
		echo "curl is required to install K3s." >&2
		exit 1
	fi
	echo "Installing K3s..."
	curl -sfL https://get.k3s.io | sh -
fi

# Wait for the node to become ready (best effort; kubectl ships with k3s).
if command -v kubectl >/dev/null 2>&1; then
	echo "Waiting for node to become ready..."
	export KUBECONFIG="$K3S_KUBECONFIG"
	if kubectl wait --for=condition=Ready nodes --all --timeout=120s; then
		kubectl get nodes
	else
		echo "Timed out waiting for node readiness; check: journalctl -u k3s" >&2
		exit 1
	fi
else
	echo "kubectl not found on PATH; verify manually with: KUBECONFIG=$K3S_KUBECONFIG kubectl get nodes"
fi

echo "Done."
