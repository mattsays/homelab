#!/usr/bin/env bash
# Bootstrap the homelab `builder` LXC container on a Proxmox VE node.
#
# Usage on the Proxmox node:
#   curl -fsSL https://raw.githubusercontent.com/mattsays/homelab/main/scripts/install.sh | bash
#
# Optional overrides (env vars):
#   TEMPLATE_URL   Override the GitHub Release URL for the NixOS base LXC tarball
#   TEMPLATE_NAME  Filename inside /var/lib/vz/template/cache/
#   REPO_SLUG      GitHub owner/repo (default: mattsays/homelab)
#   REPO_URL       Git repository to clone into /root/homelab
#   VMID, IP, CIDR, GATEWAY, BRIDGE, CORES, MEMORY, SWAP, DISK_SIZE, STORAGE
set -euo pipefail

VMID="${VMID:-225}"
HOSTNAME="${HOSTNAME:-builder}"
IP="${IP:-10.0.46.225}"
CIDR="${CIDR:-24}"
GATEWAY="${GATEWAY:-10.0.46.1}"
BRIDGE="${BRIDGE:-vmbr1}"
CORES="${CORES:-4}"
MEMORY="${MEMORY:-8192}"
SWAP="${SWAP:-8192}"
DISK_SIZE="${DISK_SIZE:-50}"
STORAGE="${STORAGE:-local-lvm}"
REPO_SLUG="${REPO_SLUG:-mattsays/homelab}"
TEMPLATE_DIR="${TEMPLATE_DIR:-/var/lib/vz/template/cache}"
TEMPLATE_NAME="${TEMPLATE_NAME:-nixos-base-x86_64-linux.tar.xz}"
TEMPLATE_URL="${TEMPLATE_URL:-https://github.com/${REPO_SLUG}/releases/latest/download/${TEMPLATE_NAME}}"
REPO_URL="${REPO_URL:-https://github.com/${REPO_SLUG}.git}"
SCRUTINY_VERSION="${SCRUTINY_VERSION:-0.10.0}"
SCRUTINY_ENDPOINT="${SCRUTINY_ENDPOINT:-http://10.0.46.209:8080}"

if ! command -v pct >/dev/null 2>&1; then
  echo "error: this script must be run on a Proxmox VE node (pct not found)." >&2
  exit 1
fi

TEMPLATE_PATH="${TEMPLATE_DIR}/${TEMPLATE_NAME}"
if [ ! -f "$TEMPLATE_PATH" ]; then
  echo "==> Downloading NixOS base template from ${TEMPLATE_URL}..."
  mkdir -p "$TEMPLATE_DIR"
  if ! curl -fL --progress-bar -o "${TEMPLATE_PATH}.tmp" "$TEMPLATE_URL"; then
    rm -f "${TEMPLATE_PATH}.tmp"
    echo "error: failed to download template from ${TEMPLATE_URL}." >&2
    exit 1
  fi
  mv "${TEMPLATE_PATH}.tmp" "$TEMPLATE_PATH"
fi

if pct status "$VMID" >/dev/null 2>&1; then
  echo "==> Container ${VMID} (${HOSTNAME}) already exists."
else
  echo "==> Creating LXC ${VMID} (${HOSTNAME}) at ${IP}/${CIDR}..."
  pct create "$VMID" "local:vztmpl/${TEMPLATE_NAME}" \
    --hostname "$HOSTNAME" \
    --ostype nixos \
    --unprivileged 1 \
    --features nesting=1 \
    --onboot 1 \
    --cores "$CORES" \
    --memory "$MEMORY" \
    --swap "$SWAP" \
    --rootfs "${STORAGE}:${DISK_SIZE}" \
    --net0 "name=eth0,bridge=${BRIDGE},ip=${IP}/${CIDR},gw=${GATEWAY}" \
    --start 0
fi

if [ "$(pct status "$VMID" | awk '{print $2}')" != "running" ]; then
  echo "==> Starting container ${VMID}..."
  pct start "$VMID"
fi

echo "==> Waiting for container ${VMID} to be ready..."
for _ in $(seq 1 30); do
  if pct exec "$VMID" -- test -x /run/current-system/sw/bin/nix 2>/dev/null; then
    break
  fi
  sleep 2
done

echo "==> Cloning ${REPO_URL} into /root/homelab inside container ${VMID}..."
pct exec "$VMID" -- bash -c "set -euo pipefail
export PATH=/run/current-system/sw/bin:\$PATH
if [ ! -d /root/homelab/.git ]; then
  nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#git -c git clone '${REPO_URL}' /root/homelab
else
  echo '/root/homelab already cloned.'
fi
"

echo "==> Setting up scrutiny collector v${SCRUTINY_VERSION} on Proxmox node..."
mkdir -p /opt/scrutiny/bin /opt/scrutiny/config
if ! /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64 version 2>/dev/null | grep -q "linux\.amd64-${SCRUTINY_VERSION}"; then
  scrutiny_url="https://github.com/AnalogJ/scrutiny/releases/download/v${SCRUTINY_VERSION}/scrutiny-collector-metrics-linux-amd64"
  curl -fL --progress-bar -o /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64.tmp "$scrutiny_url"
  chmod 0755 /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64.tmp
  mv /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64.tmp /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64
fi
cat > /opt/scrutiny/config/collector.yaml <<EOF
version: 1
host:
  id: ""
devices:
  - device: /dev/sdb
    ignore: true
api:
  endpoint: "${SCRUTINY_ENDPOINT}"
EOF
cat > /etc/cron.d/scrutiny-collector <<EOF
0 0 * * * root PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64 run --config /opt/scrutiny/config/collector.yaml >/dev/null 2>&1
EOF
chmod 0644 /etc/cron.d/scrutiny-collector
if crontab -l 2>/dev/null | grep -q 'scrutiny-collector-metrics-linux-amd64'; then
  crontab -l 2>/dev/null | grep -v 'scrutiny-collector-metrics-linux-amd64' | crontab - || true
fi

cat <<EOF

==> Done! Container ${VMID} (${HOSTNAME}) is ready at ${IP}.
    The scrutiny collector (v${SCRUTINY_VERSION}) is installed on this node.

Next steps (secrets are never stored in this script):
  1. Copy your SSH deploy key (e.g. puccia.key) and ~/.ssh/config to root@${IP}:/root/.ssh/
  2. Copy your sops age key to root@${IP}:/root/.config/sops/age/keys.txt (chmod 600)
  3. Apply builder, configure NUT/UPS, and deploy the fleet from builder:
       ssh root@${IP}
       cd /root/homelab
       nix run github:zhaofengli/colmena -- apply --on builder --impure
       ./scripts/setup-proxmox-node.sh nut
       colmena apply --on @active

Note: OpenTofu (nix run .#infra-apply) uses proxmox_password from secrets/homelab.yaml
      (no Proxmox API token needed — device passthrough for tailscale requires root@pam).

EOF
