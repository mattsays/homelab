# Media

Four NixOS containers share one library volume: Proxmox mounts it once on the
node (`/srv/media`) and bind-mounts it into each host. Downloads stay confined
behind a WireGuard namespace, while playback runs outside the VPN with Intel
Quick Sync hardware transcoding.

## Hosts

| VMID | Host | IP | Cores | RAM | Root | Role | Services |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 230 | `mediarr` | `10.0.46.230` | 1 | 512 MB | 8 GB | External gateway | SMB (guest, read-only), `tailscaled` |
| 231 | `downloadarr` | `10.0.46.231` | 1 | 1.5 GB | 8 GB | Egress | `nixarr` WireGuard netns, qBittorrent, `qui`, Prowlarr, FlareSolverr |
| 232 | `controllarr` | `10.0.46.232` | 1 | 1 GB | 8 GB | Scheduling | Sonarr, Radarr, Recyclarr, `cross-seed` |
| 233 | `playarr` | `10.0.46.233` | 2 | 3 GB | 16 GB | Playback | Native Silo (`modules/silo`), PostgreSQL 18 (`pgvector`), Redis |

Key constraints:

- **Remote library over tailnet:** a remote peer's library is mounted via NFS
  on `playarr` at ~12 MB/s (~100 Mbit). Remote content should direct-play;
  heavier files belong locally.
- **Small state vs. large media:** container root filesystems (databases and
  configs) are covered by nightly PBS snapshots. The media library and transcode
  scratch volume are not backed up.

## Privilege and bind mounts

All four hosts run `unprivileged = false` so UIDs/GIDs match the Proxmox host
and the shared `media` group (GID `1000`, umask `0002`) stays consistent across
containers. `playarr` also declares `mountTypes = [ "nfs" ]` for the remote
tailnet library.

The library is mounted once on the node at `/srv/media` and bind-mounted via
`mountPoints` in `topology.nix`:

| Host | Mount | Mode |
| --- | --- | --- |
| `mediarr` | `/srv/media` → `/data` | read-only |
| `downloadarr` | `/srv/media` → `/data` | read-write |
| `controllarr` | `/srv/media` → `/data` | read-write |
| `playarr` | `/srv/media/movies` → `/mnt/media/movies`, `/srv/media/tvshows` → `/mnt/media/tvshows` | read-only |

- **Writers mount at `/data`:** Sonarr and Radarr use `/data/movies` and
  `/data/tvshows`, qBittorrent saves to `/data/downloads/torrents`, and
  `cross-seed` links into `/data/downloads/cross-seed`.
- **Hard links:** keeping downloads and libraries on the same bind-mounted
  filesystem makes imports instant while continuing to seed. SQLite databases
  stay on each container's local `/var/lib`.
- **External SMB (`mediarr`):** read-only guest share of `/data`, exposed only
  on `tailscale0` (TCP `139`/`445`, UDP `137`/`138`).

## Storage volume

The library is a thick LVM logical volume on `data_1tb`, mounted in `/etc/fstab`
on the Proxmox node:

```
/dev/data_1tb/vm--105--disk--0 /srv/media ext4 defaults,nofail,x-systemd.device-timeout=15s 0 2
```

`nofail` lets the node boot if the USB disk is absent, so if an app shows an
empty library, check `findmnt /srv/media` on the node first.

## Downloads (`downloadarr`)

`nixarr` manages qBittorrent, Prowlarr, `qui`, and the WireGuard confinement
namespace (`wgConf` from `hosts/downloadarr/secrets.yaml`):

- **qBittorrent** runs inside the VPN namespace (bridge `192.168.15.1:8085`,
  peer port `36052`). `AuthSubnetWhitelist` allows `192.168.15.0/24` and
  `10.0.46.0/24` so `*arr`, `qui`, `cross-seed`, and `romarr` can talk to its
  API on `:8085`.
- **`qui`** serves `qbit.puccia.org` (`:7476`) as the web UI, with its local
  account, qBittorrent instance, Sonarr/Radarr links, and Prowlarr Torznab
  discovery provisioned at boot by `modules/qui`.
