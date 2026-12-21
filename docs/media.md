# Media

Four NixOS hosts, one per job, sharing one library volume: the node mounts it
once and every host gets it as a bind mount. The host with the torrent client
sits behind a VPN and is the part that changes most; the player stays out of the
VPN and must survive everything else.

## The four hosts

| VMID | Host | Address | Cores | Memory | Root | What | Services |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 230 | `mediarr` | .230 | 1 | 512 MB | 8 GB | the gateway to the outside | SMB (guest, read-only), tailscaled |
| 231 | `downloadarr` | .231 | 1 | 1.5 GB | 8 GB | egress | WireGuard namespace, qbittorrent, prowlarr, flaresolverr, cross-seed, qui |
| 232 | `controllarr` | .232 | 1 | 1 GB | 8 GB | scheduling | sonarr, radarr, recyclarr |
| 233 | `playarr` | .233 | 2 | 3 GB | 16 GB | playback | Silo, PostgreSQL, Redis |

The suffixes are the applications' own (`-arr`); the prefixes say what each host
is *for*. A public name belongs to a service, not to a host: `player.puccia.org`
and `sonarr.puccia.org` can live on different machines without anyone noticing.

Two facts shape the design:

1. **Part of the library is not ours.** It is another person's media server on a
   tailnet, read over NFS at ~12 MB/s (~100 Mbit). No container layout changes
   that: remote content plays direct, and a title that does not fit is a
   download, not a transcode.
2. **The precious state is small.** A few hundred MB of *arr databases and
   configuration against 678 GB of media that can be downloaded again. So the
   state is backed up and the library is not (see below).

## Privilege and the uid table

The four media hosts run `unprivileged = false`, and the reason is ownership,
not NFS: the library's files carry the host's uid table (root, the service
users, the shared `media` group), and a privileged container maps them 1:1. An
unprivileged one shifts everything by 100000, so the *arr on one host and Samba
on another would disagree about who owns a file. Moving this corner of the fleet
to unprivileged containers means chowning the whole tree, once, together.

`playarr` needs a capability on top: it is still an NFS client for the remote
library, so the container must be allowed to mount NFS.

## Sharing the volume

A block device can be attached to exactly one place, and two mounts of the same
ext4 is not sharing, it is corruption. The node takes it now: the volume is
mounted once at `/srv/media`, and `topology.nix` declares it as a `mount_point`
with an absolute host path for each media host, which the provider turns into a
**bind mount**. A bind is the same superblock seen from several namespaces, not
a second mount of the filesystem.

| Host | Bind | Mode |
| --- | --- | --- |
| `mediarr` | `/srv/media` → `/data` | read-only |
| `downloadarr` | `/srv/media` → `/data` | read-write |
| `controllarr` | `/srv/media` → `/data` | read-write |
| `playarr` | `/srv/media/movies` → `/mnt/media/movies`, `/srv/media/tvshows` → `/mnt/media/tvshows` | read-only |

**Every writer mounts at exactly `/data`.** Not a style choice: the *arr databases
store `/data/tvshows` and `/data/movies` as root folders, and a root folder
recorded as `/data/tvshows` becomes "missing" the moment the same files appear
somewhere else (`/srv/library/tvshows`, say) — there is no supported remap. The
volume is mounted at `/data` on every writer, including `mediarr`, so the
database and the files agree by construction. qBittorrent's save path is
`/data/downloads/torrents` for the same reason.

`playarr` is the exception: it sees only `/data/movies` and `/data/tvshows` under
`/mnt/media` (`mediaDir`), read-only. It never sees `/data` itself, which also
holds the downloads and the games. Its transcode and prepared-download scratch
is a volume of its own on `data_ssd`, not part of any library.

```nix
# topology.nix, the two shapes
mountPoints = [ { volume = "/srv/media"; path = "/data"; } ];                    # writers
mountPoints = [ { volume = "/srv/media"; path = "/data"; readOnly = true; } ];   # mediarr
```

