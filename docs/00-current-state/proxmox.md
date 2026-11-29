# Proxmox

Measured on **2026-11-29**. Single node, no cluster.

## Version and base system

| Field | Value |
| --- | --- |
| `pve-manager` | 9.0.3 (`025864202ebb6109`) |
| `proxmox-ve` | 9.0.0 |
| Kernel | 6.14.8-2-pve |
| Base distro | Debian 13 (trixie) |
| Node name | `puccia` |
| Cluster | none |
| Uptime at measurement | ~26 days |

## Resources

| Resource | Total | Used | Note |
| --- | --- | --- | --- |
| CPU | 4 cores | ~0.15 load | shared by 37 containers |
| RAM | 15 GiB | 6.3 GiB | **86 GB committed** across containers (5.7×) |
| Swap | 16 GB | — | host swap LV |

The 5.7× memory overcommit is the defining characteristic of this host: it works
because containers are idle, and it fails the moment something actually builds or
loads. Any new workload on this node has to be treated as a risk to the others.

## Storage

| Name | Type | Backing device | Size | Used / free | Snapshot |
| --- | --- | --- | --- | --- | --- |
| `local` | dir | `sda` | 98.5 GB | 43.9 GB used, 50.2 GB free | n/a (files) |
| `local-lvm` | **lvmthin** | `sda` | 365.7 GB | 333.4 GB used, **32.4 GB free (91.1%)** | yes |
| `data_1tb` | lvm (thick) | `sdb` (USB 2.0 HDD) | 976.8 GB | 926.9 GB used, 47.5 GB free | **no** |
| `data_ssd` | lvm (thick) | `sdc` (USB 3.0 SSD) | 238.4 GB | 188.7 GB used, 58.4 GB free | **no** |
| `pbs` | pbs | Oracle VPS | 153.7 GB | 133.9 GB used, 11.9 GB free (87.1%) | n/a |

Consequences:

- **Only container root filesystems are snapshottable.** Every volume that holds
  real data (`/mnt/data`, `/mnt/cloud`, `/mnt/ncdata`, `/mnt/roms`) lives on a
  thick LVM VG and cannot be snapshotted by Proxmox. Pre-upgrade rollback for a
  stateful service covers the OS, not the data.
- The `pve` VG itself has only 8 GB unallocated; the thin pool is at 91%.

### Thin pool accounting, and ~100 GB hiding in it

`local-lvm` reports 91% full, but the guest filesystems inside those volumes use
far less. Deleted blocks inside containers are not discarded back to the thin
pool, so the pool keeps holding them:

| Container | Volume | Virtual size | Mapped in pool | Used inside (`df`) | Reclaimable |
| --- | --- | --- | --- | --- | --- |
| 105 `media` | `vm-105-disk-0` | 80 GB | 99.95% (~80 GB) | 16.2 GB | **~64 GB** |
| 122 `loki` | `vm-122-disk-0` | 16 GB | 96.78% (~15.5 GB) | 3.3 GB | **~12 GB** |
| 141 `tev1` | `vm-141-disk-0` | 24 GB | 94.21% (~22.6 GB) | 14.5 GB | ~8 GB |
| 127 `romm` | `vm-127-disk-0` | 56 GB | 63.93% (~35.8 GB) | 28.0 GB | ~8 GB |
| 124 `nextcloud` | `vm-124-disk-0` | 32 GB | 75.18% (~24.1 GB) | 17.4 GB | ~6.6 GB |
| 119 `immich` | `vm-119-disk-1` | 32 GB | 63.07% (~20.2 GB) | 19.1 GB | ~1 GB |

Running `pct fstrim <vmid>` on each container marks those free blocks and returns
them to the pool. Order of magnitude: **~100 GB**, which would take `local-lvm`
from 91% to roughly 60%. This has not been done yet.

Two more points about the same problem:

- **`vm-105-disk-1` is a second orphan**: 16 GB virtual, ~13 GB mapped, an old
  `media` root filesystem (Debian, `/etc/hostname` = `media`, dated 2024-2025).
  No container references it. Removing it frees another ~13 GB.
- The orphan removed on 2026-11-29 (`vm-105-disk-2`, 1.25 TB virtual, empty) freed
  ~22 GB.

### Storage that no longer exists

CT 115 (`scrapy`) and CT 137 (`netboot`) reference `big_data:vm-*-disk-0` in
their `mp0`. The `big_data` storage was removed from `storage.cfg`; both
containers are stopped and **cannot start** in this state. CT 119 and CT 124 also
carry a dead `unused0: big_data:...` line.

## Backup

| Field | Value |
| --- | --- |
| Datastore | `pbs` → `pvebackups.puccia.org:443`, datastore `Backups` |
| Where it runs | free-tier Oracle VPS, always on |
| Datastore size | 153.7 GB, 87.1% used, 11.9 GB free |
| Prune at datastore | **`keep-all=1`** — nothing is ever deleted |
| Job `Main` | daily 02:00, all containers, **except 105 and 115** |
| Mode | snapshot (so: thin rootfs only) |
| Retention on job | `keep-last=3` |
| Second job | for CT 105 only, **disabled** |
| Notification | always, to the owner's mailbox |

Facts worth stating plainly:

- `keep-all=1` at datastore level means the job's `keep-last=3` cannot actually
  remove anything: the PBS instance will fill to 100% and then backups start
  failing. With 11.9 GB free this is imminent, not theoretical.
- **105 (`media`, 768 GB of media) and 115 are excluded.** The owner's reason for
  105: the backup used to hang. The data is protected differently (Backblaze).
- A PBS backup of a container with thick-LVM mount points does include those
  volumes, but the `snapshot` mode cannot snapshot them, so consistency depends
  on the app.
- **`/etc/pve` is not backed up anywhere.** On a single node that file system is
  the entire definition of 37 containers.

## Access and configuration

- SSH as `root` with the key `~/.ssh/puccia.key` only; no password login.
- PVE web UI behind Caddy with WebAuthn (`pve.puccia.org`).
- APT: `pve-no-subscription` on trixie, Debian trixie, `ceph-squid`
  no-subscription enabled, `pve-enterprise` present but `Enabled: false`, plus
  a few `.bak` leftovers that APT ignores.

## Templates

`/var/lib/vz/template/cache/`:

| Template | Date |
| --- | --- |
| `debian-12-standard_12.7-1_amd64.tar.zst` | 2024-09-11 |
| `debian-13-standard_13.1-2_amd64.tar.zst` | 2025-10-01 |
| `nixos-image-lxc-proxmox-25.05pre-git-x86_64-linux.tar.xz` | 2025-06-27 |

The NixOS template already exists from an earlier experiment: a 25.05
pre-release build. It is stale (pre-release, no 26.11 features) but it proves the
image was built once on this hardware.

## Risks

| Risk | Impact |
| --- | --- |
| Single SATA disk holds host, `local`, `local-lvm` | disk failure = everything, including `/etc/pve` |
| `/etc/pve` not backed up | catastrophic loss of all container definitions |
| PBS at 87% with `keep-all=1` | backups will start failing without warning |
| `local-lvm` at 91% | no room for new containers, and a full thin pool corrupts writes |
| 86 GB memory committed on 15 GiB | an OOM kills unrelated services |
| Thick-LVM data volumes | no Proxmox snapshot for the stateful volumes |
| Containers referencing a removed storage | 115 and 137 are unbootable until fixed |
