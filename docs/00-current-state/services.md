# Services

Inventory of all **37** containers, measured on **2026-11-29** from Proxmox and
cross-checked against the repository. "In use" is the owner's assessment from the
interview of the same date; `not stated` means the owner did not mention it.

Legend for **IaC**: `TF` = created by an OpenTofu module in `terraform/main.tf`,
`AN` = configured by a playbook in `ansible/`, `—` = neither (hand made).
A container can be `TF` and `AN`.

## Inventory

| VMID | Name | State | CPU · RAM | Rootfs | Data mount | IaC | Role | In use |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 100 | lldap | running | 1 · 512M | 4G | — | — | LDAP directory, paired with PocketID | yes |
| 101 | pihole | running | 2 · 1G | 5G | — | — | Internal DNS: 8 A records + 67 CNAMEs, most pointing at Caddy | yes |
| 102 | plantit | running | 4 · 2G | 8G | — | TF | Plant tracking | **no** |
| 103 | ntfy | running | 1 · 512M | 2G | — | — | Push notifications | yes |
| 104 | pocketid | running | 2 · 2G | 8G | — | TF+AN | OIDC identity provider | yes |
| 105 | media | running | 4 · 8G | 80G | `data_1tb` 768G `/mnt/data` | TF+AN | *arr stack, Jellyfin, Syncthing, downloads (privileged, NFS client) | yes |
| 106 | pippoquorum | running | 1 · 1G | 8G | — | — | Quorum board (owner: keep) | yes |
| 107 | grafana | running | 2 · 512M | 2G | — | — | Dashboards | **no** (considering Beszel) |
| 108 | influxdb | running | 2 · 2G | 8G | — | — | Time-series DB behind Grafana | **no** |
| 109 | firefox | **stopped** | 1 · 2G | 8G | — | AN | Browser in a container | no |
| 110 | exit | running | 1 · 1G | 8G | — | — | Tailscale exit node | yes |
| 111 | myspeed | running | 1 · 1G | 4G | — | — | LAN speed tracking | not stated |
| 112 | ddns | running | 1 · 2G | 2G | — | — | Cloudflare dynamic DNS updater | yes |
| 114 | apache-couchdb | running | 2 · 2G | 10G | — | — | CouchDB (Obsidian sync) | yes |
| 115 | scrapy | **stopped** | 4 · 2G | 16G | `big_data` **gone** | — | Scraper | **no** (unbootable) |
| 117 | vaultwarden | running | 1 · 512M | 8G | — | TF+AN | Password manager (+ dead `todo`/`parts` routes) | yes |
| 118 | scrutiny | running | 1 · 1G | 8G | — | — | Disk SMART dashboard | not stated |
| 119 | immich | running | 2 · 4G | 32G | `data_ssd` 80G `/mnt/cloud` | TF+AN | Photos | yes · **critical data** |
| 120 | wireguard | running | 1 · 512M | 4G | — | — | Main VPN, `51820/udp` | yes |
| 121 | caddy | running | 1 · 1G | 8G | — | TF+AN | Reverse proxy + wildcard TLS | yes |
| 122 | loki | running | 1 · 2G | 16G | — | AN | Log aggregation | **no** |
| 123 | tailscale | running | 1 · 1G | 8G | — | — | Overlay node | yes |
| 124 | nextcloud | running | 2 · 4G | 32G | `data_ssd` 100G `/mnt/ncdata` | TF+AN | Cloud (AIO) | yes · **critical data** |
| 125 | rustdesk-server | running | 1 · 512M | 8G | — | — | Remote desktop relay | **no** |
| 126 | music | running | 2 · 2G | 16G | `local-lvm` 50G `/mnt/music` | TF+AN | Navidrome, Fiestarr, Aonsoku | **no** |
| 127 | romm | running | 4 · 8G | 56G | `data_1tb` 100G `/mnt/roms` | TF+AN | ROM manager | yes |
| 129 | grocy | running | 1 · 1G | 8G | — | — | Household management | **no** |
| 131 | reactive-resume | running | 2 · 3G | 8G | — | TF+AN | CV builder | **no** |
| 133 | homebox | running | 1 · 1G | 16G | — | TF+AN | Home inventory | yes |
| 134 | spoolman | running | 1 · 1G | 4G | — | TF+AN | 3D filament tracker | **no** |
| 135 | peanut | running | 2 · 4G | 7G | — | TF+AN | PeaNUT web UI for the UPS | yes |
| 136 | reality | running | 1 · 512M | 4G | — | TF+AN | Xray REALITY, **public 443/tcp** | **no** |
| 137 | netboot | **stopped** | 2 · 4G | 8G | `big_data` **gone** | tag only | Netboot server | **no** (unbootable) |
| 138 | singbox | running | 1 · 512M | 4G | — | TF+AN | sing-box / Hysteria2, **public 443/udp** | yes |
| 139 | anki | running | 1 · 1G | 16G | — | TF+AN | Anki sync server | **no** |
| 140 | openchamber | running | 4 · 8G | 32G | — | TF+AN | OpenCode web UI | **no** |
| 141 | tev1 | running | 4 · 8G | 24G | — | TF+AN | Ollama + decision API | **no** (to decommission) |
| 142 | searxng | running | 2 · 2G | 8G | — | TF+AN | Keyless search backend | yes |