Only the remote library still needs Proxmox's NFS feature: `mountTypes =
[ "nfs" ]` on `playarr`, which `infra/default.nix` turns into `features { mount
= ["nfs"] }`.

**Concurrency, in practice.** NFSv4 is a multi-client filesystem: it serialises
what the kernel serialises and adds no locks to the media files themselves. What
actually contends:

| Concern | Why it is fine |
| --- | --- |
| qbittorrent writing while sonarr reads | different files; the page cache and the export handle it |
| a film deleted while `playarr` is playing it | the open file survives on POSIX and on NFS: deletion is deferred to the last close |
| hard links from `/data/downloads` to `/data/movies` | same export, same filesystem: `link()` runs on `mediarr`, so an import is instant and the torrent keeps seeding |
| SQLite databases | never on the share: each host owns its `/var/lib` on its own root filesystem. Two SQLite writers on NFS is the classic way to corrupt a database |
| ownership | the uid table is static in nixpkgs, so sonarr is the same uid on every host; the shared group `media` (gid 1000) plus umask 0002 keeps a file writable for all of them |
| CPU and I/O priority | per-container cgroups, which is the reason the hosts are separate at all |

**The bind is not a hop at all**: the write goes from the container to the ext4
on the same kernel. The NFS that remains is the remote library of the player,
where the server is someone else's machine and the link is the tailnet.

## SMB for the host outside the lab

Sharing with a peer on the internet is a different problem: the files leave this
kernel, so a protocol is needed anyway. `mediarr` runs Samba with a read-only,
guest-accessible share of `/data`, reachable only on the tailnet (the interface
is the boundary: the firewall opens 137-139/445 there and nowhere else). No
credentials: the peer is trusted, and the share cannot write.

SMB is not used inside the lab: CIFS does not carry hard links, so an import
would become a copy.

## The volume and its storage

The library is one thick LVM logical volume on `data_1tb`, mounted by the node at
`/srv/media` and bind-mounted into the media hosts. The node is not NixOS, so
this is the one piece the repo documents instead of generating; its line in
`/etc/fstab` is:

```
/dev/data_1tb/vm--105--disk--0 /srv/media ext4 defaults,nofail,x-systemd.device-timeout=15s 0 2
```

`nofail` is deliberate: a flaky USB disk must not keep the node from booting or
the lab from coming up. The price is silence: if the disk is missing, `/srv/media`
is an empty directory on the root filesystem and every bind delivers an empty
library. `findmnt /srv/media` is the first check when an application "lost" its
media.

If it ever moves to a ZFS pool, almost nothing above changes: the node mounts
the dataset, the binds stay. What changes is what the pool offers: `pct snapshot`
starts working (a cheap undo for a bad import, not a backup), compression
becomes possible, and the ARC has to be capped (`zfs_arc_max`) because the node
has 15 GB and 45 GB allocated. Keep `downloads`, `movies` and `tvshows` inside
**one** dataset: an import is a hard link, and a hard link does not cross a
dataset boundary.

## Moving the volume to the host (one-time)

The provider deletes mount-point volumes together with the container, so the
volume is detached in Proxmox *before* the change that removes it from
`topology.nix` is applied:

```bash
# 1. stop the media hosts: the volume is theirs until they stop
pct stop 233; pct stop 232; pct stop 231; pct stop 230
# 2. detach it from mediarr: the data stays on data_1tb
pct set 230 -delete mp0
pct set 230 -delete unused0
# 3. mount it once on the node (UUID from blkid)
mkdir -p /srv/media
#   UUID=... /srv/media ext4 defaults,nofail,x-systemd.device-timeout=15s 0 2 >> /etc/fstab
systemctl daemon-reload && mount /srv/media
# 4. apply: the binds are appended in place, nothing is recreated
nix run .#infra-apply
pct start 230; pct start 231; pct start 232; pct start 233
nix run .#deploy -- mediarr      # then the other three, one at a time
```

## The VPN, declared

Only qbittorrent runs inside the namespace: prowlarr and flaresolverr only speak
HTTP to indexers, and every service inside the namespace is another thing to
reach through a veth.

`downloadarr` builds the namespace in Nix, in one `oneshot` unit:

| Piece | What it is |
| --- | --- |
| `ip netns add vpn` | the namespace. No interface, no route, no leak |
| veth pair `10.99.0.1` ↔ `10.99.0.2` | the only wire to the host: it carries the WebUI |
| `wg0` inside | the provider's interface, created from a sops secret |
| `ip route add default dev wg0` | the only default route in the namespace: a dead tunnel means no traffic at all, not traffic through the house |
| `/etc/resolv-qbittorrent.conf` bound over `/etc/resolv.conf` | inside the namespace `127.0.0.53` is its own loopback; DNS goes to a public resolver, through the tunnel |
| `NetworkNamespacePath` on the qbittorrent unit | the process never starts outside the namespace |

Two details that cost an hour each if missed:

- **The secret must be in `wg setconf` form** — `[Interface] PrivateKey`,
  `[Peer] PublicKey/AllowedIPs/Endpoint`. A wg-quick file with `Address`, `DNS`
  and `MTU` is rejected by `wg setconf`; the address belongs in the Nix file
  (`wgAddress`), the DNS in the file above.
- **The WebUI has to be reachable from other machines.** It listens inside the
  namespace, so one DNAT publishes `10.0.46.231:8081` into it. Nothing else is
  published, and the torrent port arrives from the provider on `wg0` directly.
  This works only because the provider gives a **fixed** port (36052): with
  NAT-PMP port forwarding, gluetun-style plumbing would earn its place back.

- **The WebUI bypasses authentication for the lab's subnets, and the namespace's
  veth is not one of them.** cross-seed reaches qBittorrent from `10.99.0.1`, so
  `10.99.0.0/30` is in the whitelist as well, and both are declared in
  `serverConfig`.

  That block is the client's **whole** configuration: the module installs the
  generated `qBittorrent.conf` over the profile at every start, so anything not
  declared falls back to the application's defaults. Which is why the save paths
  are there — the default is the user's home, on the container's own 8 GB disk,
  not on the volume.

**qui is the interface, not a convenience.** It is native as well, it takes
`qbit.puccia.org` in place of the raw WebUI (which stays reachable by IP for the
`*arr`), its session cookie is HTTPS-only, and its log level is `INFO` instead of
the default `DEBUG`.

The login is **Kanidm's**: the client is `qui`, its redirect is
`https://qbit.puccia.org/api/auth/oidc/callback`, and only the address in
`oidcAllowedEmail` gets in. The client secret reaches qui through
`QUI__OIDC_CLIENT_SECRET_FILE`, never through `config.toml` — the module writes
that file into the store. The local password form stays as the way in when the
issuer is down, and `oidcEnabled` means qui refuses to start if Kanidm is
unreachable: a deliberate failure, not a silent one.

