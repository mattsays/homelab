# Media

Four NixOS hosts share one library volume: Proxmox mounts it once on the node
and bind-mounts it into each container. Downloads stay isolated behind a VPN
namespace, while playback stays outside the VPN.

## Hosts

| VMID | Host | IP | Cores | RAM | Root | Role | Services |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 230 | `mediarr` | `10.0.46.230` | 1 | 512 MB | 8 GB | External gateway | SMB (guest, read-only), `tailscaled` |
| 231 | `downloadarr` | `10.0.46.231` | 1 | 1.5 GB | 8 GB | Egress | WireGuard netns, qBittorrent, Prowlarr, FlareSolverr, cross-seed, qui |
| 232 | `controllarr` | `10.0.46.232` | 1 | 1 GB | 8 GB | Scheduling | Sonarr, Radarr, Recyclarr |
| 233 | `playarr` | `10.0.46.233` | 2 | 3 GB | 16 GB | Playback | Silo (bundled PostgreSQL 18 + Redis) |

Key constraints:

- **Remote library over tailnet:** another peer's library is mounted via NFS at
  ~12 MB/s (~100 Mbit). Remote content should direct-play; anything heavier
  belongs locally.
- **Small state vs. large media:** `*arr` databases and config are a few hundred
  MB and are backed up. The ~678 GB media library is not backed up.

## Privilege and bind mounts

All four hosts run `unprivileged = false` so UIDs/GIDs match the host and the
shared `media` group (GID `1000`, umask `0002`) stays consistent across
containers. `playarr` also declares `mountTypes = [ "nfs" ]` for the remote
tailnet library.

The volume is mounted once on the Proxmox node at `/srv/media` and bind-mounted
via `mountPoints` in `topology.nix`:

| Host | Mount | Mode |
| --- | --- | --- |
| `mediarr` | `/srv/media` → `/data` | read-only |
| `downloadarr` | `/srv/media` → `/data` | read-write |
| `controllarr` | `/srv/media` → `/data` | read-write |
| `playarr` | `/srv/media/movies` → `/mnt/media/movies`, `/srv/media/tvshows` → `/mnt/media/tvshows` | read-only |

- **Writers must mount at `/data`:** Sonarr/Radarr store `/data/movies` and
  `/data/tvshows` as root folders, and qBittorrent saves to
  `/data/downloads/torrents`.
- **Concurrency:** hard links from `/data/downloads` to `/data/movies` stay on
  the same filesystem (instant imports while seeding). SQLite databases live on
  each container's own `/var/lib`, never on a network share.
- **External SMB (`mediarr`):** read-only guest share of `/data`, exposed only
  on the tailnet interface (ports `137–139`, `445`). Not used inside the lab
  because CIFS lacks hard links.

## Storage volume

The library is a thick LVM logical volume on `data_1tb`, mounted in `/etc/fstab`
on the Proxmox node:

```
/dev/data_1tb/vm--105--disk--0 /srv/media ext4 defaults,nofail,x-systemd.device-timeout=15s 0 2
```

`nofail` keeps the node booting if the USB disk is absent, so if an app reports
an empty library, check `findmnt /srv/media` on the node first.

To detach and remount the volume (if ever replacing or moving it):

```bash
pct stop 233; pct stop 232; pct stop 231; pct stop 230
pct set 230 -delete mp0
pct set 230 -delete unused0
mkdir -p /srv/media
# add UUID=... /srv/media ext4 defaults,nofail,x-systemd.device-timeout=15s 0 2 to /etc/fstab
systemctl daemon-reload && mount /srv/media
nix run .#infra-apply
pct start 230; pct start 231; pct start 232; pct start 233
# on builder (10.0.46.225):
colmena apply --on mediarr,downloadarr,controllarr,playarr
```

If moving to ZFS later, keep `downloads`, `movies`, and `tvshows` in a single
dataset (hard links cannot cross datasets) and cap `zfs_arc_max`.

## VPN namespace (`downloadarr`)

Only qBittorrent runs inside the `vpn` network namespace (configured by a
`oneshot` unit on `downloadarr`). Prowlarr and FlareSolverr use regular host
networking.