- **Prowlarr** (`prowlarr.puccia.org`, `:9696`) syncs Sonarr and Radarr via
  `nixarr.prowlarr.settings-sync`, and loads its encrypted indexer list
  (`hosts/downloadarr/indexers.enc`), qBittorrent client, and FlareSolverr proxy
  (`http://localhost:8191/`) via `modules/prowlarr`.

## Scheduling (`controllarr`)

- **Sonarr** (`sonarr.puccia.org`, `:8989`) and **Radarr** (`radarr.puccia.org`,
  `:7878`) authenticate via Kanidm OIDC (`modules/arr`), with pinned API keys,
  root folders, and qBittorrent download clients declared in
  `hosts/controllarr/default.nix`.
- **Recyclarr** runs daily to apply TRaSH quality profiles alongside custom
  Italian language formats (`ITA 1080p`, `MULTI 1080p`, `ITA 4K`, `MULTI 4K`).
- **`cross-seed`** (`modules/crossseed`) builds its Torznab feeds dynamically
  from Prowlarr's enabled indexers at startup and creates hard links under
  `/data/downloads/cross-seed`.

## Player (`playarr` / Silo)

Silo runs natively via `services.silo` (`modules/silo`) using a pinned
`nixpkgs-unstable` build (`pkgs/silo`), with local PostgreSQL 18 (`pgvector`)
and local Redis:

- **Ports:** `8080` web/API (`player.puccia.org`), `8096` Jellyfin-compatible
  API, `13378` Audiobookshelf-compatible API, `8094/udp` direct connections.
- **`SECRET_KEY_FILE`:** `/var/lib/silo/secret-key` (generated once by
  `silo-secret-key.service` if absent; required to decrypt DB fields).
- **Plugins & OIDC:**
  - `SILO_CONFIG_FILE` declares official plugins `silo.auth.oidc` (Kanidm
    client `silo`, callback `https://player.puccia.org/api/v2/auth/oauth/callback`)
    and `silo.autoscan.arr`.
  - `services.silo.pluginProvisioning` reconciles community plugins
    (`silo.requests.arr`) via the admin API using `silo_admin_token` from sops.
- **Quick Sync transcoding:** `/dev/dri` is bind-mounted manually in
  `/etc/pve/lxc/233.conf` (`lxc.mount.entry` + cgroup allows for `226:1` /
  `226:128`), and `services.silo.hardwareAcceleration` uses `qsv` on
  `/dev/dri/renderD128`. Reapply those LXC config lines if CT 233 is recreated.
- **Scratch volume:** 64 GB `data_ssd` volume mounted at `/mnt/scratch`
  (`backup = false`) holds transcodes (`/mnt/scratch/transcode`) and prepared
  downloads (`/mnt/scratch/download-artifacts`). `silo.service` sets
  `RequiresMountsFor = [ "/mnt/scratch" ]`.

## Tailnet (`mediarr` and `playarr`)

- **State persistence:** encrypted `tailscale_state` in each host's
  `secrets.yaml` seeds `/var/lib/tailscale/tailscaled.state` on a fresh
  container via `tailscaled-state.service`.
- **`/dev/net/tun`:** bind-mounted manually in `/etc/pve/lxc/230.conf` and
  `/etc/pve/lxc/233.conf` (`lxc.mount.entry` + `lxc.cgroup2.devices.allow: c 10:200 rwm`).
  Reapply after recreating either container.
- **Remote mounts (`playarr`):** `/mnt/media/pippo/movies` and
  `/mnt/media/pippo/shows` are `ro,nofail,soft` NFS mounts ordered after
  `tailscaled.service` (`wants`, not `requires`, so a sleeping peer does not
  block local playback). `playarr` passes `--accept-dns=false` so it keeps
  using the lab resolver (`10.0.46.204`).
- **Never run `tailscale up --accept-routes`:** the tailnet advertises
  `10.0.46.0/24`, which breaks LAN access from SSH and Caddy.

## Backups

- **Covered by nightly PBS snapshots:** container root filesystems (including
  Sonarr/Radarr/Prowlarr/qBittorrent configs and Silo's PostgreSQL database and
  `/var/lib/silo/secret-key`).
- **Not backed up:** the `/srv/media` library volume and `playarr`'s
  `/mnt/scratch` volume (`backup = false`). None of the media hosts currently
  run offsite Backblaze B2 restic jobs.