**The qBittorrent instance is not in `config.toml` either** — it lives in qui's
database. It is declared anyway, in `modules/qui`, with the same contract as the
Prowlarr module: `services.qui.instances.<name>` is matched by name and created
or converged through the API, nothing is deleted, and the manifest is a sops
template so a password never reaches the store.

`services.qui.provision` does the first half: it creates the single local
account with `POST /api/auth/setup` — only while no user exists — and uses it to
reach the API. That is also the way in when Kanidm is unreachable, so its
password belongs in the host's secrets file and nowhere else.

```nix
# hosts/downloadarr/default.nix
services.qui.instances.qbit = {
  host = "http://10.99.0.2:8081";
  # no credentials: the WebUI bypasses authentication for 10.99.0.0/30
};
```

One detail that keeps the boots quiet: a declared password always triggers a
write, because the API never returns it. Everything else is compared and left
alone, so the second boot logs `instance qbit unchanged`.

If a private tracker expects the VPN address for *searches*, prowlarr moves
inside the namespace: same unit, one more DNAT.

## The player

One player: Silo, running as the upstream omnibus image and started by Podman
through `virtualisation.oci-containers`.

| | what it is | what it costs |
| --- | --- | --- |
| the image | `ghcr.io/silo-server/silo-server`, pinned by digest to `d9d76a5f…`: Silo, PostgreSQL 18 with pgvector and Redis in one container | an upstream image to keep pinned; the database and cache are inside it, so a restore is a dump, not a dataset |
| the declaration | one JSON deployment document written by `pkgs.writeText`, mounted read-only and read through `SILO_CONFIG_FILE`; `silo.auth.oidc` and `silo.autoscan.arr` are the declared plugins | a plugin pin to bump by hand |

The NFS exports are mounted under `/mnt/media`, which is both the host path and
the container path (`MEDIA_ROOT` and `MEDIA_CONTAINER_ROOT`), so the libraries'
stored paths stay stable.