| Piece | Purpose |
| --- | --- |
| `ip netns add vpn` | Isolated namespace (no host route, no leak) |
| veth `10.99.0.1` ↔ `10.99.0.2` | Only link to host (carries WebUI & cross-seed) |
| `wg0` | WireGuard interface loaded from sops secret |
| `ip route add default dev wg0` | Dead tunnel drops traffic instead of leaking |
| `/etc/resolv-qbittorrent.conf` | Bind-mounted over `/etc/resolv.conf` for tunnel DNS |
| `NetworkNamespacePath` | Guarantees qBittorrent never starts outside `vpn` |

Important details:

- **WireGuard secret format:** must use `wg setconf` format (`[Interface] PrivateKey`,
  `[Peer] PublicKey/AllowedIPs/Endpoint`). `Address` is set in Nix (`wgAddress`),
  not in the secret.
- **WebUI & torrent port:** DNAT publishes `10.0.46.231:8081` into the
  namespace. The torrent port arrives on `wg0` directly (fixed provider port
  `36052`).
- **Auth whitelist & config:** `serverConfig` whitelists both the LAN subnets
  and `10.99.0.0/30` (for `cross-seed` and `qui`). `qBittorrent.conf` is
  overwritten on every start from `serverConfig`, including save paths.

### `qui` (qBittorrent UI)

`qui` serves `qbit.puccia.org` with HTTPS-only cookies and `INFO` logging. The
raw WebUI stays reachable by IP for `*arr`.

- **SSO:** Kanidm client `qui` (`https://qbit.puccia.org/api/auth/oidc/callback`),
  restricted to `oidcAllowedEmail`. The secret is passed via
  `QUI__OIDC_CLIENT_SECRET_FILE`. With `oidcEnabled`, `qui` refuses to start if
  Kanidm is unreachable.
- **Local fallback & instance provisioning:** `services.qui.provision` creates
  the single local admin account on first boot (password from sops).
  `services.qui.instances` reconciles qBittorrent instances via API without
  deleting anything:

```nix
services.qui.instances.qbit = {
  host = "http://10.99.0.2:8081";
  # no credentials: WebUI bypasses auth for 10.99.0.0/30
};
```

## Player (`playarr` / Silo)

Silo runs as the pinned upstream omnibus image
(`ghcr.io/silo-server/silo-server`, digest `d9d76a5f…`) via Podman
(`virtualisation.oci-containers`). Do not use `latest` while pre-1.0.

- **Bundled services:** PostgreSQL 18 (`pgvector`) and Redis (`ENABLE_REDIS=true`)
  run inside the container under `/config`. `DATABASE_URL` and `REDIS_URL` are
  left unset. Jellyfin/Emby-compatible API is exposed on `JF_PORT=8096`.
- **`SECRET_KEY`:** generated once into `/var/lib/silo/silo.env` (mode `0600`)
  and passed via `environmentFiles`. Must be backed up.
- **Mount propagation (`ro,rslave`):** `/mnt/media` is bind-mounted with
  `ro,rslave` so remote NFS mounts that arrive after `tailscaled` become visible
  inside the container. `podman-silo` uses `Wants` on the `.mount` units so an
  unreachable remote peer does not stop local playback.
  - Check when remote shelves look empty: `podman inspect silo` should show
    `"Propagation":"rslave"` for `/mnt/media`, and
    `podman exec silo ls /mnt/media/pippo/movies` should match the host.
- **Plugins:** `SILO_CONFIG_FILE` (`/run/silo-config/deployment.json`) declares
  official plugins `silo.auth.oidc` (`0.3.0`) and `silo.autoscan.arr` (`0.1.4`).
  Install `silo.requests.arr` manually from **Admin > Integrations > Plugins**
  (with **Include approved community plugins** enabled).
- **OIDC:** Kanidm client `silo` in `hosts/kanidm/default.nix`, callback
  `https://player.puccia.org/api/v2/auth/oauth/callback` (`openid`, `profile`,
  `email`). Put the **same** secret in `hosts/kanidm/secrets.yaml`
  (`silo_oidc_secret`) and `hosts/playarr/secrets.yaml`
  (`silo_oidc_client_secret`). No admin group is declared; all Kanidm users can
  sign in as standard users.

### Quick Sync transcoding & scratch volume

- **iGPU passthrough:** `/dev/dri` is bind-mounted manually in
  `/etc/pve/lxc/233.conf` via `lxc.mount.entry` with cgroup allows for
  `226:1`/`226:128`, then passed to Podman (`/dev/dri/renderD128`). Env vars:
  `SILO_TRANSCODE_ENABLED=true`, `SILO_HW_ACCEL=qsv`,
  `SILO_HW_DEVICE=/dev/dri/renderD128`. Reapply the LXC config lines if CT 233
  is recreated.
