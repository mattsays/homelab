# Current state — baseline before the NixOS migration

This directory describes the homelab **as it is today**, not as it should be. It
is the reference used to prove that a migration moved everything it was supposed
to move, and to answer "what was there before?" after a container is rebuilt.

- **Measured:** 2026-11-29
- **Host:** Proxmox VE 9.0.3, single node `puccia`, 37 LXC containers
- **Repository state:** tag `pre-nixos-2026-11`, branch `nixos`
- **Method:** read-only SSH to the node (`dmidecode`, `lspci`, `lsblk`, `lvs`,
  `pct config`, `pct exec … df`, `iptables -S`, `smartctl`), repository
  inspection, and an interview with the owner for everything software cannot
  observe.

## Conventions

| Marker | Meaning |
| --- | --- |
| *(no marker)* | measured on 2026-11-29 |
| **owner** | reported by the owner, not verifiable from the system |
| `[to verify]` | needs a physical or manual check |
| `not stated` | the owner did not say; do not assume either way |

## Documents

| File | Contents |
| --- | --- |
| [hardware.md](hardware.md) | machine, CPU, RAM, disks and their health, UPS, planned expansion |
| [network.md](network.md) | bridges, IP plan, DNS, public ingress, VPN overlays |
| [proxmox.md](proxmox.md) | storage layout and thin-pool accounting, backups, templates, risks |
| [services.md](services.md) | all 37 containers: state, resources, data mounts, IaC coverage, usage |
| [dependencies.md](dependencies.md) | auth, TLS, internal dependency graph, external services, secrets locations |

## What is deliberately absent

- Any secret **value**. Only the location is recorded. Cloudflare tokens, PBS
  encryption keys, API tokens and per-service `.env` files stay where they are.
- The physical network: ISP, FRITZ!Box configuration, switches, access points and
  VLANs are out of scope by owner decision.
- Maintenance windows and household usage patterns.

## Refreshing this baseline

The numbers age. If more than a few weeks pass before the migration starts,
re-run at least:

```bash
ssh root@10.0.46.1 'pvesm status; lvs -o lv_name,lv_size,data_percent -S "vg_name=pve"'
ssh root@10.0.46.1 'pct list; cat /etc/pve/storage.cfg'
```

The most perishable facts are the free space figures, the PBS occupancy and the
container states. The dependency graph and the hardware inventory change far more
slowly.
