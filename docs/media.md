# Media

The last big piece of the old container fleet, and the only one where two halves
have opposite requirements: the torrent client must live behind a VPN and is the
part that changes most; the player must stay still, keep out of the VPN, and
survive everything else.

Nothing here is applied. The files exist and evaluate — `nix eval` builds every
configuration — but no container has been created, no volume has moved, and no
route has changed. The cutover is the last section.

## Today

CT 105 (`media`), Debian + Docker Compose (YAMS), eighteen services in one file
under `/opt/yams`. It is a **privileged** container, which is why it can run
both a Docker daemon and an NFS server.

| Plane | Services | State |
| --- | --- | --- |
| Egress | gluetun, qbittorrent, prowlarr, flaresolverr, cross-seed, qui | active |
| Control | sonarr, radarr, bazarr, jellyseerr | active |
| Play | jellyfin 10.11.6 | active |
| Config only, no container | komga, kavita, scryer, kapowarr, suggestarr, posterizarr, gamevault, qbittorrent-games | orphaned |
| To decide | drop + drop-db, questarr | active |

| | |
| --- | --- |
| Resources | 4 cores, 8 GB — **1.6 GB actually used** |
| Disks | `/` 80 GB (17 GB of images), `/data` 768 GB at **91%** |
| Library | 162 films and 30 series on a remote NFS (`100.102.64.96`, someone else's tailnet, ~12 MB/s), plus 44 films and a few series local |
| Backup | **none, by decision** — see below |
| Secrets | in clear text in the compose file, including OIDC clients on PocketID, which Kanidm is replacing |
| Hygiene | watchtower restarting in a loop; dockerproxy publishing the Docker socket on `0.0.0.0:2375` |

**Bazarr does not come along.** Subtitles are the player's job now — Silo ships
subtitle providers of its own — and 7 MB of state for a service nobody declares
is not worth a fourth container. Its `bazarr.puccia.org` route dies with the old
container.

Three facts shape everything below:

1. **The library is not ours and never will be.** It stays where it is, read over
   the tailnet at ~100 Mbit. No container layout changes that; only direct play
   does.
2. **The precious state is small.** sonarr 118 MB, radarr 195 MB, prowlarr
   137 MB, bazarr 7 MB, jellyseerr 31 MB, qbittorrent 9.5 MB: about 500 MB of
   configuration that today would be lost with the container. The library is
   replaceable; that state is not.
3. **The volume is the only thing that cannot be copied around.** 646 GB on a
   disk with 47 GB free in the pool: it moves by re-attaching, once.

## The four planes

One host, one job. The split follows *failure and privilege*, not content: the
container with `NET_ADMIN` and `/dev/net/tun` must not be the one serving films
to the living room.

| VMID | Host | Address | Cores | Memory | Root | What | Services |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 230 | `mediarr` | .230 | 1 | 512 MB | 8 GB | the volume, its export, and the old container's tailnet identity | NFSv4 server, tailscaled |
| 231 | `downloadarr` | .231 | 1 | 1.5 GB | 8 GB | egress | WireGuard namespace, qbittorrent, prowlarr, flaresolverr |
| 232 | `controllarr` | .232 | 1 | 1 GB | 8 GB | scheduling | sonarr, radarr, recyclarr |
| 233 | `playarr` | .233 | 2 | 3 GB | 16 GB | playback | Silo, PostgreSQL, Redis |

Five virtual cores and 5.5 GB against today's 4 and 8 GB: the split is cheaper
than what it replaces, as long as `drop` and `questarr` do not come along.

The suffixes are the applications' own (`-arr`); the prefixes say what each host
is *for*. Public names do not change — `player.puccia.org`, `sonarr.puccia.org`
— because a route belongs to a service, not to a host.

## The one privileged container

`mediarr` is created with `unprivileged = false`, and it is the only container in
the fleet that is. The reason is not convenience: **the kernel's nfsd is not
namespaced**, so an unprivileged container cannot mount `/proc/fs/nfsd` and
cannot serve NFS at all. The alternatives were worse:

| Alternative | Why it lost |
| --- | --- |
| Export from the Proxmox node | a mount unit and an `nfsd` on the node that no `nix run` reproduces — the repo's whole thesis is that a service is a container |
| Bind mount the directory into three containers | the node mounts the volume by hand, and every consumer needs the uid mapping shifted by 100000 |
| Samba instead of NFS | userland and unprivileged-friendly, but hard links do not survive CIFS: every import becomes a copy |
| The volume passed from container to container | that is not sharing, it is downtime |

What `mediarr` does with the privilege is small and reviewable: no HTTP service,
no parser, no torrent client, one export to three known addresses. The attack
surface is `nfsd` and nothing else, and the export is read-only for the player
so a bug there cannot delete the library.

`infra/default.nix` refuses to make this easy: the default stays `true` and a host
that wants the privilege has to say so in `topology.nix`.

## Sharing the 768 GB volume

A Proxmox `mount point` is a block device and it can be attached to exactly one
container. Two containers mounting the same ext4 is not sharing, it is
corruption. So `mediarr` owns it and exports it; the other three are NFS clients.

**Every writer mounts at exactly `/data`.** Not a style choice: the databases
of the running *arr store `/data/tvshows` and `/data/movies`, because the old
compose mounted the volume at `/data` inside its containers. A root folder
recorded as `/data/tvshows` becomes "missing" the moment the same files appear
somewhere else — `/srv/library/tvshows`, say — and there is no supported remap. The volume is mounted
at `/data` on every writer, including `mediarr`, so the copied database is valid
by construction. The same goes for qBittorrent's save path, which the old
configuration already records as `/data/downloads/torrents`.

`playarr` is the exception: it starts with an empty database and has nothing to
preserve, so it mounts only `/data/movies` and `/data/tvshows` — never `/data`,
which also holds the downloads and the games. Both land under `/mnt/media`
(`mediaDir`), read-only.

```nix
# hosts/mediarr/default.nix
services.nfs.server = { enable = true; exports = ''
  /data 10.0.46.231(rw,no_subtree_check) \
            10.0.46.232(rw,no_subtree_check) \
            10.0.46.233(ro,no_subtree_check)
''; };
```

Every consumer needs one more thing from Proxmox, because the default container
is not allowed to mount NFS inside: `mountTypes = [ "nfs" ]` in `topology.nix`,
which `infra/default.nix` turns into `features { mount = ["nfs"] }`.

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

**NFS is the only hop the design adds**, and it is one host-local bridge hop:
`vmbr1`, two containers on the same kernel, 1-3 Gbit/s against a disk that does
150 MB/s. A few percent of CPU on `mediarr`, one boot dependency, no bottleneck.

## Storage: when the volume moves again

A ZFS pool changes almost nothing above the export, which is the point of putting
the seam where it is. `mediarr` keeps the volume, exports `/data`, and the
three consumers see the same path over the same protocol: **not one line changes
in `downloadarr`, `controllarr` or `playarr`**.

What does change, and where:

| | now | on a ZFS pool |
| --- | --- | --- |
| the volume | an ext4 LV, thick, 47 GB left in the VG | a dataset: quota per tree, no VG arithmetic |
| snapshots | **impossible** (thick LVM cannot be snapshotted) | `pct snapshot` starts working: a cheap undo for a bad import, not a backup |
| compression | none | `lz4`; it will not shrink a film, it will shrink subtitles, NFOs and the JSON |
| ARC | none | **the real cost**: the node has 15 GB and 45 GB allocated. Cap it (`zfs_arc_max`) or it will fight the containers |

Two shapes, and the choice matters more than the pool:

- **a `zfspool` storage** — Proxmox creates a dataset per container volume,
  snapshots work, and `topology.nix` changes one string
  (`volume = "tank:subvol-230-disk-0"`). Recommended.
- **a `dir` storage on a dataset you manage** — you keep control of datasets,
  quotas and compression per tree, but Proxmox sees a directory and `pct
  snapshot` does not exist for it.

**One dataset for the whole tree.** `downloads`, `movies` and `tvshows` must stay
inside the same filesystem, exactly as they are one ext4 today: an import is a
hard link, and a hard link does not cross a dataset boundary. Splitting them into
three tidy datasets turns every import into a copy — slow, and it doubles the
space until the torrent is removed.

### Moving 646 GB

It is a copy this time, not a re-attach, because the storage changes. Unmount is
not an option while the writers run, so:

1. mount the old LV somewhere on the node and `rsync -aHAX --numeric-ids` onto
   the new dataset — `-H` is not optional, without it every hard link becomes a
   second full copy of the film;
2. stop `downloadarr` and `controllarr`, run the same `rsync` again for the delta
   (minutes, not hours), then repoint the mount point in `topology.nix`;
3. 646 GB at the disk's ~150 MB/s is 1.2 hours of pure I/O; count three to four
   hours with the filesystem doing its own work.

**Do not repoint the existing container.** The provider documents that moving a
mount point to a volume on a *different datastore* replaces the container, and
`mediarr` is `persistent`, so `prevent_destroy` would refuse the apply — and a forced
replacement is not something to experiment on a container that holds 646 GB. The safe shape is a
second storage host: create `mediarr` on the new volume with a new VMID, copy
from the old one over the bridge, switch the three exports, then destroy the old
host once the copy is verified. Same idea as the Immich cutover, one volume at a
time.

The `chown` depends on who mounts it: an NFS export from a privileged container
keeps uid 1000 as 1000, while a bind mount into an unprivileged container shows
everything shifted by 100000 — one `chown -R 100000:100000` at the copy, and then
the same uids everywhere.

### The alternative the pool makes possible — not a consequence of it

Adding the pool does **not** change the design above: a "media volume" created on
it is just another block volume, attached to `mediarr`, exported over NFS. Same
three lines in the consumers, same paths, same protocol.

What the pool makes *possible*, and was not practical before, is dropping NFS
altogether. The mechanism is worth stating, because the reason for NFS is not
taste: **a block volume belongs to one container**. Either someone re-exports it
(NFS, what this design does), or the node itself holds the filesystem and
bind-mounts the same directory into all three containers — which is what ZFS
allows, because a dataset mounts itself at boot and the provider can declare the
bind mount. No `mediarr`, no nfsd, no privileged container, no hop.

The price, and why this document still says no:

| What is lost | Why it matters |
| --- | --- |
| the enforced **read-only** for the player | the export says `ro`, so `playarr` cannot write to the library even if it tries. The provider's `mount_point` has no `read_only` attribute: that guarantee would become a promise about the container's own configuration |
| native ownership | every consumer is unprivileged, so the host must own the tree as `100000+uid` — one `chown -R 101000:101000`, and then the uids stop matching the ones the `*arr` will report in their own logs |
| per-volume snapshots and quotas | a Proxmox-managed subvol is snapshot-able with `pct snapshot`; a directory the node mounts is not |
| portability | a bind mount ties the containers to this node; a volume can be re-attached anywhere |

Four costs against one less container: the export stays. It is worth knowing the
alternative exists, and worth revisiting only if the privileged container becomes
a bigger problem than the read-only guarantee.

**One scheduling note.** If the pool is less than ~3 months away, doing step 1
directly onto it saves a second 646 GB copy and a second cutover. If it is
further out, migrate now and treat the pool as a later copy — which is exactly
what this section describes.

## The VPN, declared

Today `gluetun` gives the namespace, the kill switch, the DNS and the port
publishing, and three services share it. In the new host **only qbittorrent is
inside**: prowlarr and flaresolverr only speak HTTP to indexers, and every
service inside the namespace is another thing to reach through a veth.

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
  NAT-PMP port forwarding, `gluetun` would earn its place back.

- **The WebUI bypasses authentication for the lab's subnets, and the namespace's
  veth is not one of them.** cross-seed reaches qBittorrent from `10.99.0.1`, so
  `10.99.0.0/30` is in the whitelist as well, and both are declared in
  `serverConfig`.

  That block is the client's **whole** configuration: the module installs the
  generated `qBittorrent.conf` over the profile at every start, so anything not
  declared falls back to the application's defaults. Which is why the save paths
  are there — the default is the user's home, on the container's own 8 GB disk,
  not on the volume — and why the stale `/downloads/incomplete` of the old
  instance becomes `/data/downloads/incomplete`.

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
| the declaration | one JSON deployment document written by `pkgs.writeText`, mounted read-only and read through `SILO_CONFIG_FILE`; `silo.auth.oidc` 0.3.0 is the only plugin | a plugin pin to bump by hand |

The NixOS host no longer builds Silo. The previous native service reproduced
the upstream Dockerfile — a Node/pnpm frontend embedded in the Go binary, CGO
against libvips, a runtime Node for the Jellyfin Web installer — and the omnibus
image is what upstream supports for a new installation. The native package and
module are gone with it.

The NFS exports are mounted under `/mnt/media`, which is both the host path and
the container path (`MEDIA_ROOT` and `MEDIA_CONTAINER_ROOT`), so the libraries'
stored paths stay stable.

What Silo gets right:

- **One image, pinned by digest** (`d9d76a5f…`), never by `latest`: it is
  pre-1.0 and the upstream warns that the database may migrate under you.
- **Jellyfin/Emby-compatible API** (`JF_PORT=8096`), so Infuse, Findroid and
  VidHub keep working, and it imports watch history from Jellyfin.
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
  enabled. The OIDC client secret is the sops key `silo_oidc_client_secret`, mounted
  read-only at `/run/secrets/oidc_client_secret` as the document's `fromFile`
  reference — never in the Nix store. The Kanidm client itself is declared:
  `systems.oauth2.silo` in `hosts/kanidm/default.nix`, with the callback
  `https://player.puccia.org/api/v2/auth/oauth/callback` and the
  `openid`/`profile`/`email` scopes. Only the secret stays manual, because
  it is the one thing that cannot be declared: `sops edit` the **same** value
  into `hosts/kanidm/secrets.yaml` under `silo_oidc_secret` and into
  `hosts/playarr/secrets.yaml` under `silo_oidc_client_secret`, then deploy —
  a secret that is not there stops the provisioning before the client exists.
  Neither groups nor an administrator group is declared, so every account
  Kanidm authenticates can sign in and none is made an administrator. Until the
  encrypted file exists the container refuses to start, and the host is not in
  the deployment anyway.
- **`Jellyseerr` probably goes**: Silo has requests of its own. Decide after a
  week of use, not before.

**Transcoding runs on Quick Sync.** The node has an Intel UHD (Alder Lake-N).
Proxmox refuses `device_passthrough` on the privileged container, so `/dev/dri`
is bind-mounted by hand in `/etc/pve/lxc/233.conf` with `lxc.mount.entry` and the
226:1/226:128 cgroup allows; Podman then hands `/dev/dri/renderD128` to Silo
with `devices`. `SILO_TRANSCODE_ENABLED=true`, `SILO_HW_ACCEL=qsv` and
`SILO_HW_DEVICE=/dev/dri/renderD128`. The logs confirm it:
`chapter thumbnail service ... hw_accel=qsv`, a tone-map probe with
`hardware_kinds`, and `trickplay ... decoder=hardware:qsv`. Software encoding
remains the fallback.

With conditions:

- the iGPU helps the **local** library; the remote one is capped at ~12 MB/s
  (~100 Mbit), and no encoder fixes a link. Remote content plays direct; a title
  that does not fit is a download, not a transcode;
- the manual `/dev/dri` lines are not in topology.nix; reapply them if CT 233 is
  recreated (together with the `/dev/net/tun` lines);
- if the render node disappears, Silo falls back to software: check the Playback
  page and `podman exec silo ls -l /dev/dri`.

## Nothing of the media is backed up

By decision, and stated once so nobody looks for it later: **the library and the
downloads are in no backup at all** — not PBS, not Backblaze. 646 GB of films
that can be downloaded again do not belong in a PBS store that is at 87%, and do
not belong in a paid bucket.

What *is* saved is the 500 MB of state that no download can recreate:

| What | Where | How |
| --- | --- | --- |
| `controllarr`: sonarr and radarr `dataDir`s | Backblaze B2, `puccia-media` | restic, nightly |
| `downloadarr`: qbittorrent (`bt_backup` included) and prowlarr | same repository | restic, nightly |
| `playarr`: the database dumped from the container (`podman exec -u silo silo pg_dump -h /run/postgresql -Fc silo`), plus `/var/lib/silo/config` and `/var/lib/silo/silo.env` (`SECRET_KEY` included) | same repository | dump, then restic |
| `mediarr`: nothing | — | the volume is the data, and the data is not backed up |
| Container root filesystems | PBS | the volume stays out with `backup = false` |

## What is already written

| File | What it holds |
| --- | --- |
| `topology.nix` | the four hosts: VMID, address, resources, `unprivileged = false` for `mediarr`, `mountTypes = ["nfs"]`, the volume |
| `infra/default.nix` | `unprivileged` per host and `features { mount = [...] }` |
| `hosts/mediarr/default.nix` | nfsd, the export, the shared group |
| `hosts/downloadarr/default.nix` | the namespace, qbittorrent inside it, the DNAT, prowlarr with its indexers and applications, flaresolverr, cross-seed, qui with its OIDC and its bootstrap |
| `hosts/controllarr/default.nix` | sonarr, radarr, recyclarr, the pinned keys, umask and group |
| `hosts/playarr/default.nix` | the four NFS mounts, tailscale, the Silo omnibus container, its environment and the OIDC deployment document |
| `modules/prowlarr/` | the Prowlarr indexers, indexer proxies, applications and download clients, applied through the API at boot |
| `modules/qui/` | qui's local account and its qBittorrent instances, through its API |
| `modules/arr-rootfolders/` | the Sonarr and Radarr root folders, created by path at boot |
| `hosts/*/routes.nix` | the routes, **commented**: they move here one at a time at cutover |

The two secrets files exist and are encrypted per host:
`hosts/controllarr/secrets.yaml` (the two API keys, rendered into
`SONARR__APIKEY`/`RADARR__APIKEY` environment files) and
`hosts/downloadarr/secrets.yaml` (the three indexer keys, the qui session, the
WireGuard peer). Each decrypts with its own VMID key and with nothing else — a
wrong host key is refused, which is the property worth testing.

**Two tailnet identities, deliberately different.** `mediarr` inherits the one of
the container it replaces — the same node, the same `100.x` address — by seeding
`tailscaled.state` from a sops secret on the first boot only, because from then on
the daemon owns that file. Whatever allows that node on the other side keeps
working. `playarr` is a *new* node. Its `tailscaled.state` is stored encrypted
in `hosts/playarr/secrets.yaml` (`tailscale_state`) and seeded only when the
container is fresh — the same pattern as `mediarr`. After that the daemon owns
the file. Proxmox refuses device passthrough on the privileged container, so
`/dev/net/tun` is bind-mounted by hand in `/etc/pve/lxc/233.conf` with
`lxc.mount.entry` and `lxc.cgroup2.devices.allow`; reapply those two lines if
CT 233 is recreated. The two tailnet mounts require `tailscaled.service` and are
`nofail`: until the node is logged in, `player.puccia.org` serves the local
library and the remote mounts stay empty — visible, and only in the player.
**Never use `tailscale up --accept-routes` here**: the tailnet advertises
`10.0.46.0/24`, and accepting it puts the LAN route in table 52, cutting SSH and
Caddy off from the host. The saved state has `RouteAll=false`; keep it that way.

## What is declarative, and what cannot be

| Layer | Tool | Lives in |
| --- | --- | --- |
| Container, address, resources, volumes | terranix → OpenTofu | `topology.nix`, `infra/default.nix` |
| Daemons | NixOS modules | `hosts/<name>/default.nix` |
| The player | upstream omnibus image (digest pin) and the `SILO_CONFIG_FILE` deployment document | `hosts/playarr/default.nix` |
| Secrets | sops | `hosts/<name>/secrets.yaml` |
| Prowlarr indexers | `services.prowlarr.indexers`, through the API at boot | `hosts/downloadarr/default.nix` |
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

- profiles are tuning, not wiring: they are edited in the UI. The module that
  used to declare them is gone, because the gain was smaller than the surprises —
  a profile rebuilt from the schema resets the custom format scores that make an
  "ITA" profile work;
- download clients carry a password and are edited once;
- the TRaSH profiles *are* code, but not ours: **recyclarr** adopts them by
  `trash_id` on a daily timer, under their own names. Two contracts in one
  instance — the community profile and the one tuned by hand — and they do not
  touch each other.

`modules/prowlarr` exists because Prowlarr offers no configuration file
for that layer: the only supported way in is its API. Four rules make it safe to
keep in git:

1. an indexer is matched by name;
2. an existing indexer is the starting point, and only the declared fields are
   compared and written — `tags` and `appProfileId`, which are row ids of this
   instance, survive;
3. nothing is ever deleted;
4. a secret is `config.sops.placeholder.<name>` and the manifest is a sops
   template: it is rendered at activation, so a tracker API key exists only in
   `/run/secrets/rendered/prowlarr.json` and never in the store.

```nix
# hosts/downloadarr/default.nix
services.prowlarr.indexers."EZTV" = {
  implementation = "Cardigann";
  settings = { enable = true; priority = 2; };
  fields = { definitionFile = "eztv"; baseUrl = "https://eztvx.to/"; };
};
```

Prowlarr's own API key is not distributed either: it is the one Prowlarr
generates for itself in `config.xml`, which the unit reads at boot.

**The six indexers that run on CT 105 are declared here**, field by field, and
three of them read their key from a secret file. The check that matters: a round
trip of the manifest against the live configuration returns `unchanged` for all
six, which proves the declaration and the reality agree — and that the first boot
on the new host writes nothing.

### The keys the hosts share

The API keys of Sonarr and Radarr are pinned on `controllarr` and read from two
files, because two other hosts need them: Prowlarr, to add both as applications,
and the player, for requests. Left alone, each application generates a key on
first start and nobody else can know it.

They are secrets, so they arrive as `SONARR__APIKEY`/`RADARR__APIKEY` environment
variables and never through `settings`, which would land in the world-readable
store. Until the sops files exist, they are files that must be there before the
service starts — the failure is loud, and that is right: a changed key breaks
every integration downstream.

Two things are deliberately **not** declared yet: download clients and
notification targets. Both carry credentials that would have to be templated, and
neither is something you edit twice in a year. They stay in the database, and in
the backup.

Versions are the trap: nixpkgs ships sonarr 5.0.0, radarr 7.0.3 and prowlarr
3.0.2, while the containers run 4.0.19 and 6.3.0. The first start migrates the
database **forward and one way** — the old container will refuse the new files.
Snapshot, copy `/opt/yams/config` somewhere safe, and consider the old container
dead the moment the new one starts.

## Cutover

One plane at a time, each with its own rollback. `media` keeps running until the
last route moves.

| # | What | Rollback |
| --- | --- | --- |
| 0 | **Secrets**: four `secrets.yaml` and their keys, the WireGuard file, a tailnet AuthKey for `playarr` | nothing to roll back |
| 1 | **`mediarr`** — create, attach `data_1tb:vm-105-disk-0`, export. Nothing serves from it: verify from the node with `showmount` and a read | detach, re-attach to 105 |
| 2 | **`playarr`** — Silo against both libraries, reached at a temporary name (`silo.puccia.org`). Play a film from each source, run `vainfo` | delete the host |
| 3 | **Cut the player** — `player.puccia.org` moves from `hosts/caddy/routes.nix` to `hosts/playarr/routes.nix`; CT 105's Jellyfin stays stopped and intact for a week | one route back |
| 4 | **`controllarr`** — copy the two `dataDir`s, start, let the databases migrate forward. Root folders are already `/data/...` and do not change | restore the `config` copies, route back |
| 5 | **`downloadarr`** — qbittorrent with `bt_backup`, the namespace, the port; repoint the download client in sonarr/radarr | route back, re-enable the old client |
| 6 | **Retire 105** — stop, wait a week, `pct destroy`, then remove `media` from the legacy `terraform` state, `media.puccia.org` from `hosts/dns/default.nix`, and the media block from `hosts/caddy/routes.nix` | needs the volume, so it is the last step |

Steps 4 and 5 share the volume with 105: they start only after 105 is stopped,
and the old compose stays in place for a rollback that restores the mount point.

CT 105 also exports `/data/{tvshows,movies,games}` today. Nothing in the
fleet mounts them — check outside the fleet before the export disappears with it.

## Risks

| Risk | Mitigation |
| --- | --- |
| `/data` at 91%, 47 GB in the pool | nothing is copied to make room: the volume is re-attached |
| Database migrations are one way | snapshot + a copy of `/opt/yams/config` before the first start of each host |
| A path change breaks every root folder | `/data` identical on every host, from the first day |
| `ip netns` inside an unprivileged container | `nesting` is already on; if the namespace cannot be created, the unit fails loudly and qbittorrent never starts unprotected |
| NFS mount missing at boot | `RequiresMountsFor` on the writers, `x-systemd.automount` on the player: a missing library must be a failed unit or an empty shelf, never a second library on the root filesystem |
| Silo pre-1.0 | commit pin, database backup, Jellyfin kept on CT 105 for a week |
| iGPU into an unprivileged container | `vainfo` on the first boot, before the route moves |
| The remote library is another person's tailnet | a read-only dependency of `playarr` only: losing it degrades the player, not the lab |
| Secrets currently in clear text | rotate what the compose file exposed (OIDC clients, IGDB, the database password) while moving them to sops |

## Out of scope

`drop`, `drop-db`, `questarr`, `gamevault`: decided after this migration. If they
survive, they are a fifth host of their own — they share nothing with the other
four except the disk.