**The bind must propagate mounts.** Podman's default for a bind mount is
`rprivate`: the container clones the host mount tree as it is at creation time
and mounts made later on the host never enter it. That is exactly what raced
at boot — `podman-silo` started a second before the pippo mounts (they wait
for `tailscaled`), so Silo saw the empty tmpfiles directories at
`/mnt/media/pippo/*` while the host had the whole library mounted. Two halves
close it: the volume is `ro,rslave`, which receives mounts made under
`/mnt/media` on the host (whose root mount is shared) and propagates nothing
back, and `podman-silo` *wants* and follows the four `.mount` units — `Wants`,
not `Requires`, so a failed mount (pippo asleep, timeout spent) still leaves
an empty shelf rather than no player. The tell, when the shelf is empty but
`ls /mnt/media/pippo/movies` on the host is not: `podman inspect silo` should
say `"Propagation":"rslave"` for `/mnt/media`, and `podman exec silo ls
/mnt/media/pippo/movies` should count what the host counts.

What Silo gets right:

- **One image, pinned by digest**, never by `latest`: it is pre-1.0 and the
  upstream warns that the database may migrate under you.
- **Jellyfin/Emby-compatible API** (`JF_PORT=8096`), so Infuse, Findroid and
  VidHub keep working.
- **The database and Redis are bundled.** No `services.postgresql`, no
  `pgvector` extension to create, no `services.redis.servers`: PostgreSQL 18
  and Redis run inside the container under `/config`, and `ENABLE_REDIS=true`
  turns Redis on. `DATABASE_URL` and `REDIS_URL` are deliberately unset — that
  is what keeps the bundled services running. `POSTGRES_TUNE` keeps its
  upstream default (`auto`), because the database is the container's own.
- **`SECRET_KEY`** encrypts stored credentials and cannot be recovered. A
  oneshot writes it once to `/var/lib/silo/silo.env` (mode 0600, outside the
  Nix store) and the container reads it through `environmentFiles`. It **must
  be in the backup**.
- **Plugins are declared, not clicked.** The host writes one deployment
  document with `pkgs.writeText`, mounts it read-only at
  `/run/silo-config/deployment.json`, and points `SILO_CONFIG_FILE` at it.
  `silo.auth.oidc` is pinned to `0.3.0` and `silo.autoscan.arr` to `0.1.4`
  (it has no global config: create an Autoscan source in Silo for the
  Sonarr/Radarr connection). `silo.requests.arr` is an approved community
  plugin and cannot go in this document — the provisioning schema accepts only
  `catalog = "silo"` and the server refuses non-official IDs. Install it from
  **Admin > Integrations > Plugins** with **Include approved community plugins**
  enabled. The OIDC client secret is the sops key `silo_oidc_client_secret`,
  mounted read-only at `/run/secrets/oidc_client_secret` as the document's
  `fromFile` reference — never in the Nix store. The Kanidm client itself is
  declared: `systems.oauth2.silo` in `hosts/kanidm/default.nix`, with the
  callback `https://player.puccia.org/api/v2/auth/oauth/callback` and the
  `openid`/`profile`/`email` scopes. Only the secret stays manual, because it
  is the one thing that cannot be declared: `sops edit` the **same** value into
  `hosts/kanidm/secrets.yaml` under `silo_oidc_secret` and into
  `hosts/playarr/secrets.yaml` under `silo_oidc_client_secret`, then deploy.
  Neither groups nor an administrator group is declared, so every account
  Kanidm authenticates can sign in and none is made an administrator.

**Transcoding runs on Quick Sync.** The node has an Intel UHD (Alder Lake-N).
Proxmox refuses `device_passthrough` on the privileged container, so `/dev/dri`
is bind-mounted by hand in `/etc/pve/lxc/233.conf` with `lxc.mount.entry` and the
226:1/226:128 cgroup allows; Podman then hands `/dev/dri/renderD128` to Silo
with `devices`. `SILO_TRANSCODE_ENABLED=true`, `SILO_HW_ACCEL=qsv` and
`SILO_HW_DEVICE=/dev/dri/renderD128`.

