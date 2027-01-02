#!/usr/bin/env bash
# Configure the host-level services that run directly on the Proxmox VE node:
#   - scrutiny collector (needs direct access to physical disks for SMART)
#   - NUT/UPS stack (owns the USB UPS device and powers off guests + node)
#   - Proxmox VE ACME TLS certificate (Cloudflare DNS-01 for pve.puccia.org)
#   - WireGuard overlay route (10.0.0.0/24 via 10.0.46.221 on vmbr1)
#
# Run from the repository root (on builder or any host with SSH + sops access):
#   ./scripts/setup-proxmox-node.sh [all|scrutiny|nut|acme|route]
#
# Optional env vars:
#   NODE_IP             Proxmox node IP/host (default: 10.0.46.1)
#   SSH_KEY             SSH identity file (default: ~/.ssh/puccia.key if present)
#   SCRUTINY_VERSION    Scrutiny collector release version (default: 0.10.0)
#   SCRUTINY_ENDPOINT   Scrutiny web API URL (default: http://10.0.46.209:8080)
#   ACME_EMAIL          ACME account contact email (default: certs@puccia.org)
#   CF_ZONE_ID          Cloudflare zone ID for puccia.org (auto-detected if unset)
#   SOPS_AGE_KEY_FILE   Age key for decrypting secrets/nut.yaml and hosts/caddy/secrets.yaml
set -euo pipefail

MODE="${1:-all}"
NODE_IP="${NODE_IP:-10.0.46.1}"
SCRUTINY_VERSION="${SCRUTINY_VERSION:-0.10.0}"
SCRUTINY_ENDPOINT="${SCRUTINY_ENDPOINT:-http://10.0.46.209:8080}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new)
if [ -n "${SSH_KEY:-}" ]; then
  SSH_OPTS+=(-i "$SSH_KEY")
elif [ -f "${HOME}/.ssh/puccia.key" ]; then
  SSH_OPTS+=(-i "${HOME}/.ssh/puccia.key")
fi

ssh_node() { ssh "${SSH_OPTS[@]}" "root@${NODE_IP}" "$@"; }
scp_node() { scp "${SSH_OPTS[@]}" "$@"; }

sops_decrypt() {
  local file="$1"
  local extract="$2"
  local key_file="${SOPS_AGE_KEY_FILE:-${HOME}/.config/sops/age/keys.txt}"
  if command -v sops >/dev/null 2>&1; then
    SOPS_AGE_KEY_FILE="$key_file" sops -d --extract "$extract" "$file"
  else
    SOPS_AGE_KEY_FILE="$key_file" nix shell nixpkgs#sops -c sops -d --extract "$extract" "$file"
  fi
}

setup_scrutiny() {
  echo "==> Installing scrutiny collector v${SCRUTINY_VERSION} on ${NODE_IP}..."
  local url="https://github.com/AnalogJ/scrutiny/releases/download/v${SCRUTINY_VERSION}/scrutiny-collector-metrics-linux-amd64"
  local cron_line="0 0 * * * root PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64 run --config /opt/scrutiny/config/collector.yaml >/dev/null 2>&1"

  ssh_node "set -euo pipefail
    mkdir -p /opt/scrutiny/bin /opt/scrutiny/config
    current=\$(/opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64 version 2>/dev/null || true)
    if echo \"\$current\" | grep -q 'linux\\.amd64-${SCRUTINY_VERSION}'; then
      echo 'scrutiny collector ${SCRUTINY_VERSION} already installed.'
    else
      curl -fL --progress-bar -o /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64.tmp '${url}'
      chmod 0755 /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64.tmp
      mv /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64.tmp /opt/scrutiny/bin/scrutiny-collector-metrics-linux-amd64
    fi
    cat > /opt/scrutiny/config/collector.yaml <<'CFG'
version: 1
host:
  id: \"\"
devices:
  - device: /dev/sdb
    ignore: true
api:
  endpoint: \"${SCRUTINY_ENDPOINT}\"
CFG
    cat > /etc/cron.d/scrutiny-collector <<'CRON'
${cron_line}
CRON
    chmod 0644 /etc/cron.d/scrutiny-collector
    # Remove legacy root crontab entry if present to avoid running twice.
    if crontab -l 2>/dev/null | grep -q 'scrutiny-collector-metrics-linux-amd64'; then
      crontab -l 2>/dev/null | grep -v 'scrutiny-collector-metrics-linux-amd64' | crontab - || true
    fi
  "
  echo "==> scrutiny collector ready (cron: /etc/cron.d/scrutiny-collector)."
}