Totals: 34 running, 3 stopped; 19 created by an OpenTofu module, 20 with an
Ansible playbook, **16 with neither**. Two containers (129 `grocy`, 137
`netboot`) still carry the `terraform` tag but no longer have a module in
`terraform/main.tf`: they were dropped from the code while the container stayed —
the same drift, in the opposite direction.

## Root filesystem pressure

Measured with `df` inside the container (not the thin-pool view, which is
misleading — see `proxmox.md`):

| Container | Used | Of | % |
| --- | --- | --- | --- |
| 131 reactive-resume | 6.8 GB | 7.8 GB | **93%** |
| 107 grafana | 1.6 GB | 2.0 GB | **89%** |
| 126 music | 11.2 GB | 16 GB | 74% |
| 141 tev1 | 14.5 GB | 24 GB | 64% |
| 119 immich | 19.1 GB | 32 GB | 63% |
| 124 nextcloud | 17.4 GB | 32 GB | 57% |
| 127 romm | 28.0 GB | 56 GB | 52% |
| 105 media | 16.2 GB | 80 GB | 22% |
| 122 loki | 3.3 GB | 16 GB | 22% |

Two of these will fail an upgrade before they fail a boot: Grafana at 89% of a
2 GB rootfs has almost no room for a package upgrade.

## Broken and drifted containers

| Container | Problem |
| --- | --- |
| 115 `scrapy` | `mp0` points at storage `big_data`, removed from `storage.cfg` → cannot start |
| 137 `netboot` | same dead `big_data` mount point |
| 119, 124 | dead `unused0: big_data:...` lines left in the config |
| 102 `plantit` | created by OpenTofu, no playbook, owner does not use it, but it is running and consumes 4 cores / 2 GB |
| 117 `vaultwarden` | Caddy routes `todo.puccia.org:3456` and `parts.puccia.org:80` to it; nothing listens on those ports |
| 136 `reality` | owner does not use it, yet it holds the **public tcp/443** forward |

## Boot order

Set via `startup: order=`:

- **order=0**: 101 pihole, 110 exit, 120 wireguard, 121 caddy, 138 singbox
- **order=1**: 123 tailscale
- **order=2**: 103 ntfy, 107 grafana, 108 influxdb, 124 nextcloud
- **no order** (onboot=1, start order undefined): everything else
- **onboot=0**: 109 firefox
- 115 has no `onboot` at all

The order encodes the real dependency chain: DNS and the proxy first, then the
overlay network, then the applications. Anything that has to "come back by
itself" after a reboot is in this list; a NixOS migration must preserve it.

## Data placement

| Data | Location | Volume | Protected by |
| --- | --- | --- | --- |
| Photos (immich) | `/mnt/cloud` on 119 | `data_ssd` (USB 3.0) | Backblaze + PBS (`mp` is included) |
| Cloud files (nextcloud) | `/mnt/ncdata` on 124 | `data_ssd` (USB 3.0) | Backblaze + PBS |
| Media library | `/mnt/data` on 105 | `data_1tb` (USB 2.0) | **not backed up** (owner's decision) |
| ROMs | `/mnt/roms` on 127 | `data_1tb` | PBS |
| Music | `/mnt/music` on 126 | `local-lvm` | PBS |
| Everything else | container rootfs | `local-lvm` | PBS (except 105, 115) |

The two critical datasets (photos, cloud files) are both on the *same* USB SSD.
That disk is a single point of failure for both, and it is external.