**Transcodes and prepared downloads do not live on the container disk.**
`SILO_TRANSCODE_DIR` is `/tmp/silo-transcode` and
`SILO_DOWNLOAD_ARTIFACT_DIR` is `/tmp/silo-download-artifacts`; both are binds
of the player's own 64 GB volume on `data_ssd`, attached at `/mnt/scratch` and
holding `transcode/` and `download-artifacts/`. `podman-silo` has
`RequiresMountsFor` on the volume, so a failed attach stops the container
instead of letting the binds fall back to the root disk. The volume is
`backup = false`: it holds prepared copies Silo can recreate.

The download artifacts are the files Silo prepares when a phone downloads a
title at a smaller quality, or in a format the device cannot play directly:
the server writes the converted copy to `download-artifacts/`, the device
downloads it, and the file stays cached (72 hours after its last use by
default) so another device can reuse it. The library itself is never touched.

The good signs, in `journalctl -u podman-silo`:

- `chapter thumbnail service started ... hw_accel=qsv hw_device=/dev/dri/renderD128`
- `tone-map probe finished ... hardware_kinds=pq,hlg,...` (an empty
  `hardware_kinds` means the hardware tone map is broken)
- `trickplay sheets published ... decoder=hardware:qsv`

The bad signs are `No VA display found for device /dev/dri/renderD128`,
`device not accessible on this node` or `hw_accel=auto: candidate hardware
failed its FFmpeg probe`. The fastest end-to-end test runs inside the container:

```bash
pct exec 233 -- podman exec silo /usr/lib/jellyfin-ffmpeg/ffmpeg \
  -hide_banner -v warning -init_hw_device qsv=hw \
  -f lavfi -i testsrc=size=640x360:rate=30 -frames:v 30 -c:v h264_qsv -f null -
```

With conditions:

- the iGPU helps the **local** library; the remote one is capped at ~12 MB/s
  (~100 Mbit), and no encoder fixes a link;
- the manual `/dev/dri` lines are not in `topology.nix`; reapply them if CT 233
  is recreated (together with the `/dev/net/tun` lines);
- if the render node disappears, Silo falls back to software: check the Playback
  page and `podman exec silo ls -l /dev/dri`.

## Nothing of the media is backed up

By decision, and stated once so nobody looks for it later: **the library and the
downloads are in no backup at all** — not PBS, not Backblaze. 678 GB of films
that can be downloaded again do not belong in a PBS store that is nearly full,
and do not belong in a paid bucket.

What *is* saved is the state that no download can recreate:

| What | Where | How |
| --- | --- | --- |
| `controllarr`: sonarr and radarr `dataDir`s | Backblaze B2, `puccia-media` | restic, nightly |
| `downloadarr`: qbittorrent (`bt_backup` included) and prowlarr | same repository | restic, nightly |
| `playarr`: the database dumped from the container (`podman exec -u silo silo pg_dump -h /run/postgresql -Fc silo`), plus `/var/lib/silo/config` and `/var/lib/silo/silo.env` (`SECRET_KEY` included) | same repository | dump, then restic |
| `mediarr`: nothing | — | the volume is the data, and the data is not backed up |
| Container root filesystems | PBS | the volume stays out with `backup = false` |

The player's scratch volume on `data_ssd` is out of PBS on purpose
(`backup = false`): it holds only transcodes and prepared downloads, and Silo
recreates them on demand.

## What is declarative, and what cannot be

| Layer | Tool | Lives in |
| --- | --- | --- |
| Container, address, resources, volumes | terranix → OpenTofu | `topology.nix`, `infra/default.nix` |
| Daemons | NixOS modules | `hosts/<name>/default.nix` |
| The player | upstream omnibus image (digest pin) and the `SILO_CONFIG_FILE` deployment document | `hosts/playarr/default.nix` |
| Secrets | sops | `hosts/<name>/secrets.yaml` |
| Prowlarr indexers | `services.prowlarr.indexers` or the sops list `indexersFile`, through the API at boot | `hosts/downloadarr/default.nix`, `hosts/downloadarr/indexers.enc` |
| The TRaSH profiles | recyclarr, on a timer | `hosts/controllarr/default.nix` |
| Our own profiles, custom formats | tuned in the UI, kept by the backup | the database |
| Download clients, notifications | not yet: both need credentials | — |

### The database: indexers, and only indexers

Two layers, and the border between them is not a preference:

