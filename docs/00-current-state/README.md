# Current state — baseline before the NixOS migration

This directory describes the homelab **as it is today**, not as it should be. It
is the reference used to prove that a migration moved everything it was supposed
to move, and to answer "what was there before?" after a container is rebuilt.

- **Measured:** 2026-11-29
- **Host:** Proxmox VE 9.0.3, single node `puccia`, 36 LXC containers
  (38 before the cleanup)
- **Repository state:** tag `pre-nixos-2026-11`, branch `nixos`
- **Method:** read-only SSH to the node (`dmidecode`, `lspci`, `lsblk`, `lvs`,
  `pct config`, `pct exec … df`, `iptables -S`, `smartctl`), repository
  inspection, and an interview with the owner for everything software cannot
  observe.

## Changes applied on the same day

The baseline was taken and then partially cleaned up on 2026-11-29. The
documents describe the state **after** these operations, unless stated otherwise:

| Change | Effect |
| --- | --- |
| Two orphan thin volumes removed (`vm-105-disk-2`, `vm-105-disk-1`) | ~35 GB |
| CT 115 `scrapy` and CT 137 `netboot` destroyed (unbootable: dead `big_data` storage) | ~1.7 GB |
| Dead `unused0` storage references removed from CT 119 and CT 124 | — |
| `pct fstrim` on every container | ~110 GB returned to the thin pool |
| Nine routeless CNAMEs removed from Pi-hole | names now NXDOMAIN |
| Nine dead routes removed from Caddy (all but `firefox`) | 47 site blocks left |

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
| [services.md](services.md) | all 36 containers: state, resources, data mounts, IaC coverage, usage |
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