setup_nut() {
  echo "==> Configuring NUT/UPS stack on ${NODE_IP}..."
  local tmpdir
  tmpdir="$(mktemp -d)"
  # Expand $tmpdir now so the EXIT trap still cleans up after this function returns.
  # shellcheck disable=SC2064
  trap "rm -rf -- '${tmpdir}'" EXIT
  chmod 0700 "$tmpdir"

  local pw pw_escaped peanut_pw peanut_pw_escaped
  pw="$(sops_decrypt "${REPO_ROOT}/secrets/nut.yaml" '["admin_password"]')"
  pw_escaped="$(printf '%s' "$pw" | sed -e 's/[\/&|]/\\&/g')"
  peanut_pw="$(sops_decrypt "${REPO_ROOT}/secrets/nut.yaml" '["peanut_password"]')"
  peanut_pw_escaped="$(printf '%s' "$peanut_pw" | sed -e 's/[\/&|]/\\&/g')"

  sed -e "s|CHANGEME|${pw_escaped}|g" -e "s|PEANUT_PASSWORD|${peanut_pw_escaped}|g" \
    "${REPO_ROOT}/nut/upsd.users" > "${tmpdir}/upsd.users"
  sed "s|CHANGEME|${pw_escaped}|g" "${REPO_ROOT}/nut/upsmon.conf" > "${tmpdir}/upsmon.conf"
  chmod 0600 "${tmpdir}/upsd.users" "${tmpdir}/upsmon.conf"

  scp_node \
    "${REPO_ROOT}/nut/nut.conf" \
    "${REPO_ROOT}/nut/ups.conf" \
    "${REPO_ROOT}/nut/upsd.conf" \
    "${REPO_ROOT}/nut/upssched.conf" \
    "${REPO_ROOT}/nut/upssched-cmd" \
    "${tmpdir}/upsd.users" \
    "${tmpdir}/upsmon.conf" \
    "root@${NODE_IP}:/etc/nut/"
  scp_node "${REPO_ROOT}/nut/proxmox-ups-shutdown.sh" "root@${NODE_IP}:/usr/local/bin/proxmox-ups-shutdown.sh"
  scp_node "${REPO_ROOT}/nut/ups-battery-test.sh" "root@${NODE_IP}:/usr/local/bin/ups-battery-test.sh"

  ssh_node "set -euo pipefail
    chown root:nut /etc/nut/upsd.users /etc/nut/upsmon.conf
    chmod 0640 /etc/nut/upsd.users /etc/nut/upsmon.conf
    chmod 0755 /etc/nut/upssched-cmd /usr/local/bin/proxmox-ups-shutdown.sh /usr/local/bin/ups-battery-test.sh
    cat > /etc/cron.d/ups-battery-test <<'CRON'
0 3 1 * * root /usr/local/bin/ups-battery-test.sh
CRON
    chmod 0644 /etc/cron.d/ups-battery-test
    systemctl enable nut-driver@apc.service nut-server.service nut-monitor.service
    systemctl restart nut-driver@apc.service nut-server.service nut-monitor.service || true
    admin_pw=\$(awk '\$1 == \"MONITOR\" { print \$5; exit }' /etc/nut/upsmon.conf)
    for _ in \$(seq 1 15); do
      st=\$(upsc apc@localhost ups.status 2>/dev/null || true)
      if [ -n \"\$st\" ] && [ \"\$st\" != \"WAIT\" ]; then
        if upsrw -u admin -p \"\$admin_pw\" -s driver.flag.allow_killpower=1 apc@localhost >/dev/null 2>&1; then
          break
        fi
      fi
      sleep 1
    done
  "
  echo "==> NUT/UPS stack configured and running."
}

setup_acme() {
  echo "==> Configuring Cloudflare ACME TLS on ${NODE_IP}..."
  local acme_email="${ACME_EMAIL:-certs@puccia.org}"
  local directory="https://acme-v02.api.letsencrypt.org/directory"
  local token zone_id tos

  token="$(sops_decrypt "${REPO_ROOT}/hosts/caddy/secrets.yaml" '["cloudflare_acme"]')"
  zone_id="${CF_ZONE_ID:-$(curl -fsS -H "Authorization: Bearer ${token}" \
    "https://api.cloudflare.com/client/v4/zones?name=puccia.org" \
    | sed -n 's/.*"result":\[{"id":"\([^"]*\)".*/\1/p')}"
  if [ -z "$zone_id" ]; then
    echo "error: failed to detect Cloudflare Zone ID for puccia.org" >&2
    exit 1
  fi

  tos="$(curl -fsS "$directory" | sed -n 's/.*"termsOfService":"\([^"]*\)".*/\1/p')"
  if [ -z "$tos" ]; then
    echo "error: failed to read Let's Encrypt termsOfService URL" >&2
    exit 1
  fi

  ssh_node "set -euo pipefail
    if ! pvenode acme account list 2>/dev/null | grep -q 'default'; then
      pvesh create /cluster/acme/account \
        --name default \
        --contact '${acme_email}' \
        --directory '${directory}' \
        --tos_url '${tos}'
    fi
  "

  printf 'CF_Token=%s\nCF_Zone_ID=%s\n' "$token" "$zone_id" \
    | ssh_node "set -euo pipefail
      tmp=\$(mktemp)
      trap \"rm -f -- '\${tmp}'\" EXIT
      chmod 0600 \"\$tmp\"
      cat > \"\$tmp\"
      if pvenode acme plugin list 2>/dev/null | grep -q 'cloudflare'; then
        pvenode acme plugin set cloudflare --data \"\$tmp\" --validation-delay 30
      else
        pvenode acme plugin add dns cloudflare --api cf --data \"\$tmp\" --validation-delay 30
      fi
      rm -f \"\$tmp\"
      pvenode config set \
        --acme account=default \
        --acmedomain0 pve.puccia.org,plugin=cloudflare
      pvenode acme cert order
    "
  echo "==> Proxmox VE ACME TLS ready (pve.puccia.org)."
}

setup_route() {
  echo "==> Configuring static route 10.0.0.0/24 via 10.0.46.221 on ${NODE_IP}..."
  ssh_node "set -euo pipefail
    cat > /etc/systemd/system/wireguard-overlay-route.service <<'UNIT'
[Unit]
Description=Route WireGuard overlay (10.0.0.0/24) via CT 221 (wireguard)
After=networking.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/ip route replace 10.0.0.0/24 via 10.0.46.221 dev vmbr1
ExecStop=/sbin/ip route del 10.0.0.0/24 via 10.0.46.221 dev vmbr1

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now wireguard-overlay-route.service
    ip route show 10.0.0.0/24
  "
  echo "==> WireGuard overlay route ready."
}

case "$MODE" in
  all)
    setup_scrutiny
    setup_nut
    setup_acme
    setup_route
    ;;
  scrutiny)
    setup_scrutiny
    ;;
  nut)
    setup_nut
    ;;
  acme)
    setup_acme
    ;;
  route)
    setup_route
    ;;
  *)
    echo "usage: $0 [all|scrutiny|nut|acme|route]" >&2
    exit 1
    ;;
esac