| Layer | Declared by | Covers |
| --- | --- | --- |
| the daemon (`config.xml`) | the nixpkgs module's `settings`, turned into `SONARR__SECTION__KEY` environment variables | port, bind address, authentication, proxy, update mechanism |
| the Prowlarr indexers, proxies, applications and clients | `modules/prowlarr`, this repository, applied through the API at boot | what those four dialogs write |
| qui's account and instances | `modules/qui`, this repository, applied through the API at boot | what qui keeps in its database |
| the `*arr` root folders | `modules/arr-rootfolders`, through the API at boot | the path each library lives at |

Only the indexers. Quality profiles, custom formats, download clients and
notification targets stay in the database and in the backup, and the repository
does not pretend to own them:

- profiles are tuning, not wiring: they are edited in the UI. A module that
  rebuilds them from the schema resets the custom format scores that make an
  "ITA" profile work;
- download clients carry a password and are edited once;
- the TRaSH profiles *are* code, but not ours: **recyclarr** adopts them by
  `trash_id` on a daily timer, under their own names. Two contracts in one
  instance — the community profile and the one tuned by hand — and they do not
  touch each other.

`modules/prowlarr` exists because Prowlarr offers no configuration file for that
layer: the only supported way in is its API. Four rules make it safe to keep in
git:

1. an indexer is matched by name;
2. an existing indexer is the starting point, and only the declared fields are
   compared and written — `tags` and `appProfileId`, which are row ids of this
   instance, survive;
3. nothing is ever deleted;
4. a secret is `config.sops.placeholder.<name>` and the manifest is a sops
   template: it is rendered at activation, so a tracker API key exists only in
   `/run/secrets/rendered/prowlarr.json` and never in the store. A whole list
   whose names are private too comes through `indexersFile`: a JSON document
   encrypted whole (sops binary mode) and read at activation, so neither the
   names nor the keys are ever in the store.

```nix
# hosts/downloadarr/default.nix
services.prowlarr.indexers."EZTV" = {
  implementation = "Cardigann";
  settings = { enable = true; priority = 2; };
  fields = { definitionFile = "eztv"; baseUrl = "https://eztvx.to/"; };
};
```

Most indexers are not written in Nix: `hosts/downloadarr/indexers.enc` holds
them field by field — names, sort names, keys, priorities — as one
sops-encrypted JSON document. EZTV stays declared in Nix because it needs the
proxy to exist first; the rest are read from that file at activation. The check
that matters: a round trip of the manifest against the live configuration
returns `unchanged`, which proves the declaration and the reality agree.

Prowlarr's own API key is not distributed either: it is the one Prowlarr
generates for itself in `config.xml`, which the unit reads at boot.

### The keys the hosts share

The API keys of Sonarr and Radarr are pinned on `controllarr` and read from two
files, because two other hosts need them: Prowlarr, to add both as applications,
and the player, for requests. Left alone, each application generates a key on
first start and nobody else can know it.

They are secrets, so they arrive as `SONARR__APIKEY`/`RADARR__APIKEY` environment
variables and never through `settings`, which would land in the world-readable
store. The files must exist before the service starts — the failure is loud, and
that is right: a changed key breaks every integration downstream.

### The tailnet

`mediarr` and `playarr` both run `tailscaled`. The node state is stored
encrypted in each host's `secrets.yaml` (`tailscale_state`) and seeded only when
the container is fresh, by the `tailscaled-state` oneshot; after that the daemon
owns `/var/lib/tailscale/tailscaled.state`. This is what lets a rebuilt
container stay logged in without an auth key.

Proxmox refuses device passthrough on these privileged containers, so
`/dev/net/tun` is bind-mounted by hand in `/etc/pve/lxc/230.conf` and
`233.conf` with `lxc.mount.entry` and `lxc.cgroup2.devices.allow`; reapply
those two lines if a container is recreated.

The remote library mounts require `tailscaled.service` and are `nofail`: until
the node is logged in, `player.puccia.org` serves the local library and the
remote mounts stay empty — visible, and only in the player. Once they do land
they propagate into the running Silo container through the `rslave` bind; no
container restart is needed.
**Never use `tailscale up --accept-routes` here**: the tailnet advertises
`10.0.46.0/24`, and accepting it puts the LAN route in table 52, cutting SSH and
Caddy off from the host. The saved state has `RouteAll=false`; keep it that way.
