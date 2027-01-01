#!/bin/bash
set -u

# Prevent concurrent executions if triggered more than once.
exec 9>/run/proxmox-ups-shutdown.lock
flock -n 9 || exit 0

NODE="$(hostname -s)"
logger "NUT: Stopping all VMs and containers on ${NODE} (respecting startup order)"

# stopall shuts down guests in reverse startupOrder (parallel per tier) and
# waits until all shutdown tasks complete or hit the timeout.
pvesh create "/nodes/${NODE}/stopall" --timeout 60 --force-stop 1 || \
  logger "NUT: pvesh stopall returned non-zero; proceeding with host poweroff"

sync
logger "NUT: Shutting down Proxmox host"
/sbin/shutdown -h now
