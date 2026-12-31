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
BRIDGE="${BRIDGE:-vmbr0}"
CORES="${CORES:-4}"
MEMORY="${MEMORY:-8192}"
SWAP="${SWAP:-8192}"
DISK_SIZE="${DISK_SIZE:-50}"
STORAGE="${STORAGE:-local-lvm}"
REPO_SLUG="${REPO_SLUG:-mattsays/homelab}"
TEMPLATE_DIR="${TEMPLATE_DIR:-/var/lib/vz/template/cache}"
TEMPLATE_NAME="${TEMPLATE_NAME:-nixos-image-lxc-proxmox-26.11.20261201.3fa8acb-harmonia-x86_64-linux.tar.xz}"
TEMPLATE_URL="${TEMPLATE_URL:-}"
REPO_URL="${REPO_URL:-https://github.com/${REPO_SLUG}.git}"

if ! command -v pct >/dev/null 2>&1; then
  echo "error: this script must be run on a Proxmox VE node (pct not found)." >&2
  exit 1
fi

TEMPLATE_PATH="${TEMPLATE_DIR}/${TEMPLATE_NAME}"
if [ ! -f "$TEMPLATE_PATH" ]; then
  if [ -z "$TEMPLATE_URL" ]; then
    echo "==> Resolving latest NixOS base template from GitHub Releases..."
    api_url="https://api.github.com/repos/${REPO_SLUG}/releases/latest"
    latest_url="$(curl -fsSL "$api_url" 2>/dev/null | grep -oE '"browser_download_url": *"[^"]+\.tar\.xz"' | head -n 1 | cut -d'"' -f4 || true)"
    if [ -n "$latest_url" ]; then
      TEMPLATE_URL="$latest_url"
      TEMPLATE_NAME="$(basename "$TEMPLATE_URL")"
      TEMPLATE_PATH="${TEMPLATE_DIR}/${TEMPLATE_NAME}"
    else
      TEMPLATE_URL="https://github.com/${REPO_SLUG}/releases/latest/download/${TEMPLATE_NAME}"
    fi
  fi
fi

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

cat <<EOF

==> Done! Container ${VMID} (${HOSTNAME}) is ready at ${IP}.

Next steps (secrets are never stored in this script):
  1. Copy your SSH deploy key (e.g. puccia.key) and ~/.ssh/config to root@${IP}:/root/.ssh/
  2. Copy secrets/keys.nix to root@${IP}:/root/homelab/secrets/keys.nix (chmod 600)
  3. (Optional) Copy your sops age key to root@${IP}:/root/.config/sops/age/keys.txt (chmod 600)
  4. Apply builder and the rest of the fleet from builder:
       ssh root@${IP}
       cd /root/homelab
       nix run github:zhaofengli/colmena -- apply --on builder --impure
       colmena apply --on @active

EOF