- **Scratch volume:** 64 GB `data_ssd` volume mounted at `/mnt/scratch`
  (`backup = false`), bind-mounted for `SILO_TRANSCODE_DIR`
  (`/tmp/silo-transcode`) and `SILO_DOWNLOAD_ARTIFACT_DIR`
  (`/tmp/silo-download-artifacts`). `podman-silo` sets `RequiresMountsFor` so
  it fails instead of filling the root disk if the volume is absent.
- **Checks:** in `journalctl -u podman-silo`, look for `hw_accel=qsv`,
  non-empty `hardware_kinds=pq,hlg,...`, and `decoder=hardware:qsv`. End-to-end
  test:

```bash
pct exec 233 -- podman exec silo /usr/lib/jellyfin-ffmpeg/ffmpeg \
  -hide_banner -v warning -init_hw_device qsv=hw \
  -f lavfi -i testsrc=size=640x360:rate=30 -frames:v 30 -c:v h264_qsv -f null -
```

## Backups

**The media library and downloads are not backed up** (neither PBS nor
Backblaze B2). Application state is backed up to Backblaze B2 (`puccia-media`)
via nightly restic:

| Host | What is saved | Method |
| --- | --- | --- |
| `controllarr` | Sonarr and Radarr `dataDir` | restic, nightly |
| `downloadarr` | qBittorrent (incl. `bt_backup`) and Prowlarr | restic, nightly |
| `playarr` | `podman exec -u silo silo pg_dump -h /run/postgresql -Fc silo`, `/var/lib/silo/config`, `/var/lib/silo/silo.env` | dump + restic |
| `mediarr` | nothing | library volume only |
| All roots | Container root filesystems | PBS (`backup = false` on media & scratch volumes) |

## Declarative layers

| Layer | Tool / module | Location |
| --- | --- | --- |
| Containers, IPs, resources, volumes | terranix → OpenTofu | `topology.nix`, `infra/default.nix` |
| Daemons (`config.xml`, etc.) | NixOS modules | `hosts/<name>/default.nix` |
| Player image & plugins | OCI digest pin + `SILO_CONFIG_FILE` | `hosts/playarr/default.nix` |
| Secrets | sops | `hosts/<name>/secrets.yaml` |
| Prowlarr indexers/apps/clients | `modules/prowlarr` (API at boot) | `hosts/downloadarr/indexers.enc` |
| `qui` account & instances | `modules/qui` (API at boot) | `hosts/downloadarr/default.nix` |
| `*arr` root folders | `modules/arr-rootfolders` (API at boot) | `hosts/controllarr/default.nix` |
| TRaSH quality profiles | Recyclarr (daily timer) | `hosts/controllarr/default.nix` |

Notes on non-obvious layers:

- **Quality profiles & custom formats:** community profiles are managed by
  Recyclarr; hand-tuned profiles, custom formats, and download clients stay in
  the database and are preserved by backups.
- **Prowlarr (`modules/prowlarr`):** matches by name, never deletes, and leaves
  `tags`/`appProfileId` intact. All indexers live in the sops-encrypted JSON
  `hosts/downloadarr/indexers.enc` so names and keys never enter the Nix store.
  A clean boot reports `unchanged`.
- **Shared Sonarr/Radarr API keys:** pinned via `SONARR__APIKEY` /
  `RADARR__APIKEY` env vars on `controllarr` (from sops) so Prowlarr and Silo
  can connect reliably.

## Tailnet (`mediarr` and `playarr`)

- **State persistence:** encrypted `tailscale_state` in each host's
  `secrets.yaml` seeds `/var/lib/tailscale/tailscaled.state` on fresh
  containers via the `tailscaled-state` oneshot.
- **`/dev/net/tun`:** bind-mounted manually in `/etc/pve/lxc/230.conf` and
  `/etc/pve/lxc/233.conf` (`lxc.mount.entry` + `lxc.cgroup2.devices.allow`).
  Reapply after recreating either container.
- **Remote mounts:** require `tailscaled.service` and are `nofail`; once up,
  they propagate into Silo through the `rslave` bind with no restart.
- **Never run `tailscale up --accept-routes`:** the tailnet advertises
  `10.0.46.0/24`, which breaks LAN access from SSH and Caddy. Keep
  `RouteAll=false`.
